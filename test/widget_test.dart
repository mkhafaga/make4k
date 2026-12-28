import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:make4k/compare/compare_view.dart';
import 'package:make4k/engine/engine_service.dart';
import 'package:make4k/main.dart';
import 'package:make4k/pipeline/upscale_pipeline.dart';
import 'package:make4k/pipeline/upscale_plan.dart';
import 'package:make4k/platform/native_bridge.dart';
import 'package:make4k/queue/failure_log.dart';
import 'package:make4k/queue/queue_controller.dart';
import 'package:make4k/settings/app_settings.dart';
import 'package:path/path.dart' as p;

class _FakeEngine extends EngineService {
  _FakeEngine(this.status, {this.faces = true}) : super(engineDir: 'unused');

  final EngineStatus status;
  final bool faces;

  @override
  bool get facesInstalled => faces;

  @override
  Future<EngineStatus> probe() async => status;
}

class _FakeHost implements NativeHost {
  List<String> nextPick = const [];
  final drops = StreamController<List<String>>.broadcast();

  @override
  Future<List<String>> pickImages() async => nextPick;

  @override
  Future<List<String>> pickFolders() async => nextPick;

  String? nextFolder;

  @override
  Future<String?> pickOutputFolder() async => nextFolder;

  @override
  Stream<List<String>> get droppedFiles => drops.stream;

  final shown = <String>[];
  final opened = <String>[];

  @override
  Future<void> showInFolder(String path) async => shown.add(path);

  @override
  Future<void> openFile(String path) async => opened.add(path);

  String version = '1.4.2+7';

  /// Every title bar change asked of the runner (true = dark).
  final titleBars = <bool>[];

  @override
  Future<void> setDarkTitleBar(bool dark) async => titleBars.add(dark);

  @override
  Future<String> appVersion() async => version;
}

/// Finishes every image at once.
class _InstantUpscaler implements Upscaler {
  final boosts = <bool>[];
  final models = <UpscaleModel>[];
  final faces = <bool>[];
  final outputs = <OutputOptions>[];

  /// When set, each run waits for it (to test the app mid-run).
  Completer<void>? gate;

  /// Errors to throw, by file name.
  final failures = <String, Object>{};

  /// Note to return, by file name.
  final notes = <String, String>{};

  @override
  Future<UpscaleResult> run(
    String inputPath, {
    required UpscaleModel model,
    required int gpuId,
    UpscaleProgress? onProgress,
    CancelToken? cancel,
    bool detailBoost = true,
    bool restoreFaces = false,
    OutputOptions output = const OutputOptions(),
  }) async {
    boosts.add(detailBoost);
    models.add(model);
    faces.add(restoreFaces);
    outputs.add(output);
    await gate?.future;
    onProgress?.call(UpscaleStage.upscaling, 0.5);
    final failure = failures[p.basename(inputPath)];
    if (failure != null) throw failure;
    return UpscaleResult(
      outputPath: p.join(p.dirname(inputPath), '${p.basenameWithoutExtension(inputPath)}_4K.png'),
      sourceWidth: 64,
      sourceHeight: 48,
      width: 3840,
      height: 2880,
      aiPasses: 2,
      facesRestored: restoreFaces ? 2 : null,
      note: notes[p.basename(inputPath)],
    );
  }
}

void main() {
  late Directory tmp;
  late _FakeHost host;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('make4k_ui_');
    host = _FakeHost();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String makePng(String name, int w, int h) {
    final file = p.join(tmp.path, name);
    File(file).writeAsBytesSync(img.encodePng(img.Image(width: w, height: h)));
    return file;
  }

  late _InstantUpscaler upscaler;

  Future<void> pumpApp(
    WidgetTester tester, {
    EngineStatus? status,
    bool faces = true,
    SettingsStore? settings,
    Size size = const Size(1100, 800),
    FailureLog? log,
    NativeHost? nativeHost,
  }) async {
    upscaler = _InstantUpscaler();
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Make4KApp(
        engine: _FakeEngine(status ?? EngineStatus.missing(), faces: faces),
        upscaler: upscaler,
        host: nativeHost ?? host,
        // Run file work inline: isolates don't advance under the test clock.
        queue: QueueController(background: <R>(work) async => work(), log: log),
        settings: settings,
      ),
    );
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  testWidgets('empty queue shows the drop zone', (tester) async {
    await pumpApp(tester);
    expect(find.text('Drop images or folders here'), findsOneWidget);
    expect(find.text('Add images'), findsOneWidget);
    expect(find.text('Add folder'), findsOneWidget);
  });

  testWidgets('picked images appear with their size and planned work', (tester) async {
    host.nextPick = [makePng('tiny.png', 64, 48), makePng('hd.png', 1280, 720)];
    await pumpApp(tester);

    await tester.tap(find.text('Add images'));
    await settle(tester);

    expect(find.text('tiny.png'), findsOneWidget);
    expect(find.text('64 × 48 → 3840 × 2880 · 2 × 4× AI'), findsOneWidget);
    expect(find.text('hd.png'), findsOneWidget);
    expect(find.text('1280 × 720 → 3840 × 2160 · 4× AI'), findsOneWidget);
    expect(find.text('2 images'), findsOneWidget);
    expect(find.text('Drop images or folders here'), findsNothing);
  });

  testWidgets('files from Explorer (one process each) are added together, not started', (tester) async {
    // The real bridge, with the runner side played by the test (S4.3).
    const channel = MethodChannel('make4k/native');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    void fromRunner(List<String> paths) => messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('filesOpened', paths)),
      (_) {},
    );

    final a = makePng('a.png', 640, 480), b = makePng('b.png', 640, 480);
    final notes = p.join(tmp.path, 'notes.txt');
    File(notes).writeAsStringSync('hi');
    final bridge = NativeBridge(initialPaths: [a]);
    await pumpApp(
      tester,
      status: EngineStatus.fromDevices(const [GpuDevice(0, 'NVIDIA GeForce RTX 4070')]),
      nativeHost: bridge,
    );

    fromRunner([b]);
    await tester.pump(const Duration(milliseconds: 100));
    fromRunner([a]);
    fromRunner([notes]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('a.png'), findsNothing, reason: 'still gathering the burst');

    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('a.png'), findsOneWidget);
    expect(find.text('b.png'), findsOneWidget);
    expect(find.text('2 images'), findsOneWidget);
    // One note for the whole burst.
    expect(find.text('1 file skipped (not an image) · 1 already in the list'), findsOneWidget);
    // Added to the list only: the user presses Make 4K.
    expect(upscaler.models, isEmpty);
    final makeButton = find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>());
    expect(tester.widget<ButtonStyleButton>(makeButton).onPressed, isNotNull);
  });
  testWidgets('dropped files are added; other files are skipped with a note', (tester) async {
    await pumpApp(tester);
    final notes = p.join(tmp.path, 'notes.txt');
    File(notes).writeAsStringSync('hi');

    host.drops.add([makePng('drop.png', 4000, 3000), notes]);
    await settle(tester);

    expect(find.text('drop.png'), findsOneWidget);
    expect(find.text('4000 × 3000 → 3840 × 2880 · resize only'), findsOneWidget);
    expect(find.text('1 file skipped (not an image)'), findsOneWidget);
  });

  testWidgets('remove and clear', (tester) async {
    host.nextPick = [makePng('a.png', 100, 100), makePng('b.png', 100, 100)];
    await pumpApp(tester);
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.byTooltip('Remove').first);
    await tester.pump();
    expect(find.text('a.png'), findsNothing);
    expect(find.text('b.png'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear list'));
    await tester.pump();
    expect(find.text('Drop images or folders here'), findsOneWidget);
  });

  const gpu = [GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU')];

  testWidgets('Make 4K is disabled without a GPU', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(const []));
    await tester.tap(find.text('Add images'));
    await settle(tester);
    final button = tester.widget<ButtonStyleButton>(
      find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>()),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('Make 4K processes the list and offers the results', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48), makePng('b.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(find.text('Saved as a_4K.png · 3840 × 2880'), findsOneWidget);
    expect(find.text('Saved as b_4K.png · 3840 × 2880'), findsOneWidget);
    expect(find.text('2 images saved as 4K'), findsOneWidget);

    await tester.tap(find.byTooltip('Show in folder').first);
    await tester.tap(find.byTooltip('Open').last);
    expect(host.shown.single, endsWith('a_4K.png'));
    expect(host.opened.single, endsWith('b_4K.png'));

    // Nothing left to do: the button is disabled until new images are added.
    final button = tester.widget<ButtonStyleButton>(
      find.ancestor(of: find.text('Make 4K'), matching: find.bySubtype<ButtonStyleButton>()),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('finished images offer Compare (button and thumbnail)', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);
    expect(find.byTooltip('Compare'), findsNothing); // not before it's done

    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    await tester.tap(find.byTooltip('Compare'));
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsOneWidget);
    expect(find.text('Compare · a.png'), findsOneWidget);
    // The fake upscaler wrote no file: the view says so instead of crashing.
    expect(find.textContaining('may have been moved or deleted'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsNothing);

    await tester.tap(find.byKey(const ValueKey('compare-thumbnail')));
    await tester.pumpAndSettle();
    expect(find.byType(CompareView), findsOneWidget);
    await tester.tap(find.byTooltip('Close (Esc)'));
    await tester.pumpAndSettle();
    expect(find.text('a.png'), findsOneWidget);
  });

  testWidgets('failed images show their reason and offer the log; the rest still run', (tester) async {
    final log = FailureLog(p.join(tmp.path, 'make4k.log'));
    host.nextPick = [makePng('a.png', 64, 48), makePng('b.gif', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu), log: log);
    upscaler.failures['a.png'] = EngineException('AI engine failed (exit code -1)', 'crash');
    upscaler.notes['b.gif'] = 'first frame only (animated image, 3 frames)';
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(find.text('AI engine failed (exit code -1)'), findsOneWidget);
    expect(find.text('Saved as b_4K.png · 3840 × 2880 · first frame only (animated image, 3 frames)'), findsOneWidget);
    expect(find.text('1 image saved as 4K · 1 failed'), findsOneWidget);
    expect(find.byTooltip('Show log'), findsOneWidget, reason: 'only on the failed image');
    await tester.tap(find.byTooltip('Show log'));
    expect(host.opened.single, log.path);
  });

  testWidgets('Detail boost is on by default and can be turned off', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    final chip = find.widgetWithText(FilterChip, 'Detail boost');
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.boosts, [true, false]);
  });

  testWidgets('the chosen model is used for the run', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    await tester.tap(find.text('Natural'));
    await tester.pump();
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    await tester.tap(find.text('Art'));
    await tester.pump();
    host.nextPick = [makePng('c.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.models, [UpscaleModel.photo, UpscaleModel.natural, UpscaleModel.art]);
  });

  testWidgets('Restore faces is off by default and can be turned on', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);

    final chip = find.widgetWithText(FilterChip, 'Restore faces');
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);
    expect(find.text('Saved as a_4K.png · 3840 × 2880'), findsOneWidget);

    await tester.tap(chip);
    await tester.pump();
    host.nextPick = [makePng('b.png', 64, 48)];
    await tester.tap(find.text('Add images'));
    await settle(tester);
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    expect(upscaler.faces, [false, true]);
    expect(find.text('Saved as b_4K.png · 3840 × 2880 · 2 faces restored'), findsOneWidget);
  });

  testWidgets('a finished image can be redone, e.g. with Restore faces', (tester) async {
    const redo = 'Redo with the settings chosen now';
    host.nextPick = [makePng('a.png', 64, 48), makePng('b.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu));
    await tester.tap(find.text('Add images'));
    await settle(tester);
    expect(find.byTooltip(redo), findsNothing); // not before it's done
    await tester.tap(find.text('Make 4K'));
    await settle(tester);

    await tester.tap(find.text('Restore faces'));
    await settle(tester);
    upscaler.gate = Completer<void>();
    await tester.tap(find.byTooltip(redo).first);
    await settle(tester);
    // During the run the other image can't be redone.
    expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.refresh)).onPressed, isNull);
    upscaler.gate!.complete();
    await settle(tester);

    expect(upscaler.faces, [false, false, true]);
    expect(find.text('Saved as a_4K.png · 3840 × 2880 · 2 faces restored'), findsOneWidget);
    expect(find.text('Saved as b_4K.png · 3840 × 2880'), findsOneWidget);
  });

  testWidgets('Restore faces is unavailable when its files are missing', (tester) async {
    host.nextPick = [makePng('a.png', 64, 48)];
    await pumpApp(tester, status: EngineStatus.fromDevices(gpu), faces: false);
    await tester.tap(find.text('Add images'));
    await settle(tester);
    final chip = tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Restore faces'));
    expect(chip.onSelected, isNull);
    expect(chip.selected, isFalse);
  });

  group('version', () {
    testWidgets('the About button shows the version from the runner', (tester) async {
      await pumpApp(tester);
      await tester.pump();
      expect(find.byTooltip('About Make4K 1.4.2'), findsOneWidget);
      expect(find.byTooltip('Make4K 1.4.2'), findsOneWidget);

      await tester.tap(find.byTooltip('About Make4K 1.4.2'));
      await tester.pumpAndSettle();
      expect(find.text('1.4.2 (build 7)'), findsOneWidget);
      expect(find.textContaining('NerdyApps'), findsOneWidget);
    });

    testWidgets('the About box shows the icon and opens the project page', (tester) async {
      await pumpApp(tester);
      await tester.pump();
      await tester.tap(find.byTooltip('About Make4K 1.4.2'));
      await tester.pumpAndSettle();
      expect(find.byType(AppIcon), findsWidgets);
      expect(find.text('Make4K'), findsWidgets);
      await tester.tap(find.text('Project page'));
      expect(host.opened, [projectUrl]);
    });

    testWidgets('an unknown version still gives a working About box', (tester) async {
      host.version = '';
      await pumpApp(tester);
      await tester.pump();
      await tester.tap(find.byTooltip('About Make4K'));
      await tester.pumpAndSettle();
      expect(find.text('unknown version'), findsOneWidget);
    });

    testWidgets('the About button is there with images in the list too', (tester) async {
      host.nextPick = [makePng('a.png', 64, 48)];
      await pumpApp(tester);
      await tester.tap(find.text('Add images'));
      await settle(tester);
      expect(find.byTooltip('About Make4K 1.4.2'), findsOneWidget);
    });
  });

  group('engine status', () {
    testWidgets('shows the dedicated GPU in use', (tester) async {
      await pumpApp(
        tester,
        status: EngineStatus.fromDevices(const [
          GpuDevice(0, 'AMD Radeon(TM) 890M Graphics'),
          GpuDevice(1, 'NVIDIA GeForce RTX 4070 Laptop GPU'),
        ]),
      );
      expect(find.text('AI runs on NVIDIA GeForce RTX 4070 Laptop GPU'), findsOneWidget);
    });

    testWidgets('warns when only integrated graphics are available', (tester) async {
      await pumpApp(tester, status: EngineStatus.fromDevices(const [GpuDevice(0, 'Intel(R) UHD Graphics 620')]));
      expect(find.textContaining('will be slower'), findsOneWidget);
    });

    testWidgets('explains when no GPU is found', (tester) async {
      await pumpApp(tester, status: EngineStatus.fromDevices(const []));
      expect(find.textContaining('No compatible graphics card'), findsOneWidget);
    });

    testWidgets('explains when the engine is missing', (tester) async {
      await pumpApp(tester);
      expect(find.textContaining('AI engine is missing'), findsOneWidget);
    });
  });

  group('settings', () {
    late String settingsPath;
    setUp(() => settingsPath = p.join(tmp.path, 'appdata', 'Make4K', 'settings.json'));

    /// Ends the app and starts it again with a fresh store on the same file.
    Future<void> restart(WidgetTester tester, {EngineStatus? status, Size size = const Size(1100, 800)}) async {
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, status: status, settings: SettingsStore(settingsPath), size: size);
    }

    UpscaleModel selectedModel(WidgetTester tester) =>
        tester.widget<SegmentedButton<UpscaleModel>>(find.byType(SegmentedButton<UpscaleModel>)).selected.single;
    bool chipOn(WidgetTester tester, String label) =>
        tester.widget<FilterChip>(find.widgetWithText(FilterChip, label)).selected;

    testWidgets('model, Detail boost and Restore faces are remembered across a restart', (tester) async {
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      expect(selectedModel(tester), UpscaleModel.photo);
      await tester.tap(find.text('Art'));
      await tester.tap(find.widgetWithText(FilterChip, 'Detail boost'));
      await tester.tap(find.widgetWithText(FilterChip, 'Restore faces'));
      await tester.pump();
      expect(File(settingsPath).existsSync(), isTrue);

      await restart(tester);
      expect(selectedModel(tester), UpscaleModel.art);
      expect(chipOn(tester, 'Detail boost'), isFalse);
      expect(chipOn(tester, 'Restore faces'), isTrue);
    });

    testWidgets('output settings are remembered and used for the run', (tester) async {
      final out = Directory(p.join(tmp.path, 'out'))..createSync();
      await pumpApp(tester, settings: SettingsStore(settingsPath));

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('Images with transparency are always saved as PNG to keep it.'), findsOneWidget);
      await tester.tap(find.text('JPEG'));
      await tester.pump();
      // Drag the quality slider to its lowest value.
      await tester.drag(find.byType(Slider), const Offset(-600, 0));
      await tester.pump();
      host.nextFolder = out.path;
      await tester.ensureVisible(find.text('Choose…')); // the dialog scrolls in short windows
      await tester.tap(find.text('Choose…'));
      await tester.pump();
      expect(find.text(out.path), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.textContaining('saved as 4K in ${out.path}'), findsOneWidget);

      await restart(tester, status: EngineStatus.fromDevices(gpu));
      expect(find.textContaining('saved as 4K in ${out.path}'), findsOneWidget);
      host.nextPick = [makePng('a.png', 64, 48)];
      await tester.tap(find.text('Add images'));
      await settle(tester);
      await tester.tap(find.text('Make 4K'));
      await settle(tester);
      expect(upscaler.outputs.single, OutputOptions(format: OutputFormat.jpeg, jpegQuality: 60, folder: out.path));

      // Back to the defaults; the slider is off for PNG.
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.text('60'), findsOneWidget);
      await tester.tap(find.text('PNG'));
      await tester.pump();
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
      await tester.ensureVisible(find.text('Next to the original')); // the dialog scrolls in short windows
      await tester.tap(find.text('Next to the original'));
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      await restart(tester);
      expect(SettingsStore(settingsPath).load().output, const OutputOptions(format: OutputFormat.png, jpegQuality: 60));
      expect(find.textContaining('saved as 4K next to the original'), findsOneWidget);
    });

    testWidgets('output shape: chosen in settings, shown in the list, used for the run, remembered', (tester) async {
      host.nextPick = [makePng('photo.png', 800, 600), makePng('tall.png', 600, 800)];
      await pumpApp(tester, status: EngineStatus.fromDevices(gpu), settings: SettingsStore(settingsPath));
      await tester.tap(find.text('Add images'));
      await settle(tester);
      expect(find.text('800 × 600 → 3840 × 2880 · 2 × 4× AI'), findsOneWidget);
      expect(find.text('600 × 800 → 2880 × 3840 · 2 × 4× AI'), findsOneWidget);

      CheckboxListTile swap() => tester.widget(find.byKey(const ValueKey('swap-portrait')));
      OutputShape shown() =>
          tester.widget<SegmentedButton<OutputShape>>(find.byType(SegmentedButton<OutputShape>)).selected.single;

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(shown(), OutputShape.longSide);
      expect(swap().onChanged, isNull, reason: 'only for Fit and Fill');
      await tester.tap(find.text('Fit 16:9'));
      await tester.pump();
      expect(find.textContaining('blurred copy of the image'), findsOneWidget);
      expect(swap().onChanged, isNotNull);
      expect(swap().value, isTrue);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      // Fit shows a 4:3 image 2880 wide: one AI pass is enough.
      expect(find.text('800 × 600 → 3840 × 2160 (fit) · 4× AI'), findsOneWidget);
      expect(find.text('600 × 800 → 2160 × 3840 (fit) · 4× AI'), findsOneWidget);

      // Fill, keeping portrait images in a landscape frame.
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Fill 16:9'));
      await tester.pump();
      await tester.tap(find.text('Portrait images become 2160 × 3840'));
      await tester.pump();
      expect(swap().value, isFalse);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('800 × 600 → 3840 × 2160 (fill) · 2 × 4× AI'), findsOneWidget);
      expect(find.text('600 × 800 → 3840 × 2160 (fill) · 2 × 4× AI'), findsOneWidget);

      await tester.tap(find.text('Make 4K'));
      await settle(tester);
      expect(upscaler.outputs, [
        for (var i = 0; i < 2; i++) const OutputOptions(shape: OutputShape.fill, swapPortrait: false),
      ]);

      await restart(tester);
      expect(
        SettingsStore(settingsPath).load().output,
        const OutputOptions(shape: OutputShape.fill, swapPortrait: false),
      );
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(shown(), OutputShape.fill);
      expect(swap().value, isFalse);
    });

    testWidgets('cancelling the folder picker keeps saving next to the original', (tester) async {
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      host.nextFolder = null;
      await tester.ensureVisible(find.text('In this folder')); // the dialog scrolls in short windows
      await tester.tap(find.text('In this folder'));
      await tester.pump();
      expect(SettingsStore(settingsPath).load().outputFolder, isNull);
    });

    testWidgets('a missing output folder is flagged in settings', (tester) async {
      SettingsStore(settingsPath).save(AppSettings(outputFolder: p.join(tmp.path, 'gone')));
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.textContaining('(folder not found)'), findsOneWidget);
    });

    testWidgets('a corrupt settings file starts with the defaults', (tester) async {
      File(settingsPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"model": "art", oops');
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      expect(selectedModel(tester), UpscaleModel.photo);
      expect(chipOn(tester, 'Detail boost'), isTrue);
    });

    testWidgets('settings are locked while a run is in progress', (tester) async {
      host.nextPick = [makePng('a.png', 64, 48)];
      await pumpApp(tester, status: EngineStatus.fromDevices(gpu), settings: SettingsStore(settingsPath));
      upscaler.gate = Completer<void>();
      await tester.tap(find.text('Add images'));
      await settle(tester);
      await tester.tap(find.text('Make 4K'));
      await settle(tester);

      final settingsButton = find.widgetWithIcon(IconButton, Icons.settings_outlined);
      expect(tester.widget<IconButton>(settingsButton).onPressed, isNull);
      expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Detail boost')).onSelected, isNull);
      expect(
        tester.widget<SegmentedButton<UpscaleModel>>(find.byType(SegmentedButton<UpscaleModel>)).onSelectionChanged,
        isNull,
      );

      upscaler.gate!.complete();
      await settle(tester);
      expect(tester.widget<IconButton>(settingsButton).onPressed, isNotNull);
    });

    Brightness appBrightness(WidgetTester tester) => Theme.of(tester.element(find.byType(HomeScreen))).brightness;
    ThemeMode appThemeMode(WidgetTester tester) => tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!;

    Future<void> chooseTheme(WidgetTester tester, String label) async {
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      final segment = find.descendant(of: find.byKey(const ValueKey('theme-mode')), matching: find.text(label));
      await tester.ensureVisible(segment);
      await tester.tap(segment);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
    }

    testWidgets('the theme follows Windows by default', (tester) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      expect(appThemeMode(tester), ThemeMode.system);
      expect(appBrightness(tester), Brightness.light);
      expect(host.titleBars, [false]);

      // Windows switches to dark while the app runs.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(appBrightness(tester), Brightness.dark);
      expect(host.titleBars, [false, true]);
    });

    testWidgets('choosing Dark in Settings applies at once and is remembered', (tester) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      await chooseTheme(tester, 'Dark');
      expect(appThemeMode(tester), ThemeMode.dark);
      expect(appBrightness(tester), Brightness.dark);
      expect(host.titleBars.last, isTrue);
      expect(SettingsStore(settingsPath).load().themeMode, ThemeMode.dark);

      host.titleBars.clear();
      await restart(tester);
      expect(appThemeMode(tester), ThemeMode.dark);
      expect(appBrightness(tester), Brightness.dark);
      expect(host.titleBars, [true]);

      // And back to following Windows.
      await chooseTheme(tester, 'Like Windows');
      expect(appBrightness(tester), Brightness.light);
      expect(SettingsStore(settingsPath).load().themeMode, ThemeMode.system);
    });

    testWidgets('Light wins over a dark Windows setting', (tester) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      SettingsStore(settingsPath).save(const AppSettings(themeMode: ThemeMode.light));
      await pumpApp(tester, settings: SettingsStore(settingsPath));
      expect(appBrightness(tester), Brightness.light);
      expect(host.titleBars, [false]);
    });

    testWidgets('every screen builds in dark mode', (tester) async {
      SettingsStore(settingsPath).save(const AppSettings(themeMode: ThemeMode.dark));
      host.nextPick = [makePng('a.png', 64, 48)];
      await pumpApp(tester, status: EngineStatus.fromDevices(gpu), settings: SettingsStore(settingsPath));
      expect(appBrightness(tester), Brightness.dark);
      await tester.tap(find.text('Add images'));
      await settle(tester);
      await tester.tap(find.text('Make 4K'));
      await settle(tester);
      expect(find.text('Show in folder'), findsOneWidget); // the snack bar
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('About Make4K 1.4.2'));
      await tester.pumpAndSettle();
      expect(find.text('Project page'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final size in const [Size(1100, 800), Size(800, 600)]) {
      testWidgets('no overflow at ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        final out = Directory(p.join(tmp.path, 'a folder with a rather long name', 'and another one inside it'))
          ..createSync(recursive: true);
        SettingsStore(settingsPath).save(AppSettings(outputFolder: out.path));
        host.nextPick = [makePng('a.png', 64, 48), makePng('b.png', 64, 48)];
        await pumpApp(tester, status: EngineStatus.fromDevices(gpu), settings: SettingsStore(settingsPath), size: size);
        await tester.tap(find.text('Add images'));
        await settle(tester);
        expect(tester.takeException(), isNull);

        // Mid-run app bar ("Making 4K · 1 of 2" and Cancel all).
        upscaler.gate = Completer<void>();
        await tester.tap(find.text('Make 4K'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        upscaler.gate!.complete();
        await settle(tester);
        expect(tester.takeException(), isNull); // finished rows, with all their buttons

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Done'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
