import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source checks for the Windows runner: Explorer's right-click "Make 4K"
/// starts the app with the image folder as its current directory, so nothing
/// may be loaded or started from there by a bare name (bug #67).
void main() {
  final runner = Directory('windows/runner')
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.cpp'))
      .toList();

  test('every CreateProcessW names its exe by full path', () {
    final calls = <String>[];
    for (final file in runner) {
      final source = file.readAsStringSync();
      for (final match in RegExp(r'CreateProcessW\s*\(\s*([^,]+),').allMatches(source)) {
        calls.add('${file.path}: ${match.group(1)!.trim()}');
      }
    }
    expect(calls, isNotEmpty);
    for (final call in calls) {
      expect(call, isNot(endsWith(': nullptr')), reason: 'searches the current directory: $call');
      expect(call, isNot(endsWith(': NULL')), reason: 'searches the current directory: $call');
    }
  });

  test('explorer.exe is started from the Windows folder', () {
    final source = File('windows/runner/native_bridge.cpp').readAsStringSync();
    expect(source, contains('GetSystemWindowsDirectoryW'));
    expect(source, isNot(contains('L"explorer.exe \\"')));
  });

  test('DLLs are never loaded from the current directory', () {
    final source = File('windows/runner/main.cpp').readAsStringSync();
    final setup = source.indexOf('SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_DEFAULT_DIRS)');
    expect(setup, greaterThan(0));
    // Before anything else in wWinMain that could load a DLL.
    expect(setup, lessThan(source.indexOf('ForwardToRunningInstance')));
  });

  // Bug #91: a lone surrogate in a file name made the UTF-16 -> UTF-8
  // conversion fail, and 0 - 1 as unsigned asked for a 4 GB string.
  test('UTF-16 to UTF-8 conversion tolerates broken characters', () {
    final source = File('windows/runner/utils.cpp').readAsStringSync();
    expect(source, isNot(matches(RegExp(r'CP_UTF8,\s*WC_ERR_INVALID_CHARS'))));
    expect(source, isNot(contains('unsigned int target_length')));
  });
}