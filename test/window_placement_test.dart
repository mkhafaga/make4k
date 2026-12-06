import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The runner saves the window's size and place in %APPDATA%\Make4K\window.json
/// (windows/runner/window_placement.cpp). These run the built app through
/// tools/check_window_on_shutdown.ps1, which points APPDATA at a temp folder.
void main() {
  final exe = p.join('build', 'windows', 'x64', 'runner', 'Release', 'make4k.exe');
  final built = File(exe).existsSync();

  // #53: Windows ends the app after WM_ENDSESSION without sending WM_CLOSE.
  test('window.json is saved when Windows ends the session', () async {
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      p.join('tools', 'check_window_on_shutdown.ps1'),
      '-Exe',
      p.absolute(exe),
    ]);
    final output = '${result.stdout}${result.stderr}'.trim();
    if (result.exitCode == 2) {
      // Make4K already running, or no desktop to show a window on.
      markTestSkipped(output);
      return;
    }
    expect(result.exitCode, 0, reason: output);
  }, skip: built ? false : 'build the app first', timeout: const Timeout(Duration(minutes: 2)));
}
