import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../tools/make_icon.dart' as icon;

/// The sizes in each icon directory entry of an .ico file (0 means 256).
List<int> icoSizes(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  expect(data.getUint16(0, Endian.little), 0);
  expect(data.getUint16(2, Endian.little), 1, reason: 'type 1 = icon');
  final count = data.getUint16(4, Endian.little);
  return [
    for (var i = 0; i < count; i++)
      () {
        final w = data.getUint8(6 + 16 * i);
        return w == 0 ? 256 : w;
      }(),
  ];
}

void main() {
  final ico = File(icon.icoPath).readAsBytesSync();

  test('the app icon has every size Windows needs', () {
    expect(icoSizes(ico), unorderedEquals([16, 20, 24, 32, 40, 48, 64, 256]));
  });

  test('every icon image is a 32-bit image of its size', () {
    final data = ByteData.sublistView(ico);
    final sizes = icoSizes(ico);
    for (var i = 0; i < sizes.length; i++) {
      final e = 6 + 16 * i;
      expect(data.getUint16(e + 6, Endian.little), 32);
      final length = data.getUint32(e + 8, Endian.little);
      final offset = data.getUint32(e + 12, Endian.little);
      final image = Uint8List.sublistView(ico, offset, offset + length);
      if (sizes[i] == 256) {
        final png = img.decodePng(image)!;
        expect([png.width, png.height], [256, 256]);
      } else {
        final dib = ByteData.sublistView(image);
        expect(dib.getUint32(0, Endian.little), 40, reason: 'BITMAPINFOHEADER');
        expect(dib.getInt32(4, Endian.little), sizes[i]);
        expect(dib.getInt32(8, Endian.little), sizes[i] * 2);
      }
    }
  });

  test('the committed icon files match tools/make_icon.dart', () {
    expect(ico, icon.buildIco(), reason: 'run: dart run tools/make_icon.dart');
    final png = img.decodePng(File(icon.pngPath).readAsBytesSync())!;
    expect([png.width, png.height], [256, 256]);
  });

  test('the 16 px icon has white letters on the coloured square', () {
    final small = icon.drawIcon(16);
    var white = 0, coloured = 0;
    for (final p in small) {
      if (p.a < 255) continue;
      if (p.r > 230 && p.g > 230 && p.b > 230) {
        white++;
      } else if (p.b > p.r && p.b > p.g) {
        coloured++;
      }
    }
    // Enough of both that "4K" stands out at the smallest size.
    expect(white, greaterThan(30));
    expect(coloured, greaterThan(100));
  });
}
