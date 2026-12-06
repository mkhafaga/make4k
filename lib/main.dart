import 'dart:async';

import 'package:flutter/material.dart';

import 'engine/engine_service.dart';
import 'engine/engine_status_banner.dart';
import 'platform/native_bridge.dart';
import 'queue/queue_controller.dart';
import 'queue/queue_view.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(Make4KApp(
    engine: EngineService(),
    host: NativeBridge(),
    queue: QueueController(),
    initialPaths: args,
  ));
}

class Make4KApp extends StatelessWidget {
  const Make4KApp({
    super.key,
    required this.engine,
    required this.host,
    required this.queue,
    this.initialPaths = const [],
  });

  final EngineService engine;
  final NativeHost host;
  final QueueController queue;

  /// Files or folders passed on the command line (e.g. "Open with").
  final List<String> initialPaths;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Make4K',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: HomeScreen(engine: engine, host: host, queue: queue, initialPaths: initialPaths),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.engine,
    required this.host,
    required this.queue,
    this.initialPaths = const [],
  });

  final EngineService engine;
  final NativeHost host;
  final QueueController queue;
  final List<String> initialPaths;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  EngineStatus? _status;
  StreamSubscription<List<String>>? _drops;

  QueueController get _queue => widget.queue;

  @override
  void initState() {
    super.initState();
    _drops = widget.host.droppedFiles.listen(_add);
    _queue.addListener(_changed);
    widget.engine.probe().then((s) {
      if (mounted) setState(() => _status = s);
    });
    if (widget.initialPaths.isNotEmpty) _add(widget.initialPaths);
  }

  @override
  void dispose() {
    _drops?.cancel();
    _queue.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  Future<void> _add(List<String> paths) async {
    final r = await _queue.addPaths(paths);
    if (!mounted) return;
    final notes = [
      if (r.notImages > 0) '${r.notImages} file${r.notImages == 1 ? '' : 's'} skipped (not an image)',
      if (r.duplicates > 0) '${r.duplicates} already in the list',
    ];
    if (r.added == 0 && notes.isEmpty) notes.add('No images found');
    if (notes.isNotEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(notes.join(' · '))));
    }
  }

  Future<void> _pickImages() async => _add(await widget.host.pickImages());

  Future<void> _pickFolders() async {
    final folders = await widget.host.pickFolders();
    if (folders.isNotEmpty) await _add(folders);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = _queue.items.length;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(Icons.hd_outlined, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            const Text('Make4K'),
          ],
        ),
        actions: [
          if (!_queue.isEmpty) ...[
            Center(
              child: Text('$count image${count == 1 ? '' : 's'}', style: theme.textTheme.labelLarge),
            ),
            const SizedBox(width: 16),
            TextButton.icon(
              onPressed: _pickFolders,
              icon: const Icon(Icons.folder_outlined),
              label: const Text('Add folder'),
            ),
            const SizedBox(width: 4),
            FilledButton.tonalIcon(
              onPressed: _pickImages,
              icon: const Icon(Icons.add),
              label: const Text('Add images'),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Clear list',
              onPressed: _queue.clear,
              icon: const Icon(Icons.clear_all),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
      body: _queue.isEmpty
          ? DropZone(onAddImages: _pickImages, onAddFolders: _pickFolders)
          : QueueList(controller: _queue),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        // A Row, not Center: Center would grow to the full window height here
        // and squeeze the list out of view.
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [Flexible(child: EngineStatusBanner(status: _status))],
        ),
      ),
    );
  }
}
