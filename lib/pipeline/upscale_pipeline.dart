import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../engine/engine_service.dart';
import 'image_ops.dart';
import 'upscale_plan.dart';

enum UpscaleStage { preparing, upscaling, saving, done }

typedef UpscaleProgress = void Function(UpscaleStage stage, double overall);

class UpscaleResult {
  const UpscaleResult({
    required this.outputPath,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    required this.aiPasses,
  });

  final String outputPath;
  final int sourceWidth;
  final int sourceHeight;
  final int width;
  final int height;
  final int aiPasses;

  @override
  String toString() =>
      '${sourceWidth}x$sourceHeight -> ${width}x$height (${describePlan(aiPasses)}) -> $outputPath';
}

/// Turns one image into a 4K image saved next to the original.
abstract class Upscaler {
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
  });
}

class UpscalePipeline implements Upscaler {
  UpscalePipeline(this.engine);

  final EngineService engine;

  // Share of the progress bar for each stage.
  static const _prepareShare = 0.05;
  static const _saveShare = 0.15;

  @override
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
  }) async {
    void checkCancelled() {
      if (cancel?.isCancelled ?? false) throw UpscaleCancelled();
    }

    final input = p.absolute(inputPath);
    final tmp = await Directory.systemTemp.createTemp('make4k_');
    try {
      onProgress?.call(UpscaleStage.preparing, 0);
      var current = p.join(tmp.path, 'source.png');
      final uprightPng = current;
      final source = await Isolate.run(() => decodeUpright(input, uprightPng));
      final longSide = source.width > source.height ? source.width : source.height;
      final passes = planAiPasses(longSide);
      var size = (width: source.width, height: source.height);

      final aiShare = passes == 0 ? 0.0 : 1 - _prepareShare - _saveShare;
      for (var i = 0; i < passes; i++) {
        checkCancelled();
        if (size.width > maxAiInput || size.height > maxAiInput) {
          final from = current;
          final to = p.join(tmp.path, 'prescaled_$i.png');
          final r = await Isolate.run(() => resizeLongSide(from, to, maxAiInput));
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
          onProgress: (v) => onProgress?.call(
            UpscaleStage.upscaling,
            _prepareShare + aiShare * (i + v) / passes,
          ),
        );
        current = out;
        size = (width: size.width * 4, height: size.height * 4);
      }

      checkCancelled();
      onProgress?.call(UpscaleStage.saving, _prepareShare + aiShare);
      final jpeg = saveAsJpeg(input, hasAlpha: source.hasAlpha);
      final dest = uniqueOutputPath(input, jpeg: jpeg, exists: (f) => File(f).existsSync());
      final from = current;
      final result = await Isolate.run(() => saveFinal4K(from, dest, jpeg: jpeg));
      onProgress?.call(UpscaleStage.done, 1);

      return UpscaleResult(
        outputPath: dest,
        sourceWidth: source.width,
        sourceHeight: source.height,
        width: result.width,
        height: result.height,
        aiPasses: passes,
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
