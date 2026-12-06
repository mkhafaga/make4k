// Image work that runs in a background isolate (decode, rotate, resize, encode).
// Everything here takes and returns plain values so it can cross isolates.
import 'dart:io';

import 'package:image/image.dart' as img;

import 'detail_boost.dart';
import 'upscale_plan.dart';

class ImageDecodeException implements Exception {
  ImageDecodeException(this.path);

  final String path;

  @override
  String toString() => 'Cannot read $path as an image (unsupported or damaged file).';
}

typedef ImageDims = ({int width, int height, bool hasAlpha});

img.Image _read(String path) {
  final image = img.decodeImage(File(path).readAsBytesSync());
  if (image == null) throw ImageDecodeException(path);
  return image;
}

ImageDims _dims(img.Image i) => (width: i.width, height: i.height, hasAlpha: i.hasAlpha);

/// Decodes [src], applies the camera's EXIF rotation, and writes an upright PNG
/// to [dstPng] (the engine reads only jpg/png/webp, and ignores EXIF rotation).
ImageDims decodeUpright(String src, String dstPng) {
  final upright = img.bakeOrientation(_read(src));
  File(dstPng).writeAsBytesSync(img.encodePng(upright, level: 1));
  return _dims(upright);
}

img.Image _resize(img.Image image, int width, int height) {
  if (image.width == width && image.height == height) return image;
  // Averaging avoids aliasing when shrinking a lot; cubic is sharper otherwise.
  final shrinkingALot = width * 2 < image.width || height * 2 < image.height;
  return img.copyResize(
    image,
    width: width,
    height: height,
    interpolation: shrinkingALot ? img.Interpolation.average : img.Interpolation.cubic,
  );
}

/// Scales the PNG [src] so its longest side is [longSide] and writes a PNG.
ImageDims resizeLongSide(String src, String dstPng, int longSide) {
  final image = _read(src);
  final scale = longSide / (image.width > image.height ? image.width : image.height);
  final out = _resize(
    image,
    (image.width * scale).round().clamp(1, longSide),
    (image.height * scale).round().clamp(1, longSide),
  );
  File(dstPng).writeAsBytesSync(img.encodePng(out, level: 1));
  return _dims(out);
}

/// Resizes [src] to 4K (longest side exactly 3840) and saves it to [dst] as
/// JPEG (quality 95) or PNG, sharpened with [applyDetailBoost] when
/// [detailBoost] is on. Writes to a temporary `.part` file first so a
/// failure never leaves a half-written result.
ImageDims saveFinal4K(String src, String dst, {required bool jpeg, bool detailBoost = false}) {
  final image = _read(src);
  final size = outputSize(image.width, image.height);
  var out = _resize(image, size.width, size.height);
  if (detailBoost) out = applyDetailBoost(out);
  final bytes = jpeg ? img.encodeJpg(out, quality: 95) : img.encodePng(out, level: 6);
  final part = File('$dst.part');
  part.writeAsBytesSync(bytes, flush: true);
  part.renameSync(dst);
  return _dims(out);
}
