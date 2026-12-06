import 'dart:async';

import 'package:flutter/services.dart';

/// What the app needs from the operating system: the open dialog, files
/// dropped onto the window, and showing or opening results.
abstract class NativeHost {
  Future<List<String>> pickImages();
  Future<List<String>> pickFolders();

  /// Asks for one folder to save results in; null if cancelled.
  Future<String?> pickOutputFolder();
  Stream<List<String>> get droppedFiles;

  /// Opens File Explorer with [path] selected.
  Future<void> showInFolder(String path);

  /// Opens [path] with its default app.
  Future<void> openFile(String path);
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
  Future<List<String>> pickImages() async => await _channel.invokeListMethod<String>('pickImages') ?? const [];

  @override
  Future<List<String>> pickFolders() async => await _channel.invokeListMethod<String>('pickFolders') ?? const [];

  @override
  Future<String?> pickOutputFolder() async =>
      (await _channel.invokeListMethod<String>('pickOutputFolder'))?.firstOrNull;

  @override
  Future<void> showInFolder(String path) => _channel.invokeMethod<bool>('showInFolder', path);

  @override
  Future<void> openFile(String path) => _channel.invokeMethod<bool>('openFile', path);
}
