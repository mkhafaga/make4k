import 'package:flutter/material.dart';

import 'engine_service.dart';

/// Shows which GPU the AI will use, or why it can't run.
class EngineStatusBanner extends StatelessWidget {
  const EngineStatusBanner({super.key, required this.status});

  final EngineStatus? status;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final scheme = Theme.of(context).colorScheme;

    final (IconData icon, Color color, String text) = switch (s) {
      null => (Icons.hourglass_empty, scheme.outline, 'Checking your graphics card…'),
      EngineStatus(installed: false) => (
          Icons.error_outline,
          scheme.error,
          'The AI engine is missing. Reinstall Make4K.',
        ),
      EngineStatus(ready: false) => (
          Icons.error_outline,
          scheme.error,
          'No compatible graphics card found. Make4K needs a GPU with Vulkan support; '
              'updating your graphics driver may fix this.',
        ),
      EngineStatus(slow: true) => (
          Icons.speed,
          scheme.tertiary,
          'Using ${s.selected!.name}. No dedicated GPU found, so upscaling will be slower.',
        ),
      _ => (Icons.memory, scheme.primary, 'AI runs on ${s.selected!.name}'),
    };

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Flexible(
          child: Text(text, style: TextStyle(color: color), key: const Key('engine-status')),
        ),
      ],
    );
  }
}
