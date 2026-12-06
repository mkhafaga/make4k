import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/queue/image_header.dart';
import 'package:path/path.dart' as p;

/// Checks on the Windows bundle and installer script (S4.1). The real install,
/// upgrade and uninstall are exercised by running tools/package.ps1 and the
/// installer; these tests guard the settings that must not drift.
void main() {
  final release = p.join('build', 'windows', 'x64', 'runner', 'Release');
  final built = File(p.join(release, 'make4k.exe')).existsSync();

  group('release bundle', () {
    // The Visual C++ runtime ships app-local so Make4K runs on a PC without
    // the VC++ Redistributable. Each exe loads its DLLs from its own folder.
    test('has the VC++ runtime next to make4k.exe', () {
      for (final dll in ['msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll']) {
        expect(File(p.join(release, dll)).existsSync(), isTrue, reason: dll);
      }
    }, skip: built ? false : 'build the app first');

    test('has the VC++ runtime next to the face helper', () {
      final faces = p.join(release, 'engine', 'faces');
      for (final dll in ['msvcp140.dll', 'msvcp140_1.dll', 'vcruntime140.dll', 'vcruntime140_1.dll']) {
        expect(File(p.join(faces, dll)).existsSync(), isTrue, reason: dll);
      }
      expect(File(p.join(release, 'engine', 'vcomp140.dll')).existsSync(), isTrue);
    }, skip: built ? false : 'build the app first');
  });

  group('installer script', () {
    final iss = File(p.join('installer', 'make4k.iss')).readAsStringSync();

    test('keeps its AppId, so upgrades and uninstall find the installed app', () {
      expect(iss, contains('AppId={{76554916-B721-46DA-BF9D-DB93568459C9}'));
    });

    test('installs per user without admin rights, x64 Windows 10+', () {
      expect(iss, contains('PrivilegesRequired=lowest'));
      expect(iss, contains(r'DefaultDirName={localappdata}\Programs\Make4K'));
      expect(iss, contains('ArchitecturesAllowed=x64compatible'));
      expect(iss, contains('MinVersion=10.0'));
    });

    test('closes a running Make4K and clears old files on upgrade', () {
      expect(iss, contains('CloseApplications=yes'));
      expect(iss, contains(r'Type: filesandordirs; Name: "{app}\engine"'));
      expect(iss, contains(r'Type: filesandordirs; Name: "{app}\data"'));
    });

    // S4.3: Explorer right-click "Make 4K".
    test('offers the right-click entry as a task, ticked by default', () {
      final task = RegExp(r'^Name: "contextmenu";.*$', multiLine: true).firstMatch(iss)?.group(0);
      expect(task, isNotNull);
      expect(task, contains("Add 'Make 4K' to the right-click menu for images"));
      expect(task, isNot(contains('unchecked')));
    });

    test('registers the entry per user for every supported image type and for folders', () {
      final types = RegExp(r'#dim ImageTypes\[(\d+)\] \{([^}]*)\}').firstMatch(iss)!;
      final listed = RegExp(r'"([^"]+)"').allMatches(types.group(2)!).map((m) => m.group(1)).toSet();
      expect(listed, supportedImageExtensions);
      expect(int.parse(types.group(1)!), listed.length);
      expect(iss, contains(r'Parent = "Software\Classes\SystemFileAssociations\" + ImageTypes[I]'));
      expect(iss, contains(r'Parent = "Software\Classes\Directory"'));
      // Every registry line is under HKCU (no admin rights) and tied to the task.
      final lines = RegExp(r'^Root: .*$', multiLine: true).allMatches(iss).map((m) => m.group(0)!).toList();
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, startsWith('Root: HKCU;'));
        expect(line, matches(RegExp(r'Tasks: (not )?contextmenu$')));
      }
    });

    test('opens Make4K with the clicked file, both paths quoted', () {
      expect(iss, contains(r'ValueData: """{app}\make4k.exe"" ""%1"""'));
      expect(
        iss,
        contains(
          r'Subkey: "{#Parent}\shell\Make4K"; ValueType: string; ValueName: ""; ValueData: "Make 4K"; '
          'Flags: uninsdeletekey',
        ),
      );
    });
    test('names the output after the pubspec version', () {
      expect(iss, contains('OutputBaseFilename=Make4K-{#AppVersion}-setup'));
      final pubspec = File('pubspec.yaml').readAsStringSync();
      // tools/package.ps1 reads this line; keep it "x.y.z+n".
      expect(RegExp(r'^version:\s*\d+\.\d+\.\d+(\+\d+)?\s*$', multiLine: true).hasMatch(pubspec), isTrue);
    });
  });
}
