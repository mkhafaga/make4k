import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../pipeline/image_ops.dart' show ImageDecodeException;

/// File types the queue accepts.
const supportedImageExtensions = {'.jpg', '.jpeg', '.jfif', '.png', '.webp', '.bmp', '.gif', '.tif', '.tiff'};

bool isSupportedImage(String path) => supportedImageExtensions.contains(p.extension(path).toLowerCase());

// Enough for the header of almost any file; JPEG camera data can carry a
// 64 KB thumbnail before the size marker.
const _headBytes = 512 * 1024;

/// Reads an image's upright size from its header, without decoding pixels.
/// Phone photos tagged as rotated report their rotated (as-seen) size.
({int width, int height}) readImageSize(String path) {
  final file = File(path).openSync();
  try {
    final length = file.lengthSync();
    final head = file.readSync(math.min(length, _headBytes));
    var size = _sizeFromBytes(head);
    if (size == null && head.length < length) {
      size = _sizeFromBytes(File(path).readAsBytesSync());
    }
    if (size == null) throw ImageDecodeException(path);
    return size;
  } finally {
    file.closeSync();
  }
}

({int width, int height})? _sizeFromBytes(Uint8List bytes) {
  try {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) return null;
    var (w, h) = (info.width, info.height);
    if (decoder is img.JpegDecoder) {
      final orientation = img.decodeJpgExif(bytes)?.imageIfd.orientation ?? 1;
      if (orientation >= 5 && orientation <= 8) (w, h) = (h, w);
    }
    return (width: w, height: h);
  } on Object {
    return null; // truncated or damaged: caller retries with the whole file
  }
}

/// The EXIF orientation tag of a JPEG (1 = upright, 2-8 = flipped or rotated),
/// read from the file's header. Other formats, and JPEGs without the tag, give 1.
int readExifOrientation(String path) {
  final file = File(path).openSync();
  try {
    final head = file.readSync(math.min(file.lengthSync(), _headBytes));
    if (img.findDecoderForData(head) is! img.JpegDecoder) return 1;
    return img.decodeJpgExif(head)?.imageIfd.orientation ?? 1;
  } on Object {
    return 1; // damaged header: show it as stored
  } finally {
    file.closeSync();
  }
}
