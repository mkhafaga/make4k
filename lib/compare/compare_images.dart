import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../pipeline/image_ops.dart';
import '../queue/image_header.dart';

/// A decoded image for the compare view, and the size of the file it came
/// from (the image itself may be decoded smaller).
typedef ShownImage = ({ui.Image image, int sourceWidth, int sourceHeight});

/// The two images being compared. The caller owns them and must dispose them.
typedef CompareImages = ({ShownImage original, ShownImage result});

/// Loads the original and the 4K result. Swappable in tests.
typedef CompareLoader = Future<CompareImages> Function(String originalPath, String resultPath);

// Isolate jobs, built in top-level functions so the closures capture only
// plain values (see upscale_pipeline.dart).
Future<int> _orientationInIsolate(String path) => Isolate.run(() => readExifOrientation(path));

Future<UprightPixels> _uprightInIsolate(String path, int? maxWidth, int? maxHeight) =>
    Isolate.run(() => decodeUprightRgba(path, maxWidth: maxWidth, maxHeight: maxHeight));

/// Decodes both images once, at full resolution. The original is turned
/// upright and, if it is bigger than the result, decoded at the result's size
/// (it is only ever shown in the result's coordinate space).
Future<CompareImages> loadCompareImages(String originalPath, String resultPath) async {
  final result = await loadShownImage(resultPath);
  try {
    final original = await loadShownImage(originalPath, maxWidth: result.image.width, maxHeight: result.image.height);
    return (original: original, result: result);
  } on Object {
    result.image.dispose();
    rethrow;
  }
}

/// Decodes [path] upright, no larger than [maxWidth] × [maxHeight].
Future<ShownImage> loadShownImage(String path, {int? maxWidth, int? maxHeight}) async {
  // JPEGs tagged as rotated are decoded in an isolate with the EXIF rotation
  // applied; everything else goes through Flutter's fast native decoder.
  if (await _orientationInIsolate(path) != 1) {
    final px = await _uprightInIsolate(path, maxWidth, maxHeight);
    final image = await _fromPixels(px.rgba, px.width, px.height);
    return (image: image, sourceWidth: px.sourceWidth, sourceHeight: px.sourceHeight);
  }

  final buffer = await ui.ImmutableBuffer.fromUint8List(await File(path).readAsBytes());
  final ui.ImageDescriptor descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } finally {
    buffer.dispose();
  }
  try {
    final w = descriptor.width, h = descriptor.height;
    int? targetWidth, targetHeight;
    if (maxWidth != null && maxHeight != null && (w > maxWidth || h > maxHeight)) {
      final scale = math.min(maxWidth / w, maxHeight / h);
      targetWidth = (w * scale).round().clamp(1, maxWidth);
      targetHeight = (h * scale).round().clamp(1, maxHeight);
    }
    final codec = await descriptor.instantiateCodec(targetWidth: targetWidth, targetHeight: targetHeight);
    try {
      final frame = await codec.getNextFrame();
      return (image: frame.image, sourceWidth: w, sourceHeight: h);
    } finally {
      codec.dispose();
    }
  } finally {
    descriptor.dispose();
  }
}

Future<ui.Image> _fromPixels(Uint8List rgba, int width, int height) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
  final descriptor = ui.ImageDescriptor.raw(buffer, width: width, height: height, pixelFormat: ui.PixelFormat.rgba8888);
  try {
    final codec = await descriptor.instantiateCodec();
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  } finally {
    descriptor.dispose();
    buffer.dispose();
  }
}
