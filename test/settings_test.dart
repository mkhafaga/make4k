import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:make4k/settings/app_settings.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late String path;

  // Every test uses its own temp folder: never the real %APPDATA%.
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('make4k_settings_');
    path = p.join(tmp.path, 'Make4K', 'settings.json');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  const custom = AppSettings(
    model: UpscaleModel.natural,
    detailBoost: false,
    restoreFaces: true,
    format: OutputFormat.png,
    jpegQuality: 80,
    outputFolder: r'D:\Pictures\4K',
    shape: OutputShape.fit,
    swapPortrait: false,
    themeMode: ThemeMode.dark,
  );

  test('the theme follows Windows unless chosen, and survives a save', () {
    expect(const AppSettings().themeMode, ThemeMode.system);
    final store = SettingsStore(path);
    for (final mode in ThemeMode.values) {
      expect(store.save(const AppSettings().copyWith(themeMode: mode)), isTrue);
      expect(SettingsStore(path).load().themeMode, mode);
    }
    expect(AppSettings.fromJson({'theme': 'purple'}).themeMode, ThemeMode.system);
    expect(AppSettings.fromJson({'theme': 3}).themeMode, ThemeMode.system);
    expect(AppSettings.fromJson({'theme': 'light'}).themeMode, ThemeMode.light);
  });

  test('defaults match the app before settings existed', () {
    const d = AppSettings();
    expect(d.model, UpscaleModel.photo);
    expect(d.detailBoost, isTrue);
    expect(d.restoreFaces, isFalse);
    expect(d.output, const OutputOptions());
    expect(d.jpegQuality, 95);
    expect(d.shape, OutputShape.longSide);
    expect(d.swapPortrait, isTrue);
  });

  test('the shape is part of the output options', () {
    expect(
      custom.output,
      const OutputOptions(
        format: OutputFormat.png,
        jpegQuality: 80,
        folder: r'D:\Pictures\4K',
        shape: OutputShape.fit,
        swapPortrait: false,
      ),
    );
    expect(custom.copyWith(shape: OutputShape.fill).output.shape, OutputShape.fill);
    expect(custom.copyWith(swapPortrait: true).output.swapPortrait, isTrue);
    expect(custom.copyWith(jpegQuality: 70).shape, OutputShape.fit);
  });

  test('a missing file gives the defaults', () {
    expect(SettingsStore(path).load(), const AppSettings());
  });

  test('save then load gives the same settings, from a new store', () {
    expect(SettingsStore(path).save(custom), isTrue);
    expect(SettingsStore(path).load(), custom);
  });

  test('save creates the folder and leaves no temporary file', () {
    SettingsStore(path).save(custom);
    expect(Directory(p.dirname(path)).listSync().map((e) => p.basename(e.path)), ['settings.json']);
  });

  test('saving again replaces the old file', () {
    final store = SettingsStore(path);
    store.save(custom);
    store.save(custom.copyWith(outputFolder: () => null, jpegQuality: 70));
    final loaded = SettingsStore(path).load();
    expect(loaded.outputFolder, isNull);
    expect(loaded.jpegQuality, 70);
  });

  for (final (name, contents) in [
    ('not JSON', '{"model": "art", oops'),
    ('empty', ''),
    ('a JSON list', '[1, 2, 3]'),
    ('binary junk', '\u0000\u00ff\u0001'),
  ]) {
    test('a corrupt file ($name) gives the defaults', () {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(contents);
      expect(SettingsStore(path).load(), const AppSettings());
    });
  }

  test('a file that is not readable (a folder) gives the defaults', () {
    Directory(path).createSync(recursive: true);
    expect(SettingsStore(path).load(), const AppSettings());
  });

  test('bad values fall back one by one; good ones are kept', () {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'model': 'cartoon', // unknown model
          'detailBoost': 'yes', // wrong type
          'restoreFaces': true,
          'format': 'png',
          'jpegQuality': 5, // out of range
          'outputFolder': '',
          'shape': 'square', // unknown shape
          'swapPortrait': 1, // wrong type
        }),
      );
    final s = SettingsStore(path).load();
    expect(s.model, UpscaleModel.photo);
    expect(s.detailBoost, isTrue);
    expect(s.restoreFaces, isTrue);
    expect(s.format, OutputFormat.png);
    expect(s.jpegQuality, defaultJpegQuality);
    expect(s.outputFolder, isNull);
    expect(s.shape, OutputShape.longSide);
    expect(s.swapPortrait, isTrue);
  });

  test('a file from before shapes existed loads with Long side', () {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'model': 'art', 'format': 'jpeg', 'jpegQuality': 90}));
    final s = SettingsStore(path).load();
    expect((s.shape, s.swapPortrait), (OutputShape.longSide, true));
    expect(s.format, OutputFormat.jpeg);
  });

  test('unknown keys are ignored, and kept when saving', () {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'model': 'art',
          'accent': 'neon',
          'future': {'a': 1},
        }),
      );
    final store = SettingsStore(path);
    final s = store.load();
    expect(s.model, UpscaleModel.art);
    store.save(s.copyWith(detailBoost: false));
    final json = jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
    expect(json['accent'], 'neon');
    expect(json['future'], {'a': 1});
    expect(json['detailBoost'], false);
  });

  test('a save that fails returns false and does not throw', () {
    // The settings path's folder is a file, so nothing can be written.
    File(p.join(tmp.path, 'blocked')).writeAsStringSync('x');
    final store = SettingsStore(p.join(tmp.path, 'blocked', 'settings.json'));
    expect(store.save(custom), isFalse);
    expect(store.load(), const AppSettings());
  });

  test('forCurrentUser points at %APPDATA%\\Make4K\\settings.json', () {
    final appData = Platform.environment['APPDATA'];
    final store = SettingsStore.forCurrentUser();
    if (appData == null) {
      expect(store, isNull);
    } else {
      expect(store!.path, p.join(appData, 'Make4K', 'settings.json'));
    }
  });
}
