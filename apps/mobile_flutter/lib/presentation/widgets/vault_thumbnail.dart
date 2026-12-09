import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers.dart';
import '../../domain/entities/file_category.dart';
import '../../domain/entities/vault_file.dart';

IconData iconForCategory(FileCategory category) => switch (category) {
      FileCategory.image => Icons.image_outlined,
      FileCategory.video => Icons.movie_outlined,
      FileCategory.audio => Icons.audiotrack_outlined,
      FileCategory.pdf => Icons.picture_as_pdf_outlined,
      FileCategory.generic => Icons.insert_drive_file_outlined,
    };

Color colorForCategory(FileCategory category) => switch (category) {
      FileCategory.video => const Color(0xFF8B5CF6),
      FileCategory.audio => const Color(0xFFEC4899),
      FileCategory.image => const Color(0xFF3B82F6),
      FileCategory.pdf => const Color(0xFFEF4444),
      FileCategory.generic => const Color(0xFF10B981),
    };

/// Shows a decrypted thumbnail when [file] has one, falling back to a
/// category-tinted placeholder otherwise. While the thumbnail decrypts a
/// shimmer is shown, and the image fades in once ready.
///
/// With [showBadges], type cues are drawn on top: a play button for videos
/// and a small type chip for audio/PDF, so a grid of tiles reads at a glance.
class VaultThumbnail extends ConsumerWidget {
  final VaultFile file;
  final double iconSize;
  final bool showBadges;
  final double borderRadius;

  /// For videos with sampled preview frames, cycle through them (crossfade
  /// plus a slow zoom) instead of showing the single cover frame.
  final bool animatePreview;

  const VaultThumbnail({
    super.key,
    required this.file,
    this.iconSize = 40,
    this.showBadges = false,
    this.borderRadius = 12,
    this.animatePreview = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fallback = _CategoryPlaceholder(category: file.category, iconSize: iconSize);

    List<Uint8List>? previewFrames;
    if (animatePreview && file.category == FileCategory.video) {
      previewFrames = ref
          .watch(videoPreviewFramesProvider((fileId: file.id, fileSaltBase64: file.fileSaltBase64)))
          .value;
    }

    Widget content;
    if (previewFrames != null && previewFrames.length > 1) {
      content = _PreviewCycler(frames: previewFrames, seed: file.id.hashCode);
    } else if (!file.hasThumbnail) {
      content = fallback;
    } else {
      final key = (
        fileSaltBase64: file.fileSaltBase64,
        thumbnailFileName: file.thumbnailFileName!,
        thumbnailNoncePrefixBase64: file.thumbnailNoncePrefixBase64!,
      );
      content = ref.watch(thumbnailBytesProvider(key)).when(
            loading: () => _Shimmer(category: file.category),
            error: (_, _) => fallback,
            data: (bytes) => bytes == null || bytes.isEmpty ? fallback : _FadeInImage(bytes: bytes),
          );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          content,
          if (showBadges) ..._badges(),
        ],
      ),
    );
  }

  List<Widget> _badges() {
    switch (file.category) {
      case FileCategory.video:
        return [const Center(child: _PlayBadge())];
      case FileCategory.audio:
        return [
          const Positioned(left: 6, bottom: 6, child: _TypeChip(icon: Icons.music_note)),
        ];
      case FileCategory.pdf:
        return [
          const Positioned(left: 6, bottom: 6, child: _TypeChip(label: 'PDF', color: Color(0xFFDC2626))),
        ];
      case FileCategory.image:
      case FileCategory.generic:
        return const [];
    }
  }
}

class _FadeInImage extends StatelessWidget {
  const _FadeInImage({required this.bytes});

  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    return Image.memory(
      bytes,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return AnimatedOpacity(
          opacity: frame == null ? 0 : 1,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOut,
          child: child,
        );
      },
    );
  }
}

/// Crossfades through a video's preview frames with a slow zoom, so video
/// tiles show what's in them instead of a single still.
class _PreviewCycler extends StatefulWidget {
  const _PreviewCycler({required this.frames, required this.seed});

  final List<Uint8List> frames;

  /// Offsets the starting frame and timing per file, so a grid of videos
  /// doesn't change frame all in lockstep.
  final int seed;

  @override
  State<_PreviewCycler> createState() => _PreviewCyclerState();
}

class _PreviewCyclerState extends State<_PreviewCycler> {
  static const _frameDuration = Duration(milliseconds: 1400);

  late int _index = widget.seed.abs() % widget.frames.length;
  Timer? _startTimer;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startTimer = Timer(Duration(milliseconds: widget.seed.abs() % 900), () {
      _timer = Timer.periodic(_frameDuration, (_) {
        if (mounted) setState(() => _index = (_index + 1) % widget.frames.length);
      });
    });
  }

  @override
  void dispose() {
    _startTimer?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.frames[_index % widget.frames.length];
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 450),
      layoutBuilder: (current, previous) => Stack(
        fit: StackFit.expand,
        children: [...previous, if (current != null) current],
      ),
      child: TweenAnimationBuilder<double>(
        key: ValueKey(_index),
        tween: Tween(begin: 1.0, end: 1.08),
        duration: _frameDuration + const Duration(milliseconds: 450),
        builder: (context, scale, child) => Transform.scale(scale: scale, child: child),
        child: Image.memory(
          frame,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
        ),
      ),
    );
  }
}

class _CategoryPlaceholder extends StatelessWidget {
  const _CategoryPlaceholder({required this.category, required this.iconSize});

  final FileCategory category;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final color = colorForCategory(category);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0.08)],
        ),
      ),
      child: Center(child: Icon(iconForCategory(category), size: iconSize, color: color)),
    );
  }
}

/// Light sweep over a category-tinted background while the encrypted
/// thumbnail is being decrypted.
class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.category});

  final FileCategory category;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = colorForCategory(widget.category).withValues(alpha: 0.12);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value * 3 - 1; // sweep from -1 to 2
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(t - 1, -0.3),
              end: Alignment(t, 0.3),
              colors: [base, Colors.white.withValues(alpha: 0.10), base],
              stops: const [0.1, 0.5, 0.9],
            ),
          ),
        );
      },
    );
  }
}

class _PlayBadge extends StatelessWidget {
  const _PlayBadge();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = (math.min(constraints.maxWidth, constraints.maxHeight) * 0.32).clamp(18.0, 52.0);
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white54),
          ),
          child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: size * 0.62),
        );
      },
    );
  }
}

class _TypeChip extends StatelessWidget {
  const _TypeChip({this.icon, this.label, this.color});

  final IconData? icon;
  final String? label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color ?? Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(
                label!,
                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
              ),
      ),
    );
  }
}

/// Staggered fade/slide-in for list and grid tiles, so they don't just pop
/// into place.
class AnimatedTileEntrance extends StatelessWidget {
  const AnimatedTileEntrance({super.key, required this.index, required this.child});

  /// Position in the list; drives the stagger delay (capped so long lists
  /// don't wait forever).
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final delayMs = math.min(index, 8) * 45;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 320 + delayMs),
      curve: Interval(delayMs / (320 + delayMs), 1, curve: Curves.easeOutCubic),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(offset: Offset(0, (1 - t) * 18), child: child),
      ),
      child: child,
    );
  }
}

/// A rounded, tappable thumbnail card that scales down slightly while
/// pressed. Uses [InkWell.onHighlightChanged], which is cancelled when the
/// touch turns into a scroll, so tiles don't shrink while flinging a list.
class PressableThumbnailCard extends StatefulWidget {
  const PressableThumbnailCard({
    super.key,
    required this.onTap,
    required this.child,
    this.borderRadius = 16,
  });

  final VoidCallback onTap;
  final Widget child;
  final double borderRadius;

  @override
  State<PressableThumbnailCard> createState() => _PressableThumbnailCardState();
}

class _PressableThumbnailCardState extends State<PressableThumbnailCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(widget.borderRadius);
    return AnimatedScale(
      scale: _pressed ? 0.95 : 1,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            // Ink drawn above the thumbnail; on the Material itself it would
            // be hidden behind the opaque image.
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: widget.onTap,
                onHighlightChanged: (value) => setState(() => _pressed = value),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
