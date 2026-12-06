import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../engine/engine_service.dart';
import 'image_ops.dart';
import 'upscale_plan.dart';

enum UpscaleStage { preparing, upscaling, restoringFaces, saving, done }

typedef UpscaleProgress = void Function(UpscaleStage stage, double overall);

class UpscaleResult {
  const UpscaleResult({
    required this.outputPath,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    required this.aiPasses,
    this.facesRestored,
    this.faceError,
  });

  final String outputPath;
  final int sourceWidth;
  final int sourceHeight;
  final int width;
  final int height;
  final int aiPasses;

  /// Faces restored, or null when face restoration was off or didn't run.
  final int? facesRestored;

  /// Why face restoration failed; the image was saved without it.
  final String? faceError;

  @override
  String toString() => '${sourceWidth}x$sourceHeight -> ${width}x$height (${describePlan(aiPasses)}) -> $outputPath';
}

/// The chosen output folder is missing or can't be written to. The image
/// fails with this reason; it is never saved somewhere else instead.
class OutputFolderException implements Exception {
  OutputFolderException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Throws [OutputFolderException] unless [folder] exists and accepts new
/// files. Windows ignores the read-only flag on folders, and a folder whose
/// permissions forbid writing may not even report that it exists, so the
/// test is to create (and remove) a small file there and look at the error.
void checkOutputFolder(String folder) {
  final probe = File(p.join(folder, '.make4k_write_test_$pid'));
  try {
    probe.writeAsBytesSync(const [], flush: true);
    probe.deleteSync();
  } on FileSystemException catch (e) {
    final reason = switch (e.osError?.errorCode) {
      2 || 3 => 'The output folder no longer exists', // file / path not found
      5 => "Can't save to the output folder (no permission)", // access denied
      _ => "Can't save to the output folder (${e.osError?.message.trim() ?? e.message})",
    };
    throw OutputFolderException('$reason: $folder');
  }
}

/// Turns one image into a 4K image, saved next to the original or in the
/// folder chosen in [OutputOptions].
abstract class Upscaler {
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
    bool detailBoost = true,
    bool restoreFaces = false,
    OutputOptions output = const OutputOptions(),
  });
}

// Isolate jobs. Each closure is built here, in a scope holding only plain
// arguments: a closure built inside run() would drag run()'s whole context
// (including onProgress, which can reach the widget tree) into the isolate
// message and fail with "object is unsendable".
Future<ImageDims> _decodeUprightInIsolate(String src, String dstPng, String alphaPng) =>
    Isolate.run(() => decodeUpright(src, dstPng, alphaPng: alphaPng));

Future<ImageDims> _resizeInIsolate(String src, String dstPng, int longSide) =>
    Isolate.run(() => resizeLongSide(src, dstPng, longSide));

Future<ImageDims> _saveInIsolate(String src, String dst, bool jpeg, int quality, bool detailBoost, String? alphaPng) =>
    Isolate.run(
      () => saveFinal4K(src, dst, jpeg: jpeg, jpegQuality: quality, detailBoost: detailBoost, alphaPng: alphaPng),
    );

class UpscalePipeline implements Upscaler {
  UpscalePipeline(this.engine);

  final EngineService engine;

  // Share of the progress bar for each stage.
  static const _prepareShare = 0.05;
  static const _saveShare = 0.15;
  static const _faceShare = 0.10;

  @override
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
    bool detailBoost = true,
    bool restoreFaces = false,
    OutputOptions output = const OutputOptions(),
  }) async {
    void checkCancelled() {
      if (cancel?.isCancelled ?? false) throw UpscaleCancelled();
    }

    final input = p.absolute(inputPath);
    // Fail before any GPU work if the result couldn't be saved anyway.
    final folder = output.folder;
    if (folder != null) checkOutputFolder(folder);
    final tmp = await Directory.systemTemp.createTemp('make4k_');
    try {
      onProgress?.call(UpscaleStage.preparing, 0);
      final sourcePng = p.join(tmp.path, 'source.png');
      var current = sourcePng;
      final alphaPng = p.join(tmp.path, 'alpha.png');
      final source = await _decodeUprightInIsolate(input, current, alphaPng);
      final longSide = source.width > source.height ? source.width : source.height;
      final passes = planAiPasses(longSide);
      var size = (width: source.width, height: source.height);

      // Faces are restored only after an AI upscale: in images that are
      // already 4K, faces have more detail than GFPGAN's 512 px crop.
      final faces = restoreFaces && passes > 0;
      final faceShare = faces ? _faceShare : 0.0;
      final aiShare = passes == 0 ? 0.0 : 1 - _prepareShare - _saveShare - faceShare;
      for (var i = 0; i < passes; i++) {
        checkCancelled();
        if (size.width > maxAiInput || size.height > maxAiInput) {
          final to = p.join(tmp.path, 'prescaled_$i.png');
          final r = await _resizeInIsolate(current, to, maxAiInput);
          current = to;
          size = (width: r.width, height: r.height);
        }
        final out = p.join(tmp.path, 'ai_$i.png');
        await engine.upscale(
          input: current,
          output: out,
          model: model,
          gpuId: gpuId,
          cancel: cancel,
          onProgress: (v) => onProgress?.call(UpscaleStage.upscaling, _prepareShare + aiShare * (i + v) / passes),
        );
        current = out;
        size = (width: size.width * 4, height: size.height * 4);
      }

      int? facesRestored;
      String? faceError;
      if (faces) {
        checkCancelled();
        onProgress?.call(UpscaleStage.restoringFaces, _prepareShare + aiShare);
        final out = p.join(tmp.path, 'faces.png');
        try {
          facesRestored = await engine.restoreFaces(
            original: sourcePng,
            upscaled: current,
            output: out,
            cancel: cancel,
          );
          current = out;
        } on EngineException catch (e) {
          faceError = e.message; // keep the upscale; report that faces were skipped
        }
      }

      checkCancelled();
      onProgress?.call(UpscaleStage.saving, _prepareShare + aiShare + faceShare);
      final jpeg = saveAsJpeg(input, hasAlpha: source.hasAlpha, format: output.format);
      if (folder != null) checkOutputFolder(folder); // it may have gone during the upscale
      final dest = uniqueOutputPath(input, jpeg: jpeg, folder: folder, exists: (f) => File(f).existsSync());
      final result = await _saveInIsolate(
        current,
        dest,
        jpeg,
        output.jpegQuality,
        detailBoost,
        source.hasAlpha ? alphaPng : null,
      );
      onProgress?.call(UpscaleStage.done, 1);

      return UpscaleResult(
        outputPath: dest,
        sourceWidth: source.width,
        sourceHeight: source.height,
        width: result.width,
        height: result.height,
        aiPasses: passes,
        facesRestored: facesRestored,
        faceError: faceError,
      );
    } finally {
      try {
        await tmp.delete(recursive: true);
      } on FileSystemException {
        // Temp files are cleaned up by Windows eventually.
      }
    }
  }
}
