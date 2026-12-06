#ifndef RUNNER_NATIVE_BRIDGE_H_
#define RUNNER_NATIVE_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

// Windows features the app needs without plugins (the project lives on an
// exFAT drive, where Flutter can't create the links plugins require):
//  - files and folders dropped from File Explorer -> Dart "filesDropped"
//  - files sent by a second Make4K process (Explorer's right-click "Make 4K")
//    -> Dart "filesOpened", held until Dart calls "openFilesReady"
//  - Dart "pickImages" / "pickFolders" / "pickOutputFolder" -> the standard
//    Windows open dialog
//  - Dart "showInFolder" / "openFile" -> File Explorer / the default app
//  - Dart "appVersion" -> the pubspec version this build was made from
//  - Dart "setDarkTitleBar" -> dark or light title bar, matching the app theme
// Channel: "make4k/native".
class NativeBridge {
 public:
  NativeBridge(flutter::BinaryMessenger* messenger, HWND window);

  // Call for WM_DROPFILES. Takes ownership of |drop| and releases it.
  void HandleDropFiles(HDROP drop);

  // Paths forwarded by another Make4K process (see single_instance.h).
  void OpenFiles(const std::vector<std::wstring>& paths);

 private:
  HWND window_;

  // Paths that arrived before Dart was listening. They can come while the app
  // is still starting, before Dart has a handler for the channel.
  bool dart_ready_ = false;
  flutter::EncodableList pending_paths_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_NATIVE_BRIDGE_H_
