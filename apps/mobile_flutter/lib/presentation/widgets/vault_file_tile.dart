import 'package:flutter/material.dart';

import '../../domain/entities/vault_file.dart';
import 'vault_thumbnail.dart';

/// Grid card: full-bleed thumbnail with type badges, the name over a bottom
/// scrim, a staggered entrance and a press-down scale.
class VaultFileTile extends StatelessWidget {
  final VaultFile file;
  final VoidCallback onTap;

  /// Position in the grid, used to stagger the entrance animation.
  final int index;

  const VaultFileTile({super.key, required this.file, required this.onTap, this.index = 0});

  String get _sizeLabel {
    final kb = file.sizeBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedTileEntrance(
      index: index,
      child: PressableThumbnailCard(
        onTap: onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            VaultThumbnail(file: file, showBadges: true, borderRadius: 0, animatePreview: true),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x00000000), Color(0xCC000000)],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 18, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        file.originalName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        _sizeLabel,
                        style: theme.textTheme.labelSmall?.copyWith(color: Colors.white70),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (file.isFavorite)
              const Positioned(
                top: 6,
                right: 6,
                child: Icon(
                  Icons.star_rounded,
                  size: 18,
                  color: Color(0xFFFBBF24),
                  shadows: [Shadow(blurRadius: 4, color: Colors.black54)],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
