#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>

// Windows features the app needs without plugins (the project lives on an
// exFAT drive, where Flutter can't create the links plugins require):
//  - files and folders dropped from File Explorer -> Dart "filesDropped"
//  - Dart "pickImages" / "pickFolders" -> the standard Windows open dialog
//  - Dart "showInFolder" / "openFile" -> File Explorer / the default app
//  - Dart "appVersion" -> the pubspec version this build was made from
// Channel: "make4k/native".
class NativeBridge {
 public:
  NativeBridge(flutter::BinaryMessenger* messenger, HWND window);

  // Call for WM_DROPFILES. Takes ownership of |drop| and releases it.
  void HandleDropFiles(HDROP drop);

 private:
  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_NATIVE_BRIDGE_H_
