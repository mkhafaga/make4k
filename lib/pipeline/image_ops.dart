// Image work that runs in a background isolate (decode, rotate, resize, encode).
// Everything here takes and returns plain values so it can cross isolates.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'detail_boost.dart';
import 'upscale_plan.dart';

/// An image Make4K can't read, with a short reason the user can act on.
class ImageDecodeException implements Exception {
  ImageDecodeException(this.path, [this.message = defaultMessage, this.details = '']);

  static const defaultMessage = "Can't read this image (unsupported or damaged file)";

  final String path;

  /// Shown in the queue, e.g. "The file is empty (0 bytes)".
  final String message;

  /// Extra detail for the log file (decoder or system error).
  final String details;

  @override
  String toString() => '$message: $path';
}

/// The 4K image couldn't be written next to the original.
class SaveException implements Exception {
  SaveException(this.path, this.message, [this.details = '']);

  /// Where the 4K image was going to be saved.
  final String path;
  final String message;
  final String details;

  @override
  String toString() => '$message: $path';
}

/// Largest image Make4K decodes: 2^28 pixels (e.g. 16384 x 16384), the image
/// package's own limit. Bigger images would need several GB of memory.
const maxImagePixels = 1 << 28;

typedef ImageDims = ({int width, int height, bool hasAlpha});

/// What [decodeUpright] found: the upright size of the original, whether it
/// has transparency, and a note for the user (e.g. only the first frame of an
/// animation was used).
typedef SourceInfo = ({int width, int height, bool hasAlpha, String? note});

const damagedMessage = 'The image file is damaged or incomplete';

String _megapixels(int pixels) => (pixels / 1e6).toStringAsFixed(0);

String tooLargeMessage(int width, int height) =>
    'Too large: ${_megapixels(width * height)} megapixels (the limit is ${_megapixels(maxImagePixels)})';

/// The short reason shown when a file can't be decoded. [head] is the start
/// of the file, [length] its full size and [error] the decoder's complaint.
String diagnoseUnreadable(Uint8List head, int length, {String? error}) {
  if (length == 0) return 'The file is empty (0 bytes)';
  // HEIF family (iPhone photos, AVIF): an ISO box "ftyp" at byte 4, then the brand.
  if (head.length >= 12 && String.fromCharCodes(head.sublist(4, 8)) == 'ftyp') {
    final brand = String.fromCharCodes(head.sublist(8, 12));
    if (brand.startsWith('avi')) return "AVIF images aren't supported yet. Convert it to JPEG or PNG first.";
    if (const {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1'}.contains(brand)) {
      return "HEIC photos aren't supported yet. Convert it to JPEG first (in Photos: Save as).";
    }
  }
  if (_hasImageSignature(head)) {
    // The decoder refuses sizes over its pixel limit before reading pixels.
    if (error != null && error.contains('exceed the maximum')) {
      return 'Too large: more than ${_megapixels(maxImagePixels)} megapixels';
    }
    return damagedMessage;
  }
  return "Not an image Make4K can read (the file isn't JPEG, PNG, WebP, BMP, GIF or TIFF)";
}

bool _startsWith(Uint8List b, List<int> sig, [int at = 0]) {
  if (b.length < at + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[at + i] != sig[i]) return false;
  }
  return true;
}

/// True when [b] starts like a format Make4K reads.
bool _hasImageSignature(Uint8List b) =>
    _startsWith(b, const [0xFF, 0xD8]) || // JPEG
    _startsWith(b, const [0x89, 0x50, 0x4E, 0x47]) || // PNG
    _startsWith(b, 'GIF8'.codeUnits) ||
    _startsWith(b, 'BM'.codeUnits) ||
    _startsWith(b, const [0x49, 0x49, 0x2A, 0x00]) || // TIFF, little-endian
    _startsWith(b, const [0x4D, 0x4D, 0x00, 0x2A]) || // TIFF, big-endian
    (_startsWith(b, 'RIFF'.codeUnits) && _startsWith(b, 'WEBP'.codeUnits, 8));

/// True when the JPEG [b] ends before its end-of-image marker, as after an
/// interrupted download or copy. The decoder fills the missing part with grey
/// without complaint, so this is checked separately. Walks the marker
/// segments rather than looking at the last bytes: phones append data (e.g.
/// motion-photo video) after the end marker.
bool jpegIsTruncated(Uint8List b) {
  if (!_startsWith(b, const [0xFF, 0xD8])) return false;
  bool isRst(int m) => m >= 0xD0 && m <= 0xD7;
  var i = 2;
  while (i + 1 < b.length) {
    if (b[i] != 0xFF) {
      i++; // stray byte between segments: tolerated, as decoders do
      continue;
    }
    final m = b[i + 1];
    if (m == 0xD9) return false; // end of image
    if (m == 0xFF) {
      i++; // fill byte
      continue;
    }
    if (m == 0x00 || m == 0x01 || isRst(m)) {
      i += 2; // markers without a length
      continue;
    }
    if (i + 3 >= b.length) return true;
    i += 2 + ((b[i + 2] << 8) | b[i + 3]);
    if (m == 0xDA) {
      // Scan data runs to the next marker; 0xFF00 is an escaped 0xFF byte.
      while (i + 1 < b.length && !(b[i] == 0xFF && b[i + 1] != 0x00 && !isRst(b[i + 1]))) {
        i++;
      }
    }
  }
  return true;
}

/// The decoder for [bytes] if they are JPEG, PNG, GIF, WebP, BMP or TIFF.
/// Other formats the image package knows are refused: some (TGA) have no
/// signature, so any file could pass for one and decode as noise.
img.Decoder? findImageDecoder(Uint8List bytes) {
  final decoder = img.findDecoderForData(bytes);
  return switch (decoder) {
    img.JpegDecoder() || img.PngDecoder() || img.GifDecoder() => decoder,
    img.WebPDecoder() || img.BmpDecoder() || img.TiffDecoder() => decoder,
    _ => null,
  };
}

String osMessage(FileSystemException e) => (e.osError?.message ?? e.message).trim();

img.Image _read(String path) {
  final image = img.decodeImage(File(path).readAsBytesSync());
  if (image == null) throw ImageDecodeException(path);
  return image;
}

ImageDims _dims(img.Image i) => (width: i.width, height: i.height, hasAlpha: i.hasAlpha);

/// Decodes the first frame of the original image at [path]. JPEGs much larger
/// than 4K are decoded at 1/2, 1/4 or 1/8 scale, which saves most of the
/// memory and time and loses nothing, as the result is 4K anyway.
({img.Image image, String? note, int scale, int width, int height, bool bmp}) _readSource(String path) {
  final Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException catch (e) {
    throw ImageDecodeException(path, "Can't open the file: ${osMessage(e)}", e.toString());
  }
  final decoder = findImageDecoder(bytes);
  if (decoder == null) throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length));
  try {
    final info = decoder.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) {
      throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length));
    }
    if (info.width * info.height > maxImagePixels) {
      throw ImageDecodeException(path, tooLargeMessage(info.width, info.height));
    }
    if (decoder is img.JpegDecoder && jpegIsTruncated(bytes)) {
      throw ImageDecodeException(path, 'The image file is incomplete (cut off, e.g. by an interrupted copy)');
    }
    final frames = decoder.numFrames();
    img.Image? image;
    var scale = 1;
    if (decoder is img.JpegDecoder) {
      final long = info.width > info.height ? info.width : info.height;
      while (scale < 8 && long / (scale * 2) >= target4K) {
        scale *= 2;
      }
      image = img.JpegDecoder(scale: scale).decode(bytes);
    } else {
      image = decoder.decode(bytes, frame: 0); // first frame only, never the whole animation
    }
    if (image == null) throw ImageDecodeException(path, damagedMessage);
    String? note;
    if (frames > 1) {
      note = decoder is img.TiffDecoder
          ? 'first page only ($frames pages)'
          : 'first frame only (animated image, $frames frames)';
    }
    return (
      image: image,
      note: note,
      scale: scale,
      width: info.width,
      height: info.height,
      bmp: decoder is img.BmpDecoder,
    );
  } on img.ImageException catch (e) {
    // Also files that only look like an image to a lenient decoder (TGA has
    // no signature, so random data can pass as one).
    throw ImageDecodeException(path, diagnoseUnreadable(bytes, bytes.length, error: e.message), e.message);
  }
}

/// Converts [image] to 8 bits per channel without a palette, with 3 channels
/// (or 4 with [alpha]). The engine, the face helper and the encoders then all
/// see the same simple layout, whatever the original was: 16-bit, greyscale,
/// palette, 1-bit or float.
img.Image _plain8Bit(img.Image image, {required bool alpha}) {
  final channels = alpha ? 4 : 3;
  if (image.format == img.Format.uint8 && image.numChannels == channels && !image.hasPalette) return image;
  return image.convert(format: img.Format.uint8, numChannels: channels, noAnimation: true);
}

/// True when every pixel of the 8-bit RGBA [rgba] has alpha [value].
bool _alphaAll(img.Image rgba, int value) {
  final b = rgba.toUint8List();
  for (var i = 3; i < b.length; i += 4) {
    if (b[i] != value) return false;
  }
  return true;
}

/// Decodes [src], applies the camera's EXIF rotation, and writes an upright PNG
/// to [dstPng] (the engine reads only jpg/png/webp, and ignores EXIF rotation).
///
/// [dstPng] is always plain 8-bit RGB. Animated images and multi-page TIFFs
/// use their first frame (the returned note says so). Images larger than 4K
/// are scaled down to their final 4K size here, so the rest of the pipeline
/// never holds a huge image. The returned size is the original's.
///
/// Transparency never goes to the engine: its own alpha handling corrupts the
/// output of some models (realesr-general-x4v3). For images with alpha,
/// [dstPng] gets the colours only and [alphaPng] the alpha channel as a
/// greyscale PNG, which [saveFinal4K] scales and puts back.
SourceInfo decodeUpright(String src, String dstPng, {String? alphaPng}) {
  final source = _readSource(src);
  var upright = img.bakeOrientation(source.image);
  // Report the original's full size, also when a JPEG was decoded at reduced
  // scale (rotated by 90 degrees if the orientation swapped the sides; the
  // JPEG decoder applies the orientation itself).
  final swapped = (upright.width >= upright.height) != (source.width >= source.height);
  final full = source.scale == 1
      ? (width: upright.width, height: upright.height)
      : swapped
      ? (width: source.height, height: source.width)
      : (width: source.width, height: source.height);
  var hasAlpha = upright.hasAlpha;
  upright = _plain8Bit(upright, alpha: hasAlpha);
  // Many 32-bit BMPs store 0 in the unused fourth byte; taken as alpha, the
  // image would vanish.
  // Fully opaque images (WebP and some PNGs always carry alpha) are treated
  // as having none, so photos stay JPEG.
  if (hasAlpha && (_alphaAll(upright, 255) || (source.bmp && _alphaAll(upright, 0)))) {
    hasAlpha = false;
    upright = upright.convert(numChannels: 3);
  }
  if (full.width > target4K || full.height > target4K) {
    final size = outputSize(full.width, full.height);
    upright = _resize(upright, size.width, size.height);
  }

  final w = upright.width, h = upright.height;
  if (hasAlpha && alphaPng != null) {
    final rgba = upright.toUint8List();
    final n = w * h;
    final rgb = Uint8List(n * 3), alpha = Uint8List(n);
    for (var i = 0; i < n; i++) {
      rgb[i * 3] = rgba[i * 4];
      rgb[i * 3 + 1] = rgba[i * 4 + 1];
      rgb[i * 3 + 2] = rgba[i * 4 + 2];
      alpha[i] = rgba[i * 4 + 3];
    }
    File(dstPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: rgb.buffer, numChannels: 3), level: 1),
    );
    File(alphaPng).writeAsBytesSync(
      img.encodePng(img.Image.fromBytes(width: w, height: h, bytes: alpha.buffer, numChannels: 1), level: 1),
    );
  } else {
    if (upright.numChannels != 3) upright = upright.convert(numChannels: 3);
    File(dstPng).writeAsBytesSync(img.encodePng(upright, level: 1));
  }
  return (width: full.width, height: full.height, hasAlpha: hasAlpha, note: source.note);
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

/// Scales the PNG [src] to [width] x [height] and writes a PNG. Enlarging
/// uses nearest neighbour, which keeps the exact colours of tiny images.
ImageDims resizeTo(String src, String dstPng, int width, int height) {
  final image = _read(src);
  final out = width >= image.width && height >= image.height
      ? img.copyResize(image, width: width, height: height, interpolation: img.Interpolation.nearest)
      : _resize(image, width, height);
  File(dstPng).writeAsBytesSync(img.encodePng(out, level: 1));
  return _dims(out);
}

/// Resizes [src] to 4K (longest side exactly 3840) and saves it to [dst] as
/// JPEG (at [jpegQuality], 1-100) or PNG, sharpened with [applyDetailBoost]
/// when [detailBoost] is on. Writes to a temporary `.part` file first so a
/// failure never leaves a half-written result. Throws [SaveException] when
/// the file can't be written; [inOutputFolder] says whether [dst] is in the
/// output folder chosen in settings (for the reason shown to the user).
ImageDims saveFinal4K(
  String src,
  String dst, {
  required bool jpeg,
  int jpegQuality = defaultJpegQuality,
  bool detailBoost = false,
  String? alphaPng,
  bool inOutputFolder = false,
}) {
  final image = _read(src);
  final size = outputSize(image.width, image.height);
  var out = _resize(image, size.width, size.height);
  if (detailBoost) out = applyDetailBoost(out);
  if (alphaPng != null) out = _withAlpha(out, alphaPng);
  final bytes = jpeg ? img.encodeJpg(out, quality: jpegQuality.clamp(1, 100)) : img.encodePng(out, level: 6);
  final part = File('$dst.part');
  try {
    part.writeAsBytesSync(bytes, flush: true);
    part.renameSync(dst);
  } on FileSystemException catch (e) {
    try {
      if (part.existsSync()) part.deleteSync();
    } on FileSystemException {
      // Nothing more to do.
    }
    throw SaveException(dst, describeSaveError(e, inOutputFolder: inOutputFolder), e.toString());
  }
  return _dims(out);
}

/// Upright RGBA pixels of an image, for showing it on screen.
typedef UprightPixels = ({int width, int height, int sourceWidth, int sourceHeight, Uint8List rgba});

/// Decodes [src], applies its EXIF rotation and, when it is larger than
/// [maxWidth] × [maxHeight], shrinks it to fit. Returns RGBA8 pixels with
/// premultiplied alpha, as Flutter's raw images expect.
/// Used by the compare view for photos Flutter's own decoder might not turn
/// upright. Decodes like [decodeUpright]: JPEGs much larger than 4K at reduced
/// scale (the compare view never shows them above 4K), so a huge photo doesn't
/// need gigabytes; the source size reported is still the full one.
UprightPixels decodeUprightRgba(String src, {int? maxWidth, int? maxHeight}) {
  final source = _readSource(src);
  var image = img.bakeOrientation(source.image);
  // As in decodeUpright: the full size, turned like the decoded image.
  final swapped = (image.width >= image.height) != (source.width >= source.height);
  final (sourceWidth, sourceHeight) = source.scale == 1
      ? (image.width, image.height)
      : swapped
      ? (source.height, source.width)
      : (source.width, source.height);
  // As in decodeUpright: a 32-bit BMP whose fourth byte is always 0 is opaque.
  if (source.bmp && image.hasAlpha) {
    final rgba = _plain8Bit(image, alpha: true);
    image = _alphaAll(rgba, 0) ? rgba.convert(numChannels: 3) : rgba;
  }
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
  final rgba = image.toUint8List();
  for (var i = 0; i < rgba.length; i += 4) {
    final a = rgba[i + 3];
    if (a == 255) continue;
    rgba[i] = (rgba[i] * a + 127) ~/ 255;
    rgba[i + 1] = (rgba[i + 1] * a + 127) ~/ 255;
    rgba[i + 2] = (rgba[i + 2] * a + 127) ~/ 255;
  }
  return (width: image.width, height: image.height, sourceWidth: sourceWidth, sourceHeight: sourceHeight, rgba: rgba);
}

/// Picks the 4K result's name in [folder] (next to [inputPath] when null) and
/// reserves it with an empty file, so a file another app creates there while
/// the image is being encoded is never replaced: [saveFinal4K]'s final rename then only replaces
/// this placeholder (on Windows a rename overwrites). [reserved] is false when
/// the folder can't be written; saving then fails with the reason.
({String path, bool reserved}) reserveOutputPath(String inputPath, {required bool jpeg, String? folder}) {
  // Anything at the name (also a folder) counts as taken.
  bool taken(String f) => FileSystemEntity.typeSync(f, followLinks: false) != FileSystemEntityType.notFound;
  while (true) {
    final dest = uniqueOutputPath(inputPath, jpeg: jpeg, folder: folder, exists: taken);
    try {
      File(dest).createSync(exclusive: true);
      return (path: dest, reserved: true);
    } on FileSystemException {
      if (!taken(dest)) return (path: dest, reserved: false);
      // Someone else took the name just now: try the next one.
    }
  }
}

/// Short reason the 4K image couldn't be written, from the Windows error.
String describeSaveError(FileSystemException e, {bool inOutputFolder = false}) {
  final prefix = "Can't save the 4K image ${inOutputFolder ? 'in the output folder' : 'next to the original'}";
  return switch (e.osError?.errorCode) {
    5 => '$prefix: the folder is read-only or protected (access denied)',
    2 || 3 => '$prefix: the folder no longer exists',
    19 => '$prefix: the disk is write-protected',
    32 || 33 => '$prefix: the file is in use by another app',
    39 || 112 => '$prefix: the disk is full',
    _ => '$prefix: ${osMessage(e)}',
  };
}
