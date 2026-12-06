import 'dart:async';

import 'package:flutter/services.dart';

import 'path_batcher.dart';

/// What the app needs from the operating system: the open dialog, files
/// dropped onto the window, and showing or opening results.
abstract class NativeHost {
  Future<List<String>> pickImages();
  Future<List<String>> pickFolders();

  /// Asks for one folder to save results in; null if cancelled.
  Future<String?> pickOutputFolder();

  /// Files or folders to add to the list: dropped onto the window, given on
  /// the command line, or sent by Explorer's right-click "Make 4K".
  Stream<List<String>> get droppedFiles;

  /// Opens File Explorer with [path] selected.
  Future<void> showInFolder(String path);

  /// Opens [path] with its default app; a web address opens in the browser.
  Future<void> openFile(String path);

  /// Makes the window's title bar dark or light to match the app's theme.
  Future<void> setDarkTitleBar(bool dark);

  /// The pubspec version the app was built from ("1.2.0+3"), or "" if unknown.
  Future<String> appVersion();
}

/// Talks to the Windows runner (windows/runner/native_bridge.cpp). Written
/// without plugins because Flutter can't create plugin links on exFAT drives.
///
/// Files opened from outside (the command line of this process, and those sent
/// by later Make4K processes, see windows/runner/single_instance.cpp) arrive
/// one process at a time, so they are gathered by a [PathBatcher] and added
/// together. They are held until [droppedFiles] has a listener, so files given
/// at startup aren't lost before the home screen subscribes.
class NativeBridge implements NativeHost {
  NativeBridge({List<String> initialPaths = const [], Duration burst = const Duration(milliseconds: 300)}) {
    _opened = PathBatcher(_emitOpened, quiet: burst);
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'filesDropped':
          _drops.add((call.arguments as List).cast<String>());
        case 'filesOpened':
          _opened.add((call.arguments as List).cast<String>());
      }
    });
    unawaited(_start(initialPaths));
  }

  /// The runner holds files forwarded during startup until Dart has a handler
  /// for them, and sends them ("filesOpened") just before it answers
  /// "openFilesReady". This process's own files join them only then: starting
  /// the burst timer earlier could split one Explorer selection in two when the
  /// app is slow to start.
  Future<void> _start(List<String> initialPaths) async {
    try {
      await _channel.invokeMethod<void>('openFilesReady');
    } on MissingPluginException {
      // Not on the Windows runner (tests): nothing is held there.
    }
    _opened.add(initialPaths);
  }

  static const _channel = MethodChannel('make4k/native');
  late final _drops = StreamController<List<String>>.broadcast(onListen: _flushHeld);
  late final PathBatcher _opened;

  /// Opened files that came before anyone listened to [droppedFiles].
  final _held = <String>[];

  void _emitOpened(List<String> paths) {
    if (_drops.hasListener) {
      _drops.add(paths);
    } else {
      _held.addAll(paths);
    }
  }

  void _flushHeld() {
    if (_held.isEmpty) return;
    final paths = List<String>.of(_held);
    _held.clear();
    _drops.add(paths);
  }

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

  @override
  Future<void> setDarkTitleBar(bool dark) async {
    try {
      await _channel.invokeMethod<void>('setDarkTitleBar', dark);
    } on MissingPluginException {
      // Not on the Windows runner (tests).
    }
  }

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
