#ifndef RUNNER_WINDOW_FRAME_H_
#define RUNNER_WINDOW_FRAME_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <optional>

// Lets the app draw to the top edge of its window, in place of Windows' title
// bar (lib/ui/shell/window_frame.dart draws the buttons there).
//
// It stays an ordinary Windows window: only the title bar's space goes to the
// app, and that strip still answers as a title bar, so dragging, snapping,
// double-click, the system menu and resizing are Windows' own.
class WindowFrame {
 public:
  WindowFrame(HWND window, HWND content, flutter::BinaryMessenger* messenger);
  ~WindowFrame();

  // The messages it takes over; nothing for the rest. Static and separate:
  // Windows asks for the window's shape before there is any content.
  static std::optional<LRESULT> HandleCalcSize(HWND window, UINT message, WPARAM wparam, LPARAM lparam);
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  static LRESULT CALLBACK ContentProc(HWND content, UINT message, WPARAM wparam, LPARAM lparam,
                                      UINT_PTR id, DWORD_PTR self);

  // What the title bar has at a point on screen: HTCAPTION, HTTOP (and its
  // corners), HTMAXBUTTON, or HTCLIENT where the app takes the mouse itself.
  LRESULT HitTest(LPARAM screen_point) const;
  void SetMaximizeButton(bool hover, bool pressed);
  void ToggleMaximized();
  void ShowSystemMenu(POINT at);
  void SendState();

  HWND window_;
  HWND content_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  bool maximized_ = false;
  bool active_ = true;
  bool hover_ = false;
  bool pressed_ = false;
};

#endif  // RUNNER_WINDOW_FRAME_H_
