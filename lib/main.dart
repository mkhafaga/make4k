import 'package:flutter/material.dart';

import 'engine/engine_service.dart';
import 'engine/engine_status_banner.dart';

void main() {
  runApp(Make4KApp(engine: EngineService()));
}

class Make4KApp extends StatelessWidget {
  const Make4KApp({super.key, required this.engine});

  final EngineService engine;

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
      home: HomeScreen(engine: engine),
    );
  }
}

/// Placeholder home screen. The drop zone and queue arrive in S3.1.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.engine});

  final EngineService engine;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  EngineStatus? _status;

  @override
  void initState() {
    super.initState();
    widget.engine.probe().then((s) {
      if (mounted) setState(() => _status = s);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hd_outlined, size: 96, color: theme.colorScheme.primary),
              const SizedBox(height: 16),
              Text('Make4K', style: theme.textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                'Drop images here to upscale them to 4K',
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: 32),
              EngineStatusBanner(status: _status),
            ],
          ),
        ),
      ),
    );
  }
}
