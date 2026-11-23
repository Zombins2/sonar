// Typing on a Samsung TV through Sonar's own keyboard connection.
//
// flutter-tizen's text input only handles the keyboard's COMMIT and PREEDIT
// messages. The SmartThings phone keyboard edits by replacing: for every
// change it sends DELETE_SURROUNDING (delete everything) and then COMMIT
// with the whole text, and it asks for the text around the cursor first.
// flutter-tizen ignores the delete, so every change was added again
// ("Te" + "Test" + ...). This connection keeps its own text and cursor,
// handles all three, and sends Dart the whole text after each change.
//
// Channel "sonar/tv_keyboard":
//   Dart -> here: show {text, layout: normal|url|password|email}, hide
//   here -> Dart: changed {text}, panel "show"|"hide"
// What's typed is never logged.
#include "tv_keyboard_plugin.h"

#include <Ecore_IMF.h>
#include <dlfcn.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar.h>
#include <flutter/standard_method_codec.h>
#include <flutter_tizen.h>

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>

namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

// ecore_wl2_window_id_get: plugins can't include or link Ecore_Wl2, but the
// window flutter-tizen hands plugins is an Ecore_Wl2_Window* and the
// embedder has that library loaded, so it's looked up at runtime.
int WindowId(void *window) {
  using Fn = int (*)(void *);
  static Fn fn =
      reinterpret_cast<Fn>(dlsym(RTLD_DEFAULT, "ecore_wl2_window_id_get"));
  return fn && window ? fn(window) : 0;
}

// Byte offset of the [chars]th UTF-8 character of [s], clamped to its end.
size_t ByteOffset(const std::string &s, int chars) {
  size_t i = 0;
  for (int n = 0; i < s.size() && n < chars; n++) {
    unsigned char c = static_cast<unsigned char>(s[i]);
    i += c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
  }
  return i > s.size() ? s.size() : i;
}

int CharCount(const std::string &s) {
  int n = 0;
  for (unsigned char c : s) {
    if ((c & 0xC0) != 0x80) n++;
  }
  return n;
}

Ecore_IMF_Input_Panel_Layout LayoutFor(const std::string &name) {
  if (name == "url") return ECORE_IMF_INPUT_PANEL_LAYOUT_URL;
  if (name == "password") return ECORE_IMF_INPUT_PANEL_LAYOUT_PASSWORD;
  if (name == "email") return ECORE_IMF_INPUT_PANEL_LAYOUT_EMAIL;
  return ECORE_IMF_INPUT_PANEL_LAYOUT_NORMAL;
}

std::string StringArg(const EncodableMap *args, const char *key) {
  if (!args) return "";
  auto it = args->find(EncodableValue(key));
  if (it == args->end()) return "";
  auto *s = std::get_if<std::string>(&it->second);
  return s ? *s : "";
}

class TvKeyboardPlugin : public flutter::Plugin {
 public:
  TvKeyboardPlugin(FlutterDesktopPluginRegistrarRef ref,
                   flutter::PluginRegistrar *registrar)
      : ref_(ref) {
    channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
        registrar->messenger(), "sonar/tv_keyboard",
        &flutter::StandardMethodCodec::GetInstance());
    channel_->SetMethodCallHandler([this](const auto &call, auto result) {
      HandleMethodCall(call, std::move(result));
    });
  }

  virtual ~TvKeyboardPlugin() { Close(); }

 private:
  FlutterDesktopPluginRegistrarRef ref_;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
  Ecore_IMF_Context *ctx_ = nullptr;
  std::string text_;
  int cursor_ = 0;  // in characters

  void SendChanged() {
    EncodableMap m;
    m[EncodableValue("text")] = EncodableValue(text_);
    channel_->InvokeMethod("changed", std::make_unique<EncodableValue>(m));
  }

  bool Open() {
    if (ctx_) return true;
    ecore_imf_init();
    const char *id = ecore_imf_context_default_id_get();
    ctx_ = id ? ecore_imf_context_add(id) : nullptr;
    if (!ctx_) {
      ecore_imf_shutdown();
      return false;
    }
    FlutterDesktopViewRef view = FlutterDesktopPluginRegistrarGetView(ref_);
    int window = WindowId(view ? FlutterDesktopViewGetNativeHandle(view)
                               : nullptr);
    if (window) {
      ecore_imf_context_client_window_set(
          ctx_, reinterpret_cast<void *>(static_cast<uintptr_t>(window)));
    }
    ecore_imf_context_autocapital_type_set(ctx_,
                                           ECORE_IMF_AUTOCAPITAL_TYPE_NONE);
    ecore_imf_context_prediction_allow_set(ctx_, EINA_FALSE);
    ecore_imf_context_input_panel_language_set(
        ctx_, ECORE_IMF_INPUT_PANEL_LANG_AUTOMATIC);
    ecore_imf_context_event_callback_add(ctx_, ECORE_IMF_CALLBACK_COMMIT,
                                         OnCommit, this);
    ecore_imf_context_event_callback_add(
        ctx_, ECORE_IMF_CALLBACK_DELETE_SURROUNDING, OnDelete, this);
    ecore_imf_context_retrieve_surrounding_callback_set(ctx_, OnRetrieve,
                                                        this);
    ecore_imf_context_input_panel_event_callback_add(
        ctx_, ECORE_IMF_INPUT_PANEL_STATE_EVENT, OnPanelState, this);
    return true;
  }

  void Close() {
    if (!ctx_) return;
    ecore_imf_context_input_panel_hide(ctx_);
    ecore_imf_context_focus_out(ctx_);
    ecore_imf_context_event_callback_del(ctx_, ECORE_IMF_CALLBACK_COMMIT,
                                         OnCommit);
    ecore_imf_context_event_callback_del(
        ctx_, ECORE_IMF_CALLBACK_DELETE_SURROUNDING, OnDelete);
    ecore_imf_context_input_panel_event_callback_del(
        ctx_, ECORE_IMF_INPUT_PANEL_STATE_EVENT, OnPanelState);
    ecore_imf_context_del(ctx_);
    ctx_ = nullptr;
    ecore_imf_shutdown();
  }

  static void OnCommit(void *data, Ecore_IMF_Context *, void *event_info) {
    auto *self = static_cast<TvKeyboardPlugin *>(data);
    const char *str = static_cast<const char *>(event_info);
    if (!str) return;
    std::string s(str);
    self->text_.insert(ByteOffset(self->text_, self->cursor_), s);
    self->cursor_ += CharCount(s);
    self->SendChanged();
  }

  // offset/n_chars count characters from the cursor; SmartThings sends a
  // huge negative offset and count, meaning "everything".
  static void OnDelete(void *data, Ecore_IMF_Context *, void *event_info) {
    auto *self = static_cast<TvKeyboardPlugin *>(data);
    auto *ev = static_cast<Ecore_IMF_Event_Delete_Surrounding *>(event_info);
    if (!ev) return;
    const int64_t total = CharCount(self->text_);
    int64_t from = static_cast<int64_t>(self->cursor_) + ev->offset;
    if (from < 0) from = 0;
    if (from > total) from = total;
    int64_t to = from + (ev->n_chars < 0 ? 0 : ev->n_chars);
    if (to > total) to = total;
    size_t a = ByteOffset(self->text_, static_cast<int>(from));
    size_t b = ByteOffset(self->text_, static_cast<int>(to));
    self->text_.erase(a, b - a);
    if (self->cursor_ > to) {
      self->cursor_ -= static_cast<int>(to - from);
    } else if (self->cursor_ > from) {
      self->cursor_ = static_cast<int>(from);
    }
    self->SendChanged();
  }

  static Eina_Bool OnRetrieve(void *data, Ecore_IMF_Context *, char **text,
                              int *cursor_pos) {
    auto *self = static_cast<TvKeyboardPlugin *>(data);
    if (text) *text = strdup(self->text_.c_str());
    if (cursor_pos) *cursor_pos = self->cursor_;
    return EINA_TRUE;
  }

  static void OnPanelState(void *data, Ecore_IMF_Context *, int value) {
    auto *self = static_cast<TvKeyboardPlugin *>(data);
    if (value == ECORE_IMF_INPUT_PANEL_STATE_SHOW ||
        value == ECORE_IMF_INPUT_PANEL_STATE_HIDE) {
      const char *state =
          value == ECORE_IMF_INPUT_PANEL_STATE_SHOW ? "show" : "hide";
      self->channel_->InvokeMethod("panel",
                                   std::make_unique<EncodableValue>(state));
    }
  }

  void HandleMethodCall(
      const flutter::MethodCall<EncodableValue> &call,
      std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    const auto &name = call.method_name();
    const auto *args = std::get_if<EncodableMap>(call.arguments());
    if (name == "show") {
      if (!Open()) {
        result->Error("no_keyboard", "No keyboard connection on this TV");
        return;
      }
      text_ = StringArg(args, "text");
      cursor_ = CharCount(text_);
      ecore_imf_context_reset(ctx_);
      ecore_imf_context_input_panel_layout_set(
          ctx_, LayoutFor(StringArg(args, "layout")));
      ecore_imf_context_input_panel_return_key_type_set(
          ctx_, ECORE_IMF_INPUT_PANEL_RETURN_KEY_TYPE_DONE);
      ecore_imf_context_focus_in(ctx_);
      ecore_imf_context_cursor_position_set(ctx_, cursor_);
      ecore_imf_context_input_panel_show(ctx_);
      result->Success();
    } else if (name == "hide") {
      if (ctx_) {
        ecore_imf_context_input_panel_hide(ctx_);
        ecore_imf_context_focus_out(ctx_);
      }
      text_.clear();
      cursor_ = 0;
      result->Success();
    } else {
      result->NotImplemented();
    }
  }
};

}  // namespace

void TvKeyboardPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto *cpp_registrar =
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrar>(registrar);
  cpp_registrar->AddPlugin(
      std::make_unique<TvKeyboardPlugin>(registrar, cpp_registrar));
}
