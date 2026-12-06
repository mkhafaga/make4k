import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/pipeline/image_ops.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('make4k_ops_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String path(String name) => p.join(tmp.path, name);

  test('decodeUpright applies EXIF rotation', () {
    // A 40x20 camera image tagged "rotate 90° clockwise" is upright 20x40.
    final photo = img.Image(width: 40, height: 20)..exif.imageIfd.orientation = 6;
    File(path('rotated.jpg')).writeAsBytesSync(img.encodeJpg(photo));

    final dims = decodeUpright(path('rotated.jpg'), path('upright.png'));

    expect((dims.width, dims.height), (20, 40));
    final written = img.decodePng(File(path('upright.png')).readAsBytesSync())!;
    expect((written.width, written.height), (20, 40));
  });

  test('decodeUpright rejects files that are not images', () {
    File(path('fake.jpg')).writeAsStringSync('not an image');
    expect(() => decodeUpright(path('fake.jpg'), path('x.png')), throwsA(isA<ImageDecodeException>()));
  });

  test('decodeUpright reports transparency', () {
    final png = img.Image(width: 8, height: 8, numChannels: 4);
    File(path('alpha.png')).writeAsBytesSync(img.encodePng(png));
    expect(decodeUpright(path('alpha.png'), path('out.png')).hasAlpha, isTrue);
  });

  test('resizeLongSide scales the longest side', () {
    File(path('big.png')).writeAsBytesSync(img.encodePng(img.Image(width: 3000, height: 1500)));
    final dims = resizeLongSide(path('big.png'), path('small.png'), 1920);
    expect((dims.width, dims.height), (1920, 960));
  });

  test('saveFinal4K writes a 3840 px JPEG and leaves no .part file', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 400, height: 300)));
    final dims = saveFinal4K(path('in.png'), path('out_4K.jpg'), jpeg: true);

    expect((dims.width, dims.height), (3840, 2880));
    final bytes = File(path('out_4K.jpg')).readAsBytesSync();
    expect(bytes.sublist(0, 2), [0xFF, 0xD8]); // JPEG signature
    expect(File(path('out_4K.jpg.part')).existsSync(), isFalse);
  });

  test('saveFinal4K writes PNG for portrait images', () {
    File(path('in.png')).writeAsBytesSync(img.encodePng(img.Image(width: 300, height: 600)));
    final dims = saveFinal4K(path('in.png'), path('out_4K.png'), jpeg: false);
    expect((dims.width, dims.height), (1920, 3840));
    expect(img.decodePng(File(path('out_4K.png')).readAsBytesSync())!.height, 3840);
  });
}
