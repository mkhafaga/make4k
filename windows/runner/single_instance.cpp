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

// COPYDATASTRUCT::dwData for a hand-over ("M4KH"): the name of its claim,
// then the paths, each ending with a NUL.
constexpr ULONG_PTR kHandoverMessage = 0x4D344B48;

// A hand-over's claim: one LONG in shared memory that the sender creates and
// whichever side gets there first settles, so the paths are added by exactly
// one window. SendMessageTimeout alone can't tell: once the running window has
// taken the message, it still handles it after the sender stopped waiting.
constexpr LONG kClaimOpen = 0;
constexpr LONG kClaimTaken = 1;      // the running window adds the paths
constexpr LONG kClaimWithdrawn = 2;  // the sender gave up and adds them itself

class Claim {
 public:
  // Opens the claim |name|; the sender creates it.
  Claim(const std::wstring& name, bool create) {
    mapping_ = create ? CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr,
                                           PAGE_READWRITE, 0, sizeof(LONG),
                                           name.c_str())
                      : OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE,
                                         name.c_str());
    if (mapping_ && create && GetLastError() == ERROR_ALREADY_EXISTS) {
      CloseHandle(mapping_);  // not ours
      mapping_ = nullptr;
    }
    if (mapping_) {
      state_ = static_cast<LONG*>(MapViewOfFile(
          mapping_, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(LONG)));
    }
  }
  ~Claim() {
    if (state_) UnmapViewOfFile(const_cast<LONG*>(state_));
    if (mapping_) CloseHandle(mapping_);
  }
  Claim(const Claim&) = delete;
  Claim& operator=(const Claim&) = delete;

  bool valid() const { return state_ != nullptr; }

  // Sets the claim to |to| if it is still open; returns its state before.
  LONG Settle(LONG to) {
    return InterlockedCompareExchange(state_, to, kClaimOpen);
  }

 private:
  HANDLE mapping_ = nullptr;
  volatile LONG* state_ = nullptr;
};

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

  // Unique per hand-over; this process's handle keeps it alive while it waits.
  const std::wstring claim_name = L"Make4K.Handover." +
                                  std::to_wstring(GetCurrentProcessId()) +
                                  L"." + std::to_wstring(GetTickCount64());
  Claim claim(claim_name, /*create=*/true);
  if (!claim.valid()) return false;  // can't hand over safely: run on our own

  // The claim's name, then the paths as UTF-16, each ending with a NUL. An
  // empty list just brings the running window to the front (e.g. the Start
  // menu shortcut).
  std::wstring payload = claim_name;
  payload.push_back(L'\0');
  for (const auto& path : CommandLinePaths()) {
    payload += path;
    payload.push_back(L'\0');
  }
  COPYDATASTRUCT data{};
  data.dwData = kHandoverMessage;
  data.cbData = static_cast<DWORD>(payload.size() * sizeof(wchar_t));
  data.lpData = payload.data();

  // This process was started by the user (Explorer), so it may give the
  // foreground to the running instance.
  DWORD target_process = 0;
  GetWindowThreadProcessId(target, &target_process);
  AllowSetForegroundWindow(target_process);

  // If the running window hasn't taken the message by the timeout, Windows
  // drops it; if it has, the window still handles it however late. So the
  // answer can't tell who adds the paths, the claim does (#55): if the running
  // window took it, this process exits; otherwise it withdraws the claim and
  // starts its own window with the paths.
  DWORD_PTR result = 0;
  SendMessageTimeoutW(target, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                      SMTO_ABORTIFHUNG, 5000, &result);
  return claim.Settle(kClaimWithdrawn) == kClaimTaken;
}

void MarkMainWindow(HWND window) {
  SetPropW(window, kMainWindowProp, reinterpret_cast<HANDLE>(1));
}

void UnmarkMainWindow(HWND window) { RemovePropW(window, kMainWindowProp); }

bool TakeForwardedPaths(const COPYDATASTRUCT* data,
                        std::vector<std::wstring>* paths) {
  if (!data || data->dwData != kHandoverMessage ||
      data->cbData % sizeof(wchar_t) != 0) {
    return false;
  }
  const auto* text = static_cast<const wchar_t*>(data->lpData);
  const size_t length = data->cbData / sizeof(wchar_t);
  std::vector<std::wstring> parts;
  size_t start = 0;
  for (size_t i = 0; i < length; ++i) {
    if (text[i] == L'\0') {
      parts.emplace_back(text + start, i - start);
      start = i + 1;
    }
  }
  if (parts.empty() || parts[0].empty()) return false;
  // The sender may have stopped waiting and started its own window: then the
  // paths are its own (and if it has exited, the claim is gone too).
  Claim claim(parts[0], /*create=*/false);
  if (!claim.valid() || claim.Settle(kClaimTaken) != kClaimOpen) return false;
  for (size_t i = 1; i < parts.size(); ++i) {
    if (!parts[i].empty()) paths->push_back(std::move(parts[i]));
  }
  return true;
}

}  // namespace single_instance
