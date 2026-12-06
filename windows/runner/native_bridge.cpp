#include "native_bridge.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <string>
#include <vector>

#include "utils.h"

using flutter::EncodableList;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr wchar_t kImagePatterns[] =
    L"*.jpg;*.jpeg;*.jfif;*.png;*.webp;*.bmp;*.gif;*.tif;*.tiff";

// Shows the Windows open dialog. Returns the chosen paths (empty if cancelled).
EncodableList ShowOpenDialog(HWND owner, bool folders) {
  EncodableList paths;
  ComPtr<IFileOpenDialog> dialog;
  if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)))) {
    return paths;
  }

  DWORD options = 0;
  dialog->GetOptions(&options);
  options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_ALLOWMULTISELECT;
  if (folders) {
    options |= FOS_PICKFOLDERS;
    dialog->SetTitle(L"Add folders of images");
  } else {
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
        if (method == "pickImages" || method == "pickFolders") {
          result->Success(
              EncodableValue(ShowOpenDialog(window_, method == "pickFolders")));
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
