import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../engine/engine_service.dart';
import '../platform/native_file.dart';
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
    this.note,
    this.shape,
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

  /// Something the user should know about the result, e.g. that only the
  /// first frame of an animated image was used.
  final String? note;

  /// How the original became the result (output shape, S2.2), in the
  /// original's upright pixels; null for results made without one (tests).
  /// The compare view uses it to line the original up with the result.
  final ShapePlan? shape;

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
  // A random name, created only if nothing has it, so the test never writes
  // to or deletes a file someone else put there (bug #90).
  // Deleted through its own handle when closed (bug #97).
  final probe = unpredictablePath(p.join(folder, '.make4k_write_test'), '');
  try {
    NativeFile.createNew(probe, deleteOnClose: true).close();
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
Future<SourceInfo> _decodeUprightInIsolate(
  String src,
  String dstPng,
  String alphaPng,
  OutputShape shape,
  bool swapPortrait,
) => Isolate.run(() => decodeUpright(src, dstPng, alphaPng: alphaPng, shape: shape, swapPortrait: swapPortrait));

Future<ImageDims> _resizeInIsolate(String src, String dstPng, int width, int height) =>
    Isolate.run(() => resizeTo(src, dstPng, width, height));

Future<ImageDims> _saveInIsolate(
  String src,
  String dst,
  int handle,
  bool jpeg,
  int quality,
  bool detailBoost,
  String? alphaPng,
  String? originalPng,
  String? beforeFacesPng,
  bool drawing,
  bool inOutputFolder,
  OutputShape shape,
  bool portraitFrame,
) => Isolate.run(
  () => saveFinal4K(
    src,
    dst,
    jpeg: jpeg,
    jpegQuality: quality,
    detailBoost: detailBoost,
    alphaPng: alphaPng,
    originalPng: originalPng,
    beforeFacesPng: beforeFacesPng,
    drawing: drawing,
    inOutputFolder: inOutputFolder,
    shape: shape,
    portraitFrame: portraitFrame,
    into: NativeFile.fromHandle(dst, handle),
  ),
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

    // Progress never goes back, also when an AI pass is retried.
    var shown = 0.0;
    void progress(UpscaleStage stage, double value) {
      if (value > shown) shown = value;
      onProgress?.call(stage, shown);
    }

    final input = p.absolute(inputPath);
    // Fail before any GPU work if the result couldn't be saved anyway.
    final folder = output.folder;
    if (folder != null) checkOutputFolder(folder);
    final tmp = await Directory.systemTemp.createTemp('make4k_');
    try {
      progress(UpscaleStage.preparing, 0);
      final sourcePng = p.join(tmp.path, 'source.png');
      var current = sourcePng;
      final alphaPng = p.join(tmp.path, 'alpha.png');
      final source = await _decodeUprightInIsolate(input, current, alphaPng, output.shape, output.swapPortrait);
      // The output shape (S2.2) decides which part of the image is used and
      // how big it is shown, and so how many AI passes it needs. With Fill,
      // the decoded image is already only the part that is kept, so faces
      // are restored on that part and their boxes line up.
      final portraitFrame = usesPortraitFrame(
        source.width,
        source.height,
        output.shape,
        swapPortrait: output.swapPortrait,
      );
      final shapePlan = planShape(source.width, source.height, output.shape, portraitFrame: portraitFrame);
      final passes = shapePlan.aiPasses;
      var size = (width: source.workWidth, height: source.workHeight);

      // Faces are restored only after an AI upscale: in images that are
      // already 4K, faces have more detail than GFPGAN's 512 px crop.
      final faces = restoreFaces && passes > 0;
      final faceShare = faces ? _faceShare : 0.0;
      final aiShare = passes == 0 ? 0.0 : 1 - _prepareShare - _saveShare - faceShare;
      for (var i = 0; i < passes; i++) {
        checkCancelled();
        // Big inputs are scaled down (memory and time), tiny ones enlarged
        // (the engine garbles them, bug #30).
        final engineSize = aiInputSize(size.width, size.height);
        if (engineSize != null) {
          final to = p.join(tmp.path, 'prescaled_$i.png');
          final r = await _resizeInIsolate(current, to, engineSize.width, engineSize.height);
          current = to;
          size = (width: r.width, height: r.height);
        }
        final out = p.join(tmp.path, 'ai_$i.png');
        void passProgress(double v) => progress(UpscaleStage.upscaling, _prepareShare + aiShare * (i + v) / passes);
        try {
          await engine.upscale(
            input: current,
            output: out,
            model: model,
            gpuId: gpuId,
            cancel: cancel,
            onProgress: passProgress,
          );
        } on EngineException {
          // One retry with small tiles: a full graphics card and driver
          // hiccups are the usual causes, and small tiles need the least
          // GPU memory. An empty result ("encode image failed", #41) is
          // retried too: a crash while writing looks the same, and sizes the
          // engine can never write get no AI pass at all (planAiPassesFor).
          // A second failure is reported.
          checkCancelled();
          await engine.upscale(
            input: current,
            output: out,
            model: model,
            gpuId: gpuId,
            tileSize: safeTileSize,
            cancel: cancel,
            onProgress: passProgress,
          );
        }
        current = out;
        size = (width: size.width * 4, height: size.height * 4);
      }

      int? facesRestored;
      String? faceError;
      String? beforeFaces;
      if (faces) {
        checkCancelled();
        progress(UpscaleStage.restoringFaces, _prepareShare + aiShare);
        final out = p.join(tmp.path, 'faces.png');
        try {
          facesRestored = await engine.restoreFaces(
            original: sourcePng,
            upscaled: current,
            output: out,
            cancel: cancel,
          );
          if (facesRestored > 0) beforeFaces = current;
          current = out;
        } on EngineException catch (e) {
          faceError = e.message; // keep the upscale; report that faces were skipped
        }
      }

      checkCancelled();
      progress(UpscaleStage.saving, _prepareShare + aiShare + faceShare);
      final jpeg = saveAsJpeg(input, hasAlpha: source.hasAlpha, format: output.format);
      // Never overwrites: the name is reserved until the image is saved. A
      // chosen output folder that went away during the upscale fails here
      // with the reason (never saved somewhere else instead).
      final (path: dest, :reserved, :error, :file) = reserveOutputPath(input, jpeg: jpeg, folder: folder);
      if (!reserved || file == null) {
        // Nothing is written unless the result's own name is ours (bug #90).
        final e = error ?? FileSystemException("Can't create the file", dest);
        throw SaveException(dest, describeSaveError(e, inOutputFolder: folder != null), e.toString());
      }
      final ImageDims result;
      try {
        result = await _saveInIsolate(
          current,
          dest,
          file.handle,
          jpeg,
          output.jpegQuality,
          detailBoost,
          source.hasAlpha ? alphaPng : null,
          passes > 0 ? sourcePng : null,
          beforeFaces,
          model == UpscaleModel.art,
          folder != null,
          output.shape,
          portraitFrame,
        );
      } on Object {
        discardReserved(file);
        rethrow;
      }
      file.close();
      progress(UpscaleStage.done, 1);

      return UpscaleResult(
        outputPath: dest,
        sourceWidth: source.width,
        sourceHeight: source.height,
        width: result.width,
        height: result.height,
        aiPasses: passes,
        facesRestored: facesRestored,
        faceError: faceError,
        note: source.note,
        shape: shapePlan,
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
