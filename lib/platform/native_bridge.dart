import 'dart:async';

import 'package:flutter/services.dart';

/// What the app needs from the operating system: the open dialog and files
/// dropped onto the window.
abstract class NativeHost {
  Future<List<String>> pickImages();
  Future<List<String>> pickFolders();
  Stream<List<String>> get droppedFiles;
}

/// Talks to the Windows runner (windows/runner/native_bridge.cpp). Written
/// without plugins because Flutter can't create plugin links on exFAT drives.
class NativeBridge implements NativeHost {
  NativeBridge() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'filesDropped') {
        _drops.add((call.arguments as List).cast<String>());
      }
    });
  }

  static const _channel = MethodChannel('make4k/native');
  final _drops = StreamController<List<String>>.broadcast();

  @override
  Stream<List<String>> get droppedFiles => _drops.stream;

  @override
  Future<List<String>> pickImages() async =>
      await _channel.invokeListMethod<String>('pickImages') ?? const [];

  @override
  Future<List<String>> pickFolders() async =>
      await _channel.invokeListMethod<String>('pickFolders') ?? const [];
}
