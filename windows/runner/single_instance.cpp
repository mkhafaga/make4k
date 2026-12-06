#include "single_instance.h"

#include <shellapi.h>

namespace single_instance {

namespace {

// Held by every running Make4K for the life of its process. Two jobs:
//  - single instance: a later process that finds it sends its files on;
//  - the uninstaller checks for it (installer/make4k.iss, AppRunningMutex)
//    and asks for Make4K to be closed first (#43). Keep the names in step.
// Unprefixed names live in the session's own namespace (as with "Local\"),
// so two users signed in at once each get their own Make4K.
constexpr wchar_t kMutexName[] = L"Make4K.AppRunning";

// Window property that marks the Make4K main window. The window class name is
// Flutter's generic one, shared with every other Flutter app.
constexpr wchar_t kMainWindowProp[] = L"Make4K.MainWindow";

// COPYDATASTRUCT::dwData for a list of paths ("M4KP").
constexpr ULONG_PTR kPathsMessage = 0x4D344B50;

BOOL CALLBACK FindMainWindowProc(HWND window, LPARAM found) {
  if (GetPropW(window, kMainWindowProp)) {
    *reinterpret_cast<HWND*>(found) = window;
    return FALSE;  // stop
  }
  return TRUE;
}

HWND FindMainWindow() {
  HWND found = nullptr;
  EnumWindows(FindMainWindowProc, reinterpret_cast<LPARAM>(&found));
  return found;
}

// The command-line arguments of this process (without the exe), made absolute.
std::vector<std::wstring> CommandLinePaths() {
  std::vector<std::wstring> paths;
  int argc = 0;
  wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return paths;
  for (int i = 1; i < argc; ++i) {
    // The receiving process has its own working directory, so send full paths.
    wchar_t full[32768];
    const DWORD length = GetFullPathNameW(argv[i], ARRAYSIZE(full), full, nullptr);
    paths.emplace_back(length > 0 && length < ARRAYSIZE(full) ? full : argv[i]);
  }
  LocalFree(argv);
  return paths;
}

}  // namespace

bool ForwardToRunningInstance() {
  // The handle stays open for the life of the process on purpose: the mutex
  // exists as long as the first Make4K runs.
  HANDLE mutex = CreateMutexW(nullptr, FALSE, kMutexName);
  if (!mutex || GetLastError() != ERROR_ALREADY_EXISTS) {
    return false;  // first instance (or no mutex at all): start normally
  }

  // The first instance may still be starting (Explorer starts all processes
  // of a multi-selection at once), so give its window up to 10 seconds.
  HWND target = FindMainWindow();
  for (int i = 0; !target && i < 200; ++i) {
    Sleep(50);
    target = FindMainWindow();
  }
  if (!target) return false;  // closing or stuck: run on our own

  // Paths as UTF-16, each ending with a NUL. An empty list just brings the
  // running window to the front (e.g. the Start menu shortcut).
  std::wstring payload;
  for (const auto& path : CommandLinePaths()) {
    payload += path;
    payload.push_back(L'\0');
  }
  COPYDATASTRUCT data{};
  data.dwData = kPathsMessage;
  data.cbData = static_cast<DWORD>(payload.size() * sizeof(wchar_t));
  data.lpData = payload.data();

  // This process was started by the user (Explorer), so it may give the
  // foreground to the running instance.
  DWORD target_process = 0;
  GetWindowThreadProcessId(target, &target_process);
  AllowSetForegroundWindow(target_process);

  DWORD_PTR result = 0;
  return SendMessageTimeoutW(target, WM_COPYDATA, 0,
                             reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                             5000, &result) != 0 &&
         result == TRUE;
}

void MarkMainWindow(HWND window) {
  SetPropW(window, kMainWindowProp, reinterpret_cast<HANDLE>(1));
}

void UnmarkMainWindow(HWND window) { RemovePropW(window, kMainWindowProp); }

bool ReadForwardedPaths(const COPYDATASTRUCT* data,
                        std::vector<std::wstring>* paths) {
  if (!data || data->dwData != kPathsMessage ||
      data->cbData % sizeof(wchar_t) != 0) {
    return false;
  }
  const auto* text = static_cast<const wchar_t*>(data->lpData);
  const size_t length = data->cbData / sizeof(wchar_t);
  size_t start = 0;
  for (size_t i = 0; i < length; ++i) {
    if (text[i] == L'\0') {
      if (i > start) paths->emplace_back(text + start, i - start);
      start = i + 1;
    }
  }
  return true;
}

}  // namespace single_instance
