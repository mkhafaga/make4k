import 'package:flutter/material.dart';

void main() {
  runApp(const Make4KApp());
}

class Make4KApp extends StatelessWidget {
  const Make4KApp({super.key});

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
      home: const HomeScreen(),
    );
  }
}

/// Placeholder home screen. The drop zone and queue arrive in S3.1.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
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
          ],
        ),
      ),
    );
  }
}
