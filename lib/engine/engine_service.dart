import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// AI models shipped with the app.
enum UpscaleModel {
  /// Best for compressed phone and chat photos: cleans up noise and blocks.
  photo('realesrgan-x4plus'),

  /// Best for good-quality photos: truer shapes and colours, less "painted".
  natural('realesr-general-x4v3'),

  /// Drawings, anime and illustrations.
  art('realesrgan-x4plus-anime');

  const UpscaleModel(this.engineName);

  /// Name passed to the engine's `-n` option (also the model file name).
  final String engineName;
}

enum GpuKind { dedicated, integrated, software }

/// A Vulkan device as reported by the engine.
class GpuDevice {
  const GpuDevice(this.id, this.name);

  final int id;
  final String name;

  GpuKind get kind {
    final n = name.toLowerCase();
    if (n.contains('llvmpipe') ||
        n.contains('lavapipe') ||
        n.contains('swiftshader') ||
        n.contains('basic render')) {
      return GpuKind.software;
    }
    if (n.contains('nvidia')) return GpuKind.dedicated;
    // Intel Arc A/B-series cards are dedicated; "Intel Arc Graphics" is the iGPU.
    if (RegExp(r'arc\(tm\) [ab]\d{3}').hasMatch(n)) return GpuKind.dedicated;
    if (n.endsWith('graphics') || n.contains('uhd') || n.contains('iris')) {
      return GpuKind.integrated;
    }
    return GpuKind.dedicated;
  }

  @override
  String toString() => '[$id $name]';
}

/// Parses the device list the engine prints at start-up, e.g.
/// `[1 NVIDIA GeForce RTX 4070 Laptop GPU]  queueC=2[8]  queueG=0[16]  queueT=1[2]`.
List<GpuDevice> parseDevices(String engineOutput) {
  final seen = <int>{};
  final devices = <GpuDevice>[];
  final re = RegExp(r'^\[(\d+) (.+?)\]\s+queueC=', multiLine: true);
  for (final m in re.allMatches(engineOutput)) {
    final id = int.parse(m.group(1)!);
    if (seen.add(id)) devices.add(GpuDevice(id, m.group(2)!.trim()));
  }
  return devices;
}

/// Best device for upscaling: dedicated, then integrated, then software.
GpuDevice? pickBestGpu(List<GpuDevice> devices) {
  if (devices.isEmpty) return null;
  final sorted = [...devices]
    ..sort((a, b) {
      final k = a.kind.index.compareTo(b.kind.index);
      return k != 0 ? k : a.id.compareTo(b.id);
    });
  return sorted.first;
}

/// Parses a progress line such as `37.50%` into 0.375.
double? parseProgress(String line) {
  final m = RegExp(r'^\s*(\d+(?:\.\d+)?)%\s*$').firstMatch(line);
  if (m == null) return null;
  return (double.parse(m.group(1)!) / 100).clamp(0.0, 1.0);
}

/// What the engine can do on this PC.
class EngineStatus {
  const EngineStatus._({
    required this.installed,
    this.devices = const [],
    this.selected,
    this.error,
  });

  factory EngineStatus.missing() => const EngineStatus._(installed: false);

  factory EngineStatus.fromDevices(List<GpuDevice> devices, {String? error}) =>
      EngineStatus._(
        installed: true,
        devices: devices,
        selected: pickBestGpu(devices),
        error: error,
      );

  final bool installed;
  final List<GpuDevice> devices;
  final GpuDevice? selected;
  final String? error;

  bool get ready => installed && selected != null;

  /// True when only integrated or software graphics are available.
  bool get slow => selected != null && selected!.kind != GpuKind.dedicated;
}

class EngineException implements Exception {
  EngineException(this.message, [this.details = '']);

  final String message;
  final String details;

  @override
  String toString() =>
      details.isEmpty ? 'EngineException: $message' : 'EngineException: $message\n$details';
}

class UpscaleCancelled implements Exception {
  @override
  String toString() => 'Upscale cancelled';
}

/// Lets the caller stop a running upscale.
class CancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }
}

const _lenientUtf8 = Utf8Codec(allowMalformed: true);

/// Exit codes of crashed Windows programs are NTSTATUS values such as
/// 0xC0000005 (access violation); those read better in hex.
String describeExitCode(int code) =>
    code < -0xFFFF ? '0x${(code & 0xFFFFFFFF).toRadixString(16).toUpperCase().padLeft(8, '0')}' : '$code';

/// Tile size for a retry after the engine failed: the smallest the engine
/// picks by itself (its automatic choice is 32 to 200 px by GPU memory), so it
/// needs the least GPU memory, at some cost in speed.
const safeTileSize = 32;

/// Runs the bundled realesrgan-ncnn-vulkan executable.
class EngineService {
  // Absolute: the engine runs with its own folder as working directory, so a
  // relative path would point somewhere else.
  EngineService({String? engineDir}) : engineDir = p.absolute(engineDir ?? defaultEngineDir());

  /// The build copies the engine to `<app folder>/engine`.
  static String defaultEngineDir() =>
      p.join(p.dirname(Platform.resolvedExecutable), 'engine');

  final String engineDir;

  /// Called with each engine process right after it starts. For tests that
  /// need to kill the engine mid-run, as a crash would.
  void Function(Process process)? onEngineStarted;

  String get exePath => p.join(engineDir, 'realesrgan-ncnn-vulkan.exe');
  String get modelsDir => p.join(engineDir, 'models');

  bool get isInstalled =>
      File(exePath).existsSync() &&
      UpscaleModel.values.every((m) =>
          File(p.join(modelsDir, '${m.engineName}.param')).existsSync() &&
          File(p.join(modelsDir, '${m.engineName}.bin')).existsSync());

  /// Lists the GPUs the engine can use and picks the best one.
  ///
  /// Asking for a device id that cannot exist makes the engine print every
  /// device and exit straight away, without loading a model.
  Future<EngineStatus> probe() async {
    if (!isInstalled) return EngineStatus.missing();
    final tmp = Directory.systemTemp.path;
    try {
      final r = await Process.run(
        exePath,
        ['-i', p.join(tmp, 'make4k_probe_none.png'), '-o', p.join(tmp, 'make4k_probe_out.png'), '-g', '999'],
        workingDirectory: engineDir,
        stdoutEncoding: _lenientUtf8,
        stderrEncoding: _lenientUtf8,
      ).timeout(const Duration(seconds: 30));
      final out = '${r.stderr}\n${r.stdout}';
      final devices = parseDevices(out);
      return EngineStatus.fromDevices(
        devices,
        error: devices.isEmpty ? _tail(out) : null,
      );
    } on Object catch (e) {
      return EngineStatus.fromDevices(const [], error: e.toString());
    }
  }

  /// Upscales [input] 4x with [model] on [gpuId] and writes a PNG to [output].
  ///
  /// Reports progress (0..1) through [onProgress]. Throws [UpscaleCancelled]
  /// if [cancel] fires, or [EngineException] if the engine fails.
  Future<void> upscale({
    required String input,
    required String output,
    required UpscaleModel model,
    required int gpuId,
    int tileSize = 0,
    void Function(double progress)? onProgress,
    CancelToken? cancel,
  }) async {
    if (!isInstalled) throw EngineException('AI engine not found in $engineDir');
    if (cancel?.isCancelled ?? false) throw UpscaleCancelled();
    // The engine runs in its own folder, so relative paths would resolve there.
    input = p.absolute(input);
    output = p.absolute(output);
    // A stale file would hide a failure: the engine exits with 0 even when it
    // can't decode the input, so success is judged by the output appearing.
    _deleteQuietly(output);

    final process = await Process.start(
      exePath,
      [
        '-i', input,
        '-o', output,
        '-n', model.engineName,
        '-s', '4',
        '-g', '$gpuId',
        '-t', '$tileSize',
        '-m', modelsDir,
        '-f', 'png',
      ],
      workingDirectory: engineDir,
    );
    cancel?._onCancel = () => process.kill();
    if (cancel?.isCancelled ?? false) process.kill(); // cancelled while starting
    onEngineStarted?.call(process);

    final log = StringBuffer();
    void onLine(String line) {
      final value = parseProgress(line);
      if (value != null) {
        onProgress?.call(value);
      } else {
        log.writeln(line);
      }
    }

    final done = Future.wait([
      process.stderr.transform(_lenientUtf8.decoder).transform(const LineSplitter()).forEach(onLine),
      process.stdout.transform(_lenientUtf8.decoder).transform(const LineSplitter()).forEach(onLine),
    ]);
    final exitCode = await process.exitCode;
    await done;
    cancel?._onCancel = null;

    if (cancel?.isCancelled ?? false) {
      _deleteQuietly(output);
      throw UpscaleCancelled();
    }
    final text = log.toString();
    // ncnn reports a full GPU but may still exit with 0 and write a black or
    // partial image, so its messages decide too.
    final outOfMemory = RegExp(r'vkAllocateMemory failed|out of (device )?memory', caseSensitive: false)
        .hasMatch(text);
    if (exitCode != 0 || outOfMemory) {
      _deleteQuietly(output);
      throw EngineException(
        outOfMemory
            ? 'The graphics card ran out of memory'
            : 'AI engine failed (exit code ${describeExitCode(exitCode)})',
        _tail(text),
      );
    }
    // The engine also exits with 0 when it can't write the result ("encode
    // image failed"), leaving no file or an empty one.
    if (!_hasContent(output)) {
      _deleteQuietly(output);
      throw EngineException('AI engine produced no image: ${_lastLine(text) ?? 'no output written'}', _tail(text));
    }
    onProgress?.call(1.0);
  }

  /// Face restoration helper and its files (S2.7), in `engine/faces`.
  String get facesDir => p.join(engineDir, 'faces');
  String get facesExePath => p.join(facesDir, 'make4k_faces.exe');

  bool get facesInstalled =>
      File(facesExePath).existsSync() &&
      ['gfpgan_v1.4.onnx', 'yunet_2023mar.onnx', 'onnxruntime.dll', 'DirectML.dll']
          .every((f) => File(p.join(facesDir, f)).existsSync());

  /// Finds faces in [original], restores the small ones with GFPGAN and blends
  /// them into [upscaled], writing a PNG to [output]. Returns how many faces
  /// were restored. [cpu] skips the GPU (tests and machines without DirectX 12).
  Future<int> restoreFaces({
    required String original,
    required String upscaled,
    required String output,
    bool cpu = false,
    CancelToken? cancel,
  }) async {
    if (!facesInstalled) throw EngineException('Face restoration files not found in $facesDir');
    if (cancel?.isCancelled ?? false) throw UpscaleCancelled();
    output = p.absolute(output);
    _deleteQuietly(output);
    final process = await Process.start(
      facesExePath,
      [p.absolute(original), p.absolute(upscaled), output, if (cpu) '--cpu'],
      workingDirectory: facesDir,
    );
    cancel?._onCancel = () => process.kill();
    if (cancel?.isCancelled ?? false) process.kill();

    final log = StringBuffer();
    var restored = 0;
    final done = Future.wait([
      process.stdout.transform(_lenientUtf8.decoder).transform(const LineSplitter()).forEach((line) {
        final m = RegExp(r'^restored (\d+)').firstMatch(line.trim());
        if (m != null) restored = int.parse(m.group(1)!);
        log.writeln(line);
      }),
      process.stderr.transform(_lenientUtf8.decoder).transform(const LineSplitter()).forEach(log.writeln),
    ]);
    final exitCode = await process.exitCode;
    await done;
    cancel?._onCancel = null;

    if (cancel?.isCancelled ?? false) {
      _deleteQuietly(output);
      throw UpscaleCancelled();
    }
    if (exitCode != 0) {
      _deleteQuietly(output);
      throw EngineException('Face restoration failed (exit code ${describeExitCode(exitCode)})', _tail(log.toString()));
    }
    if (!_hasContent(output)) {
      _deleteQuietly(output);
      throw EngineException(
          'Face restoration produced no image: ${_lastLine(log.toString()) ?? 'no output written'}',
          _tail(log.toString()));
    }
    return restored;
  }

  static void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } on FileSystemException {
      // Best effort.
    }
  }

  /// True when [path] exists and is not empty.
  static bool _hasContent(String path) {
    try {
      return File(path).lengthSync() > 0;
    } on FileSystemException {
      return false;
    }
  }

  /// Last non-blank line of [text], or null if there is none.
  static String? _lastLine(String text) {
    final lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty);
    return lines.isEmpty ? null : lines.last;
  }

  static String _tail(String text, [int lines = 8]) {
    final all = text.trim().split(RegExp(r'\r?\n'));
    return all.sublist(all.length > lines ? all.length - lines : 0).join('\n');
  }
}
