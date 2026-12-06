// Image work that runs in a background isolate (decode, rotate, resize, encode).
// Everything here takes and returns plain values so it can cross isolates.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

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
///
/// Transparency never goes to the engine: its own alpha handling corrupts the
/// output of some models (realesr-general-x4v3). For images with alpha,
/// [dstPng] gets the colours only and [alphaPng] the alpha channel as a
/// greyscale PNG, which [saveFinal4K] scales and puts back.
ImageDims decodeUpright(String src, String dstPng, {String? alphaPng}) {
  var upright = img.bakeOrientation(_read(src));
  if (upright.hasAlpha && alphaPng != null) {
    if (upright.hasPalette || upright.format != img.Format.uint8 || upright.numChannels != 4) {
      upright = upright.convert(format: img.Format.uint8, numChannels: 4);
    }
    final rgba = upright.toUint8List();
    final n = upright.width * upright.height;
    final rgb = Uint8List(n * 3), alpha = Uint8List(n);
    for (var i = 0; i < n; i++) {
      rgb[i * 3] = rgba[i * 4];
      rgb[i * 3 + 1] = rgba[i * 4 + 1];
      rgb[i * 3 + 2] = rgba[i * 4 + 2];
      alpha[i] = rgba[i * 4 + 3];
    }
    final w = upright.width, h = upright.height;
    File(dstPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: rgb.buffer, numChannels: 3), level: 1),
    );
    File(alphaPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: alpha.buffer, numChannels: 1), level: 1),
    );
    return (width: w, height: h, hasAlpha: true);
  }
  File(dstPng).writeAsBytesSync(img.encodePng(upright, level: 1));
  return _dims(upright);
}

/// Returns [rgb] with the greyscale PNG [alphaPng], scaled to fit, as alpha.
img.Image _withAlpha(img.Image rgb, String alphaPng) {
  final alpha = _resize(_read(alphaPng), rgb.width, rgb.height);
  final a = alpha.numChannels == 1 && alpha.format == img.Format.uint8
      ? alpha.toUint8List()
      : Uint8List.fromList([for (final px in alpha) px.r.toInt()]);
  final src = rgb.format == img.Format.uint8 && rgb.numChannels >= 3 && !rgb.hasPalette
      ? rgb
      : rgb.convert(format: img.Format.uint8, numChannels: 3);
  final s = src.toUint8List(), ch = src.numChannels;
  final n = src.width * src.height;
  final out = Uint8List(n * 4);
  for (var i = 0; i < n; i++) {
    out[i * 4] = s[i * ch];
    out[i * 4 + 1] = s[i * ch + 1];
    out[i * 4 + 2] = s[i * ch + 2];
    out[i * 4 + 3] = a[i];
  }
  return img.Image.fromBytes(width: src.width, height: src.height, bytes: out.buffer, numChannels: 4);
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
ImageDims saveFinal4K(String src, String dst, {required bool jpeg, bool detailBoost = false, String? alphaPng}) {
  final image = _read(src);
  final size = outputSize(image.width, image.height);
  var out = _resize(image, size.width, size.height);
  if (detailBoost) out = applyDetailBoost(out);
  if (alphaPng != null) out = _withAlpha(out, alphaPng);
  final bytes = jpeg ? img.encodeJpg(out, quality: 95) : img.encodePng(out, level: 6);
  final part = File('$dst.part');
  part.writeAsBytesSync(bytes, flush: true);
  part.renameSync(dst);
  return _dims(out);
}

/// Upright RGBA pixels of an image, for showing it on screen.
typedef UprightPixels = ({int width, int height, int sourceWidth, int sourceHeight, Uint8List rgba});

/// Decodes [src], applies its EXIF rotation and, when it is larger than
/// [maxWidth] × [maxHeight], shrinks it to fit. Returns straight RGBA8 pixels.
/// Used by the compare view for photos Flutter's own decoder might not turn
/// upright.
UprightPixels decodeUprightRgba(String src, {int? maxWidth, int? maxHeight}) {
  var image = img.bakeOrientation(_read(src));
  final sourceWidth = image.width, sourceHeight = image.height;
  if (maxWidth != null && maxHeight != null && (image.width > maxWidth || image.height > maxHeight)) {
    final scale = math.min(maxWidth / image.width, maxHeight / image.height);
    image = _resize(
      image,
      (image.width * scale).round().clamp(1, maxWidth),
      (image.height * scale).round().clamp(1, maxHeight),
    );
  }
  if (image.hasPalette || image.format != img.Format.uint8 || image.numChannels != 4) {
    image = image.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
  }
  return (
    width: image.width,
    height: image.height,
    sourceWidth: sourceWidth,
    sourceHeight: sourceHeight,
    rgba: image.toUint8List(),
  );
}
