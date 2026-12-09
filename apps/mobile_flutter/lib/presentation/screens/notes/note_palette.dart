import 'package:flutter/material.dart';

/// Card colours for notes. Index 0 means "no colour" (theme surface);
/// the rest are dark-friendly tints.
const notePaletteColors = <Color?>[
  null,
  Color(0xFF2DD4BF), // turquesa
  Color(0xFF8B5CF6), // violeta
  Color(0xFFEC4899), // rosa
  Color(0xFF3B82F6), // azul
  Color(0xFFF59E0B), // ámbar
  Color(0xFF10B981), // verde
];

Color noteBackground(BuildContext context, int index) {
  final scheme = Theme.of(context).colorScheme;
  final tint = index > 0 && index < notePaletteColors.length ? notePaletteColors[index] : null;
  if (tint == null) return scheme.surfaceContainerHighest;
  return Color.alphaBlend(tint.withValues(alpha: 0.22), scheme.surfaceContainerHigh);
}
