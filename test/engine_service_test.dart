import 'package:flutter_test/flutter_test.dart';
import 'package:make4k/engine/engine_service.dart';

// Captured from realesrgan-ncnn-vulkan on a laptop with an iGPU and an RTX 4070.
const _probeOutput = '''
[0 AMD Radeon(TM) 890M Graphics]  queueC=1[1]  queueG=0[1]  queueT=2[1]
[0 AMD Radeon(TM) 890M Graphics]  bugsbn1=0  bugbilz=0  bugcopc=0  bugihfa=0
[0 AMD Radeon(TM) 890M Graphics]  fp16-p/s/a=1/1/1  int8-p/s/a=1/1/1
[1 NVIDIA GeForce RTX 4070 Laptop GPU]  queueC=2[8]  queueG=0[16]  queueT=1[2]
[1 NVIDIA GeForce RTX 4070 Laptop GPU]  bugsbn1=0  bugbilz=0  bugcopc=0  bugihfa=0
invalid gpu device
''';

void main() {
  group('parseDevices', () {
    test('reads each device once', () {
      final d = parseDevices(_probeOutput);
      expect(d.map((e) => e.id), [0, 1]);
      expect(d[0].name, 'AMD Radeon(TM) 890M Graphics');
      expect(d[1].name, 'NVIDIA GeForce RTX 4070 Laptop GPU');
    });

    test('returns nothing when there is no GPU', () {
      expect(parseDevices('vkCreateInstance failed -9\ninvalid gpu device'), isEmpty);
    });
  });

  group('GpuDevice.kind', () {
    final cases = {
      'NVIDIA GeForce RTX 4070 Laptop GPU': GpuKind.dedicated,
      'AMD Radeon RX 7900 XTX': GpuKind.dedicated,
      'Intel(R) Arc(TM) A770 Graphics': GpuKind.dedicated,
      'AMD Radeon(TM) 890M Graphics': GpuKind.integrated,
      'AMD Radeon(TM) Graphics': GpuKind.integrated,
      'Intel(R) UHD Graphics 620': GpuKind.integrated,
      'Intel(R) Iris(R) Xe Graphics': GpuKind.integrated,
      'Intel(R) Arc(TM) Graphics': GpuKind.integrated,
      'llvmpipe (LLVM 15.0.7, 256 bits)': GpuKind.software,
      'Microsoft Basic Render Driver': GpuKind.software,
    };
    cases.forEach((name, kind) {
      test(name, () => expect(GpuDevice(0, name).kind, kind));
    });
  });

  group('pickBestGpu', () {
    test('prefers the dedicated GPU even when it is not device 0', () {
      expect(pickBestGpu(parseDevices(_probeOutput))!.id, 1);
    });

    test('falls back to integrated graphics', () {
      final best = pickBestGpu(const [
        GpuDevice(0, 'Microsoft Basic Render Driver'),
        GpuDevice(1, 'Intel(R) UHD Graphics 620'),
      ]);
      expect(best!.id, 1);
    });

    test('returns null without devices', () => expect(pickBestGpu(const []), isNull));
  });

  group('parseProgress', () {
    test('parses percentages', () {
      expect(parseProgress('25.00%'), 0.25);
      expect(parseProgress('  100.00% '), 1.0);
      expect(parseProgress('0%'), 0.0);
    });

    test('ignores other lines', () {
      expect(parseProgress('[0 AMD Radeon(TM) 890M Graphics]  queueC=1[1]'), isNull);
      expect(parseProgress('invalid gpu device'), isNull);
    });
  });

  group('EngineStatus', () {
    test('ready and fast with a dedicated GPU', () {
      final s = EngineStatus.fromDevices(parseDevices(_probeOutput));
      expect(s.ready, isTrue);
      expect(s.slow, isFalse);
    });

    test('slow with only integrated graphics', () {
      final s = EngineStatus.fromDevices(const [GpuDevice(0, 'AMD Radeon(TM) Graphics')]);
      expect(s.ready, isTrue);
      expect(s.slow, isTrue);
    });

    test('not ready without a GPU', () {
      expect(EngineStatus.fromDevices(const []).ready, isFalse);
      expect(EngineStatus.missing().ready, isFalse);
    });
  });

  test('describeExitCode shows Windows crash codes in hex', () {
    expect(describeExitCode(1), '1');
    expect(describeExitCode(-1), '-1');
    expect(describeExitCode(-1073741819), '0xC0000005');
    expect(describeExitCode(-1073741571), '0xC00000FD');
  });
}
