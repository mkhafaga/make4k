import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:path/path.dart' as p;

import '../engine/engine_service.dart';
import '../pipeline/upscale_plan.dart';

/// The choices Make4K remembers between launches (S3.4).
///
/// The window's size and position are remembered too, but by the Windows
/// runner itself (windows/runner/window_placement.cpp), because the window
/// exists before any Dart code runs.
@immutable
class AppSettings {
  const AppSettings({
    this.model = UpscaleModel.photo,
    this.detailBoost = true,
    this.restoreFaces = false,
    this.format = OutputFormat.original,
    this.jpegQuality = defaultJpegQuality,
    this.outputFolder,
    this.shape = OutputShape.longSide,
    this.swapPortrait = true,
    this.themeMode = ThemeMode.system,
  });

  final UpscaleModel model;
  final bool detailBoost;
  final bool restoreFaces;
  final OutputFormat format;
  final int jpegQuality;

  /// Folder for the results, or null to save each next to its original.
  final String? outputFolder;

  /// How images that aren't 16:9 become 4K (S2.2).
  final OutputShape shape;

  /// Fit and Fill: portrait images get a 2160 x 3840 frame.
  final bool swapPortrait;

  /// Light, dark, or follow the Windows setting (S3.5).
  final ThemeMode themeMode;

  OutputOptions get output => OutputOptions(
    format: format,
    jpegQuality: jpegQuality,
    folder: outputFolder,
    shape: shape,
    swapPortrait: swapPortrait,
  );

  AppSettings copyWith({
    UpscaleModel? model,
    bool? detailBoost,
    bool? restoreFaces,
    OutputFormat? format,
    int? jpegQuality,
    String? Function()? outputFolder,
    OutputShape? shape,
    bool? swapPortrait,
    ThemeMode? themeMode,
  }) => AppSettings(
    model: model ?? this.model,
    detailBoost: detailBoost ?? this.detailBoost,
    restoreFaces: restoreFaces ?? this.restoreFaces,
    format: format ?? this.format,
    jpegQuality: jpegQuality ?? this.jpegQuality,
    outputFolder: outputFolder != null ? outputFolder() : this.outputFolder,
    shape: shape ?? this.shape,
    swapPortrait: swapPortrait ?? this.swapPortrait,
    themeMode: themeMode ?? this.themeMode,
  );

  Map<String, Object?> toJson() => {
    'model': model.name,
    'detailBoost': detailBoost,
    'restoreFaces': restoreFaces,
    'format': format.name,
    'jpegQuality': jpegQuality,
    'outputFolder': outputFolder,
    'shape': shape.name,
    'swapPortrait': swapPortrait,
    'theme': themeMode.name,
  };

  /// Reads each key on its own: a missing or invalid value gets its default
  /// and the rest are kept. Unknown keys are ignored.
  factory AppSettings.fromJson(Map<String, Object?> json) {
    const d = AppSettings();
    T? byName<T extends Enum>(List<T> values, Object? name) => values.where((v) => v.name == name).firstOrNull;
    final quality = json['jpegQuality'];
    final folder = json['outputFolder'];
    return AppSettings(
      model: byName(UpscaleModel.values, json['model']) ?? d.model,
      detailBoost: json['detailBoost'] is bool ? json['detailBoost'] as bool : d.detailBoost,
      restoreFaces: json['restoreFaces'] is bool ? json['restoreFaces'] as bool : d.restoreFaces,
      format: byName(OutputFormat.values, json['format']) ?? d.format,
      jpegQuality: quality is int && quality >= minJpegQuality && quality <= 100 ? quality : d.jpegQuality,
      outputFolder: folder is String && folder.isNotEmpty ? folder : null,
      shape: byName(OutputShape.values, json['shape']) ?? d.shape,
      swapPortrait: json['swapPortrait'] is bool ? json['swapPortrait'] as bool : d.swapPortrait,
      themeMode: byName(ThemeMode.values, json['theme']) ?? d.themeMode,
    );
  }

  @override
  bool operator ==(Object other) => other is AppSettings && mapEquals(other.toJson(), toJson());

  @override
  int get hashCode => Object.hashAll(toJson().values);

  @override
  String toString() => 'AppSettings${toJson()}';
}

/// Loads and saves [AppSettings] as JSON at [path].
class SettingsStore {
  SettingsStore(this.path);

  /// `%APPDATA%\Make4K\settings.json`, or null when APPDATA isn't set (the
  /// app then runs with defaults and remembers nothing).
  static SettingsStore? forCurrentUser() {
    final appData = Platform.environment['APPDATA'];
    if (appData == null || appData.isEmpty) return null;
    return SettingsStore(p.join(appData, 'Make4K', 'settings.json'));
  }

  final String path;

  /// Keys this version doesn't know (written by a newer Make4K). Kept and
  /// written back so switching versions doesn't lose them.
  Map<String, Object?> _unknown = const {};

  /// The saved settings, or defaults if the file is missing, unreadable or
  /// corrupt. Never throws.
  AppSettings load() {
    try {
      final file = File(path);
      if (!file.existsSync()) return const AppSettings();
      final json = jsonDecode(file.readAsStringSync());
      if (json is! Map<String, Object?>) return const AppSettings();
      final known = const AppSettings().toJson().keys.toSet();
      _unknown = {
        for (final e in json.entries)
          if (!known.contains(e.key)) e.key: e.value,
      };
      return AppSettings.fromJson(json);
    } on Object catch (e) {
      debugPrint('Settings not loaded ($path): $e');
      return const AppSettings();
    }
  }

  /// Saves [settings]. Writes a temporary file and renames it over the old
  /// one, so a crash mid-write never leaves a broken file. Returns false (and
  /// keeps the app running) if the file can't be written.
  bool save(AppSettings settings) {
    final tmp = File('$path.tmp');
    try {
      Directory(p.dirname(path)).createSync(recursive: true);
      const encoder = JsonEncoder.withIndent('  ');
      tmp.writeAsStringSync(encoder.convert({..._unknown, ...settings.toJson()}), flush: true);
      tmp.renameSync(path);
      return true;
    } on FileSystemException catch (e) {
      debugPrint('Settings not saved ($path): $e');
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } on FileSystemException {
        // nothing more to do
      }
      return false;
    }
  }
}
