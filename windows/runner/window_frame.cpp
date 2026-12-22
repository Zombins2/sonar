#include "window_frame.h"

#include <commctrl.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <windowsx.h>

#include <string>

namespace {

// As in lib/ui/shell/window_frame.dart, in the same units (pixels at 100%).
constexpr int kStripHeight = 32;
constexpr int kButtonWidth = 46;

int Scaled(HWND window, int value) {
  return MulDiv(value, GetDpiForWindow(window), 96);
}

// How far a resizing border reaches.
int BorderSize(HWND window) {
  const UINT dpi = GetDpiForWindow(window);
  return GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
         GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

// A maximized window must leave a line free at an edge with an auto-hidden
// taskbar, or the taskbar can't be called up with the mouse.
void LeaveRoomForHiddenTaskbar(HWND window, RECT* client) {
  MONITORINFO monitor{sizeof(monitor)};
  if (!GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) return;
  const auto hidden_at = [&](UINT edge) {
    APPBARDATA bar{sizeof(bar)};
    bar.uEdge = edge;
    bar.rc = monitor.rcMonitor;
    return SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &bar) != 0;
  };
  constexpr int kLine = 2;
  const RECT& screen = monitor.rcMonitor;
  if (client->top <= screen.top && hidden_at(ABE_TOP)) client->top = screen.top + kLine;
  if (client->bottom >= screen.bottom && hidden_at(ABE_BOTTOM)) client->bottom = screen.bottom - kLine;
  if (client->left <= screen.left && hidden_at(ABE_LEFT)) client->left = screen.left + kLine;
  if (client->right >= screen.right && hidden_at(ABE_RIGHT)) client->right = screen.right - kLine;
}

}  // namespace

WindowFrame::WindowFrame(HWND window, HWND content, flutter::BinaryMessenger* messenger)
    : window_(window),
      content_(content),
      channel_(std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "sonar/window", &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const std::string& method = call.method_name();
    if (method == "ready") {
      SendState();
    } else if (method == "minimize") {
      PostMessage(window_, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    } else if (method == "toggleMaximized") {
      ToggleMaximized();
    } else if (method == "close") {
      PostMessage(window_, WM_CLOSE, 0, 0);
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });
  // The app's view covers the whole window, so Windows asks it, not the
  // window, what is under the mouse.
  SetWindowSubclass(content_, ContentProc, 1, reinterpret_cast<DWORD_PTR>(this));
  // Have the shape worked out again, now without the title bar.
  SetWindowPos(window_, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
}

WindowFrame::~WindowFrame() {
  RemoveWindowSubclass(content_, ContentProc, 1);
  channel_->SetMethodCallHandler(nullptr);
}

// static
LRESULT CALLBACK WindowFrame::ContentProc(HWND content, UINT message, WPARAM wparam, LPARAM lparam,
                                          UINT_PTR, DWORD_PTR self) {
  // Transparent: Windows then asks the window itself (HandleMessage).
  if (message == WM_NCHITTEST &&
      reinterpret_cast<WindowFrame*>(self)->HitTest(lparam) != HTCLIENT) {
    return HTTRANSPARENT;
  }
  return DefSubclassProc(content, message, wparam, lparam);
}

LRESULT WindowFrame::HitTest(LPARAM screen_point) const {
  POINT at{GET_X_LPARAM(screen_point), GET_Y_LPARAM(screen_point)};
  ScreenToClient(window_, &at);
  RECT client;
  GetClientRect(window_, &client);
  if (at.y < 0 || at.y >= Scaled(window_, kStripHeight) || at.x < 0 || at.x >= client.right) {
    return HTCLIENT;
  }
  const int button = Scaled(window_, kButtonWidth);
  const int from_right = client.right - 1 - at.x;
  const bool on_buttons = from_right < 3 * button;
  if (!IsZoomed(window_)) {
    // The top border is inside the strip; thinner over the buttons, which
    // are for clicking first.
    const int border = BorderSize(window_);
    if (at.y < (on_buttons ? border / 2 : border)) {
      if (at.x < border) return HTTOPLEFT;
      if (from_right < border) return HTTOPRIGHT;
      return HTTOP;
    }
  }
  if (!on_buttons) return HTCAPTION;
  // Windows 11 shows its snap layouts over what answers as this button.
  return from_right / button == 1 ? HTMAXBUTTON : HTCLIENT;
}

// static
std::optional<LRESULT> WindowFrame::HandleCalcSize(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message != WM_NCCALCSIZE || !wparam) return std::nullopt;
  RECT& client = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0];
  const LONG top = client.top;
  // Windows' own borders at the sides and bottom, and no title bar.
  const LRESULT result = DefWindowProc(window, message, wparam, lparam);
  if (result != 0) return result;
  client.top = top;
  if (IsZoomed(window)) {
    // A maximized window hangs over the screen's edges by its borders.
    client.top += BorderSize(window);
    LeaveRoomForHiddenTaskbar(window, &client);
  }
  return 0;
}

std::optional<LRESULT> WindowFrame::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_NCHITTEST: {
      const LRESULT hit = HitTest(lparam);
      if (hit != HTCLIENT) return hit;
      break;  // The other borders are Windows' own.
    }
    // The maximize button is Windows' to the mouse (see HitTest), so the app
    // only hears about it from here.
    case WM_NCMOUSEMOVE:
      if (wparam == HTMAXBUTTON) {
        TRACKMOUSEEVENT leave{sizeof(leave), TME_LEAVE | TME_NONCLIENT, window_, 0};
        TrackMouseEvent(&leave);
        SetMaximizeButton(true, pressed_);
      } else {
        SetMaximizeButton(false, false);
      }
      break;
    case WM_NCMOUSELEAVE:
      SetMaximizeButton(false, false);
      break;
    case WM_NCLBUTTONDOWN:
    case WM_NCLBUTTONDBLCLK:
      if (wparam != HTMAXBUTTON) break;
      SetMaximizeButton(true, true);
      return 0;
    case WM_NCLBUTTONUP:
      if (wparam != HTMAXBUTTON) break;
      if (pressed_) ToggleMaximized();
      SetMaximizeButton(false, false);
      return 0;
    case WM_NCRBUTTONUP:
      if (wparam != HTCAPTION) break;
      ShowSystemMenu(POINT{GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)});
      return 0;
    case WM_SIZE:
      if (wparam == SIZE_MINIMIZED) break;
      if (maximized_ != (wparam == SIZE_MAXIMIZED)) {
        maximized_ = wparam == SIZE_MAXIMIZED;
        SendState();
      }
      break;
    case WM_ACTIVATE:
      if (active_ != (LOWORD(wparam) != WA_INACTIVE)) {
        active_ = LOWORD(wparam) != WA_INACTIVE;
        SendState();
      }
      break;
  }
  return std::nullopt;
}

void WindowFrame::SetMaximizeButton(bool hover, bool pressed) {
  if (hover == hover_ && pressed == pressed_) return;
  hover_ = hover;
  pressed_ = pressed;
  SendState();
}

void WindowFrame::ToggleMaximized() {
  PostMessage(window_, WM_SYSCOMMAND, IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE, 0);
}

// Windows opens this by itself for Alt+Space, but not for a right-click on a
// title bar it doesn't draw.
void WindowFrame::ShowSystemMenu(POINT at) {
  HMENU menu = GetSystemMenu(window_, FALSE);
  if (!menu) return;
  const bool zoomed = IsZoomed(window_);
  const auto enable = [&](UINT item, bool on) {
    EnableMenuItem(menu, item, MF_BYCOMMAND | (on ? MF_ENABLED : MF_GRAYED));
  };
  enable(SC_RESTORE, zoomed);
  enable(SC_MOVE, !zoomed);
  enable(SC_SIZE, !zoomed);
  enable(SC_MAXIMIZE, !zoomed);
  const UINT align = GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN;
  const BOOL command = TrackPopupMenu(menu, align | TPM_RETURNCMD, at.x, at.y, 0, window_, nullptr);
  if (command) PostMessage(window_, WM_SYSCOMMAND, command, 0);
}

void WindowFrame::SendState() {
  using flutter::EncodableValue;
  channel_->InvokeMethod("state", std::make_unique<EncodableValue>(flutter::EncodableMap{
                                      {EncodableValue("maximized"), EncodableValue(maximized_)},
                                      {EncodableValue("active"), EncodableValue(active_)},
                                      {EncodableValue("hover"), EncodableValue(hover_)},
                                      {EncodableValue("pressed"), EncodableValue(pressed_)},
                                  }));
}
