import 'package:flutter/material.dart';

import '../../../infrastructure/platform/isolated_space_channel.dart';

class AppIcon extends StatelessWidget {
  const AppIcon({required this.app, required this.size, super.key});

  final IsolatedApp app;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bytes = app.icon;
    if (bytes == null) return Icon(Icons.android, size: size);
    return Image.memory(
      bytes,
      width: size,
      height: size,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => Icon(Icons.android, size: size),
    );
  }
}
