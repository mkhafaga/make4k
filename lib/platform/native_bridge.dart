import 'dart:async';

import 'package:flutter/services.dart';

/// What the app needs from the operating system: the open dialog, files
/// dropped onto the window, and showing or opening results.
abstract class NativeHost {
  Future<List<String>> pickImages();
  Future<List<String>> pickFolders();
  Stream<List<String>> get droppedFiles;

  /// Opens File Explorer with [path] selected.
  Future<void> showInFolder(String path);

  /// Opens [path] with its default app.
  Future<void> openFile(String path);

  /// The pubspec version the app was built from ("1.2.0+3"), or "" if unknown.
  Future<String> appVersion();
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
  Future<void> showInFolder(String path) => _channel.invokeMethod<bool>('showInFolder', path);

  @override
  Future<void> openFile(String path) => _channel.invokeMethod<bool>('openFile', path);

  /// Comes from the runner, which is compiled with the pubspec version (the
  /// same value as the exe's version resource), so `flutter run`, release
  /// builds and the installer all agree without passing anything extra.
  @override
  Future<String> appVersion() async {
    try {
      return await _channel.invokeMethod<String>('appVersion') ?? '';
    } on MissingPluginException {
      return '';
    }
  }
}
