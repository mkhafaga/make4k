#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"
#include "window_placement.h"

namespace {

// Shows the window in front after another Make4K process sent it files. That
// process allowed it (AllowSetForegroundWindow), so Windows doesn't just
// flash the taskbar button. Before the first frame the window is still
// hidden; it shows itself when ready.
void BringToFront(HWND window) {
  if (!IsWindowVisible(window)) return;
  if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // Back to last session's size and place (still hidden), before Flutter
  // sizes its view to the window.
  start_maximized_ = window_placement::Restore(GetHandle());

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  native_bridge_ = std::make_unique<NativeBridge>(
      flutter_controller_->engine()->messenger(), GetHandle());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  // Later Make4K processes find this window and send it their files.
  single_instance::MarkMainWindow(GetHandle());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (start_maximized_) {
      ShowWindow(GetHandle(), SW_SHOWMAXIMIZED);
    } else {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  native_bridge_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Remember the window's place for next launch (before Flutter sees the
  // message, in case it handles it). At shutdown, restart or sign-out Windows
  // sends no WM_CLOSE: it ends the process soon after WM_ENDSESSION (#53).
  if (message == WM_CLOSE || (message == WM_ENDSESSION && wparam)) {
    window_placement::Save(hwnd);
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
    case WM_DROPFILES:
      if (native_bridge_) {
        native_bridge_->HandleDropFiles(reinterpret_cast<HDROP>(wparam));
        return 0;
      }
      break;
    case WM_DESTROY:
      // Closing: later processes must start their own Make4K, not send here.
      single_instance::UnmarkMainWindow(hwnd);
      break;
    case WM_COPYDATA: {
      // Files from a second Make4K process (see single_instance.h).
      std::vector<std::wstring> paths;
#ifndef NDEBUG
      // Debug builds only: MAKE4K_TEST_SLOW_HANDOVER_MS makes this window
      // answer that late, after the sender stopped waiting (#55, see
      // tools/check_single_instance.ps1).
      wchar_t slow[16] = {};
      if (GetEnvironmentVariableW(L"MAKE4K_TEST_SLOW_HANDOVER_MS", slow,
                                  ARRAYSIZE(slow)) > 0) {
        Sleep(static_cast<DWORD>(_wtoi(slow)));
      }
#endif
      if (native_bridge_ &&
          single_instance::TakeForwardedPaths(
              reinterpret_cast<const COPYDATASTRUCT*>(lparam), &paths)) {
        native_bridge_->OpenFiles(paths);
        BringToFront(hwnd);
        return TRUE;
      }
      break;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
