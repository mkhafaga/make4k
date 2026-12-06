import 'package:flutter_test/flutter_test.dart';

import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/main.dart';

class _FakeEngine extends EngineService {
  _FakeEngine(this.status) : super(engineDir: 'unused');

  final EngineStatus status;

  @override
  Future<EngineStatus> probe() async => status;
}

void main() {
  Future<void> pump(WidgetTester tester, EngineStatus status) async {
    await tester.pumpWidget(Make4KApp(engine: _FakeEngine(status)));
    await tester.pump();
  }

  testWidgets('Home screen shows app name and drop hint', (tester) async {
    await pump(tester, EngineStatus.missing());
    expect(find.text('Make4K'), findsOneWidget);
    expect(find.text('Drop images here to upscale them to 4K'), findsOneWidget);
  });

  testWidgets('shows the dedicated GPU in use', (tester) async {
    await pump(tester, EngineStatus.fromDevices(const [
      GpuDevice(0, 'AMD Radeon(TM) 890M Graphics'),
      GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU'),
    ]));
    expect(find.text('AI runs on NVIDIA GeForce RTX 4070 Laptop GPU'), findsOneWidget);
  });

  testWidgets('warns when only integrated graphics are available', (tester) async {
    await pump(tester, EngineStatus.fromDevices(const [GpuDevice(0, 'Intel(R) UHD Graphics 620')]));
    expect(find.textContaining('will be slower'), findsOneWidget);
  });

  testWidgets('explains when no GPU is found', (tester) async {
    await pump(tester, EngineStatus.fromDevices(const []));
    expect(find.textContaining('No compatible graphics card'), findsOneWidget);
  });

  testWidgets('explains when the engine is missing', (tester) async {
    await pump(tester, EngineStatus.missing());
    expect(find.textContaining('AI engine is missing'), findsOneWidget);
  });
}
