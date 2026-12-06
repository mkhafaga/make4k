#include "native_bridge.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <string>
#include <variant>
#include <vector>

#include "utils.h"
#include "win32_window.h"

// FLUTTER_VERSION (pubspec "version", e.g. "1.2.0+3") is set by runner/CMakeLists.txt.
#ifndef FLUTTER_VERSION
#define FLUTTER_VERSION ""
#endif

using flutter::EncodableList;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr wchar_t kImagePatterns[] =
    L"*.jpg;*.jpeg;*.jfif;*.png;*.webp;*.bmp;*.gif;*.tif;*.tiff";

enum class PickKind { kImages, kFolders, kOutputFolder };

// Shows the Windows open dialog. Returns the chosen paths (empty if cancelled).
// kOutputFolder picks a single folder to save results in.
EncodableList ShowOpenDialog(HWND owner, PickKind kind) {
  EncodableList paths;
  ComPtr<IFileOpenDialog> dialog;
  if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) {
    return paths;
  }

  DWORD options = 0;
  dialog->GetOptions(&options);
  options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST;
  if (kind == PickKind::kOutputFolder) {
    options |= FOS_PICKFOLDERS;
    dialog->SetTitle(L"Choose where to save 4K images");
  } else if (kind == PickKind::kFolders) {
    options |= FOS_PICKFOLDERS | FOS_ALLOWMULTISELECT;
    dialog->SetTitle(L"Add folders of images");
  } else {
    options |= FOS_ALLOWMULTISELECT;
    options |= FOS_FILEMUSTEXIST;
    dialog->SetTitle(L"Add images");
    const COMDLG_FILTERSPEC filters[] = {
        {L"Images", kImagePatterns},
        {L"All files", L"*.*"},
    };
    dialog->SetFileTypes(ARRAYSIZE(filters), filters);
  }
  dialog->SetOptions(options);

  if (dialog->Show(owner) != S_OK) {
    return paths;  // cancelled
  }

  ComPtr<IShellItemArray> items;
  if (FAILED(dialog->GetResults(&items))) {
    return paths;
  }
  DWORD count = 0;
  items->GetCount(&count);
  for (DWORD i = 0; i < count; ++i) {
    ComPtr<IShellItem> item;
    PWSTR path = nullptr;
    if (SUCCEEDED(items->GetItemAt(i, &item)) &&
        SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
      paths.emplace_back(Utf8FromUtf16(path));
      CoTaskMemFree(path);
    }
  }
  return paths;
}

// "C:\Windows\explorer.exe" (wherever Windows is installed), or "" if unknown.
std::wstring ExplorerPath() {
  wchar_t windows[MAX_PATH];
  const UINT length = GetSystemWindowsDirectoryW(windows, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return L"";
  }
  std::wstring path(windows, length);
  if (path.back() != L'\\') {
    path += L'\\';
  }
  return path + L"explorer.exe";
}

// Opens a File Explorer window with |path| selected. Talks to the running
// Explorer, so no new process is started from the app.
bool ShowInFolder(const std::wstring& path) {
  PIDLIST_ABSOLUTE pidl = nullptr;
  if (FAILED(SHParseDisplayName(path.c_str(), nullptr, &pidl, 0, nullptr))) {
    return false;
  }
  const HRESULT hr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
  CoTaskMemFree(pidl);
  return SUCCEEDED(hr);
}

// Opens |path| with its default app. Started outside the app's job object
// (see main.cpp) so the viewer stays open when Make4K closes.
bool OpenWithDefaultApp(const std::wstring& path) {
  // Full path to the Windows folder's explorer.exe: a bare "explorer.exe" is
  // searched for in the current directory first, which is the image folder
  // when Make4K is started from Explorer's right-click menu (bug #67).
  const std::wstring explorer = ExplorerPath();
  if (explorer.empty()) {
    return false;
  }
  std::wstring command = L"\"" + explorer + L"\" \"" + path + L"\"";
  STARTUPINFOW startup{sizeof(startup)};
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(explorer.c_str(), command.data(), nullptr, nullptr, FALSE,
                      CREATE_BREAKAWAY_FROM_JOB, nullptr, nullptr, &startup,
                      &process)) {
    return false;
  }
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return true;
}

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int length = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                         static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring out(length, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), length);
  return out;
}

}  // namespace

NativeBridge::NativeBridge(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window),
      channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "make4k/native",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const std::string& method = call.method_name();
        if (method == "pickImages") {
          result->Success(
              EncodableValue(ShowOpenDialog(window_, PickKind::kImages)));
        } else if (method == "pickFolders") {
          result->Success(
              EncodableValue(ShowOpenDialog(window_, PickKind::kFolders)));
        } else if (method == "pickOutputFolder") {
          result->Success(
              EncodableValue(ShowOpenDialog(window_, PickKind::kOutputFolder)));
        } else if (method == "showInFolder" || method == "openFile") {
          const auto* path = std::get_if<std::string>(call.arguments());
          if (!path) {
            result->Error("bad_args", "Expected a file path");
            return;
          }
          const std::wstring wide = Utf16FromUtf8(*path);
          const bool ok = method == "showInFolder" ? ShowInFolder(wide)
                                                   : OpenWithDefaultApp(wide);
          result->Success(EncodableValue(ok));
        } else if (method == "openFilesReady") {
          // Dart listens now: hand over what came in during startup.
          dart_ready_ = true;
          if (!pending_paths_.empty()) {
            channel_->InvokeMethod("filesOpened", std::make_unique<EncodableValue>(
                                                     std::move(pending_paths_)));
            pending_paths_.clear();
          }
          result->Success();
        } else if (method == "setDarkTitleBar") {
          const auto* dark = std::get_if<bool>(call.arguments());
          if (!dark) {
            result->Error("bad_args", "Expected a bool");
            return;
          }
          Win32Window::SetDarkTitleBar(window_, *dark);
          result->Success();
        } else if (method == "appVersion") {
          result->Success(EncodableValue(std::string(FLUTTER_VERSION)));
        } else {
          result->NotImplemented();
        }
      });
  // Accept files dragged from File Explorer anywhere on the window.
  DragAcceptFiles(window_, TRUE);
}

void NativeBridge::HandleDropFiles(HDROP drop) {
  EncodableList paths;
  const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  for (UINT i = 0; i < count; ++i) {
    const UINT length = DragQueryFileW(drop, i, nullptr, 0);
    std::wstring path(length + 1, L'\0');
    DragQueryFileW(drop, i, path.data(), length + 1);
    path.resize(length);
    paths.emplace_back(Utf8FromUtf16(path.c_str()));
  }
  DragFinish(drop);
  if (!paths.empty()) {
    channel_->InvokeMethod("filesDropped",
                           std::make_unique<EncodableValue>(paths));
  }
}

void NativeBridge::OpenFiles(const std::vector<std::wstring>& paths) {
  EncodableList utf8;
  for (const auto& path : paths) {
    utf8.emplace_back(Utf8FromUtf16(path.c_str()));
  }
  if (utf8.empty()) return;  // just "bring Make4K to the front"
  if (!dart_ready_) {
    pending_paths_.insert(pending_paths_.end(), utf8.begin(), utf8.end());
    return;
  }
  channel_->InvokeMethod("filesOpened", std::make_unique<EncodableValue>(utf8));
}
