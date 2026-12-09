import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers.dart';
import '../../../domain/entities/vault_file.dart';
import '../../../domain/repositories/vault_repository.dart';
import '../../../infrastructure/platform/system_channel.dart';
import '../../../media_engine/abstractions/video_engine.dart';
import '../../navigation/route_observers.dart';
import '../../playback/playback_visibility_controller.dart';
import 'decrypted_playback_view.dart';
import 'restore_action.dart';
import 'share_action.dart';

class VideoPlayerScreen extends ConsumerStatefulWidget {
  final VaultFile file;

  /// Ordered playback queue this file belongs to (e.g. the videos of a
  /// collection/album/library view). Empty means "just this one file".
  final List<VaultFile> queue;

  const VideoPlayerScreen({
    super.key,
    required this.file,
    this.queue = const [],
  });

  @override
  ConsumerState<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends ConsumerState<VideoPlayerScreen> {
  late List<VaultFile> _queue;
  late int _index;
  bool _isFullscreen = false;

  @override
  void initState() {
    super.initState();
    _queue = widget.queue.isEmpty ? [widget.file] : widget.queue;
    final found = _queue.indexWhere((f) => f.id == widget.file.id);
    _index = found < 0 ? 0 : found;
  }

  @override
  void dispose() {
    if (_isFullscreen) _restoreSystemChrome();
    super.dispose();
  }

  VaultFile get _current => _queue[_index];
  bool get _hasPrevious => _index > 0;
  bool get _hasNext => _index < _queue.length - 1;

  void _goTo(int index) {
    if (index < 0 || index >= _queue.length) return;
    setState(() => _index = index);
  }

  void _restoreSystemChrome() {
    SystemChrome.setPreferredOrientations([]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  void _setFullscreen(bool value) {
    if (value) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      _restoreSystemChrome();
    }
    setState(() => _isFullscreen = value);
  }

  @override
  Widget build(BuildContext context) {
    final file = _current;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: _isFullscreen
          ? null
          : AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              title: Text(file.originalName),
              actions: [
                ShareActionButton(file: file),
                IconButton(
                  icon: const Icon(Icons.file_download_outlined),
                  onPressed: () => restoreVaultFile(context, ref, file),
                ),
              ],
            ),
      // Re-keyed per file so switching tracks re-runs decryption and rebuilds
      // the player body for the new file from scratch.
      body: DecryptedPlaybackView(
        key: ValueKey(file.id),
        file: file,
        builder: (context, decrypted) => _VideoBody(
          vaultFile: file,
          decryptedFile: decrypted,
          hasPrevious: _hasPrevious,
          hasNext: _hasNext,
          onPrevious: _hasPrevious ? () => _goTo(_index - 1) : null,
          onNext: _hasNext ? () => _goTo(_index + 1) : null,
          isFullscreen: _isFullscreen,
          onToggleFullscreen: () => _setFullscreen(!_isFullscreen),
        ),
      ),
    );
  }
}

class _VideoBody extends ConsumerStatefulWidget {
  final VaultFile vaultFile;
  final File decryptedFile;
  final bool hasPrevious;
  final bool hasNext;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;

  const _VideoBody({
    required this.vaultFile,
    required this.decryptedFile,
    required this.hasPrevious,
    required this.hasNext,
    required this.onPrevious,
    required this.onNext,
    required this.isFullscreen,
    required this.onToggleFullscreen,
  });

  @override
  ConsumerState<_VideoBody> createState() => _VideoBodyState();
}

class _VideoBodyState extends ConsumerState<_VideoBody>
    with WidgetsBindingObserver, RouteAware {
  static const _speeds = [0.5, 1.0, 1.25, 1.5, 2.0];
  static const _hideControlsDelay = Duration(seconds: 3);
  static const _seekStepSeconds = 10;

  late final VideoEngine _engine;
  late final PlaybackVisibilityController _visibility;
  late final VaultRepository _vaultRepository;
  late final SystemChannel _systemChannel;
  ModalRoute<dynamic>? _route;
  bool _ready = false;
  bool _initializationFailed = false;
  double _speed = 1.0;
  double _volume = 1.0;
  double _brightness = 0.5;

  bool _isSeeking = false;
  double _seekDeltaSeconds = 0;

  bool _isAdjustingVolume = false;
  bool _isAdjustingBrightness = false;
  // A single vertical drag is either brightness (left half) or volume (right
  // half); decided at drag start so it can't flip mid-gesture.
  bool _verticalDragIsBrightness = false;

  bool _controlsVisible = true;
  bool _isDisposing = false;
  Timer? _hideControlsTimer;

  // The "Desliza arriba/abajo…" hints are shown the first time the controls
  // appear and dropped once they auto-hide or the user performs a gesture —
  // after that they'd just be clutter over the video.
  bool _showGestureHints = true;

  IconData? _doubleTapIcon;
  Timer? _doubleTapBadgeTimer;

  // Guards against auto-advancing more than once for the same completion.
  bool _advanced = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _engine = ref.read(videoEngineFactoryProvider)();
    _vaultRepository = ref.read(vaultRepositoryProvider);
    _systemChannel = ref.read(systemChannelProvider);
    _visibility = PlaybackVisibilityController(_pausePlayback);
    _systemChannel.getScreenBrightness().then((value) {
      if (mounted) setState(() => _brightness = value);
    });
    _engine.addListener(_onEngineTick);
    _engine
        .initialize(widget.decryptedFile)
        .then((_) async {
          if (!mounted) return;
          final resumeMs = widget.vaultFile.playbackPositionMs;
          final duration = _engine.value.duration;
          // Don't resume if the saved position is within the last 5s — that
          // usually means the video already finished.
          if (resumeMs != null &&
              resumeMs > 0 &&
              duration.inMilliseconds - resumeMs > 5000) {
            await _engine.seekTo(Duration(milliseconds: resumeMs));
          }
          if (!mounted) return;
          setState(() => _ready = true);
          if (_visibility.canStartAutomatically) {
            await _engine.play();
            _scheduleHideControls();
          }
        })
        .catchError((Object error) {
          if (mounted) setState(() => _initializationFailed = true);
        });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRoute = ModalRoute.of(context);
    if (identical(_route, nextRoute)) return;
    if (_route != null) vaultRouteObserver.unsubscribe(this);
    _route = nextRoute;
    _visibility.setRouteVisible(nextRoute?.isCurrent ?? true);
    if (nextRoute != null) vaultRouteObserver.subscribe(this, nextRoute);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visibility.setAppVisible(state == AppLifecycleState.resumed);
  }

  @override
  void didPush() {
    _visibility.setRouteVisible(true);
  }

  @override
  void didPushNext() {
    _visibility.setRouteVisible(false);
  }

  @override
  void didPopNext() {
    _visibility.setRouteVisible(true);
    // Deliberately do not resume automatically. Returning to a video should
    // require an explicit tap from the user.
  }

  @override
  void didPop() {
    _visibility.setRouteVisible(false);
  }

  void _pausePlayback() {
    if (_engine.value.isPlaying) {
      _engine.pause();
    }
    _cancelHideControls();
    // [stop] is also invoked while this state is being disposed. Calling
    // setState then causes a framework error and can leave the player route
    // in a bad state when the user closes it.
    if (!_isDisposing && mounted) {
      setState(() => _controlsVisible = true);
    }
  }

  void _onEngineTick() {
    // Auto-advance to the next queue item once the current one finishes.
    if (!_advanced && _engine.value.isCompleted && widget.onNext != null) {
      _advanced = true;
      widget.onNext!();
    }
  }

  @override
  void dispose() {
    _isDisposing = true;
    WidgetsBinding.instance.removeObserver(this);
    vaultRouteObserver.unsubscribe(this);
    _visibility.stop();
    _engine.removeListener(_onEngineTick);
    _hideControlsTimer?.cancel();
    _doubleTapBadgeTimer?.cancel();
    _vaultRepository.recordOpened(
      widget.vaultFile.id,
      playbackPositionMs: _engine.value.position.inMilliseconds,
    );
    // Hand brightness control back to the system so the vault doesn't leave
    // the whole device dimmed after the player closes.
    _systemChannel.clearScreenBrightness();
    _engine.dispose();
    super.dispose();
  }

  void _cancelHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = null;
  }

  void _scheduleHideControls() {
    _cancelHideControls();
    if (!_engine.value.isPlaying) return;
    _hideControlsTimer = Timer(_hideControlsDelay, () {
      if (mounted) {
        setState(() {
          _controlsVisible = false;
          _showGestureHints = false;
        });
      }
    });
  }

  void _setBrightness(double value) {
    setState(() => _brightness = value.clamp(0.0, 1.0));
    _systemChannel.setScreenBrightness(_brightness);
  }

  void _setVolume(double value) {
    setState(() => _volume = value.clamp(0.0, 1.0));
    _engine.setVolume(_volume);
  }

  void _onSideBarStart({required bool brightness}) {
    _cancelHideControls();
    setState(() {
      _showGestureHints = false;
      _isAdjustingBrightness = brightness;
      _isAdjustingVolume = !brightness;
    });
  }

  void _onSideBarEnd() {
    setState(() {
      _isAdjustingBrightness = false;
      _isAdjustingVolume = false;
    });
    _scheduleHideControls();
  }

  void _onTapVideo() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
      _scheduleHideControls();
      return;
    }
    _togglePlayback();
  }

  void _togglePlayback() {
    if (_engine.value.isPlaying) {
      _engine.pause();
      _cancelHideControls();
      setState(() => _controlsVisible = true);
    } else {
      _engine.play();
      setState(() => _controlsVisible = true);
      _scheduleHideControls();
    }
  }

  void _setSpeed(double speed) {
    setState(() => _speed = speed);
    _engine.setPlaybackSpeed(speed);
  }

  Future<void> _seekBy(int seconds) async {
    final target = _engine.value.position + Duration(seconds: seconds);
    final duration = _engine.value.duration;
    await _engine.seekTo(
      target < Duration.zero
          ? Duration.zero
          : (target > duration ? duration : target),
    );
    _scheduleHideControls();
  }

  Future<void> _onDoubleTapDown(TapDownDetails details) async {
    final width = MediaQuery.of(context).size.width;
    final isForward = details.globalPosition.dx > width / 2;
    final delta = Duration(
      seconds: isForward ? _seekStepSeconds : -_seekStepSeconds,
    );
    final target = _engine.value.position + delta;
    final duration = _engine.value.duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > duration ? duration : target);
    await _engine.seekTo(clamped);
    if (!mounted) return;
    _doubleTapBadgeTimer?.cancel();
    setState(
      () => _doubleTapIcon = isForward ? Icons.forward_10 : Icons.replay_10,
    );
    _doubleTapBadgeTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _doubleTapIcon = null);
    });
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    setState(() {
      _isSeeking = true;
      _seekDeltaSeconds = 0;
      _showGestureHints = false;
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    setState(() => _seekDeltaSeconds += details.delta.dx / 8);
  }

  Future<void> _onHorizontalDragEnd(DragEndDetails details) async {
    final target =
        _engine.value.position +
        Duration(milliseconds: (_seekDeltaSeconds * 1000).round());
    final duration = _engine.value.duration;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > duration ? duration : target);
    await _engine.seekTo(clamped);
    if (!mounted) return;
    setState(() {
      _isSeeking = false;
      _seekDeltaSeconds = 0;
    });
  }

  void _onVerticalDragStart(DragStartDetails details) {
    final width = MediaQuery.of(context).size.width;
    final isBrightness = details.globalPosition.dx < width / 2;
    setState(() {
      _verticalDragIsBrightness = isBrightness;
      _isAdjustingBrightness = isBrightness;
      _isAdjustingVolume = !isBrightness;
      _showGestureHints = false;
    });
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final height = MediaQuery.of(context).size.height;
    if (_verticalDragIsBrightness) {
      _setBrightness(_brightness - details.delta.dy / height);
    } else {
      _setVolume(_volume - details.delta.dy / height);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    setState(() {
      _isAdjustingVolume = false;
      _isAdjustingBrightness = false;
    });
  }

  String _format(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hours = d.inHours;
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  String _speedLabel(double speed) => speed == speed.roundToDouble()
      ? '${speed.toInt()}x'
      : '${speed}x';

  @override
  Widget build(BuildContext context) {
    if (_initializationFailed) {
      return const Center(
        child: Text(
          'No se pudo reproducir este video.',
          style: TextStyle(color: Colors.white),
        ),
      );
    }
    if (!_ready) {
      return const Center(
        child: CircularProgressIndicator(color: _accent),
      );
    }
    return SizedBox.expand(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _onTapVideo,
        onDoubleTapDown: _onDoubleTapDown,
        onHorizontalDragStart: _onHorizontalDragStart,
        onHorizontalDragUpdate: _onHorizontalDragUpdate,
        onHorizontalDragEnd: _onHorizontalDragEnd,
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        child: Stack(
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: _engine.value.aspectRatio,
                child: _engine.buildSurface(),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                ignoring: !_controlsVisible,
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 250),
                  child: _buildOverlay(),
                ),
              ),
            ),
            if (_doubleTapIcon != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: _Badge(
                      icon: _doubleTapIcon!,
                      label: '${_seekStepSeconds}s',
                    ),
                  ),
                ),
              ),
            if (_isSeeking)
              Positioned.fill(
                child: IgnorePointer(child: Center(child: _buildSeekBadge())),
              ),
            if (_isAdjustingVolume)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: _Badge(
                      icon: _volume == 0 ? Icons.volume_off : Icons.volume_up,
                      label: '${(_volume * 100).round()}%',
                    ),
                  ),
                ),
              ),
            if (_isAdjustingBrightness)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: _Badge(
                      icon: Icons.brightness_6,
                      label: '${(_brightness * 100).round()}%',
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Horizontal-drag feedback: the absolute target time, not just the delta,
  /// so the user knows exactly where the release will land.
  Widget _buildSeekBadge() {
    final value = _engine.value;
    final target =
        value.position +
        Duration(milliseconds: (_seekDeltaSeconds * 1000).round());
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > value.duration ? value.duration : target);
    final delta = _seekDeltaSeconds.round();
    return _Badge(
      icon: delta >= 0 ? Icons.fast_forward : Icons.fast_rewind,
      label:
          '${_format(clamped)} / ${_format(value.duration)}  '
          '(${delta >= 0 ? '+' : ''}${delta}s)',
    );
  }

  Widget _buildOverlay() {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x99000000),
            Color(0x00000000),
            Color(0x00000000),
            Color(0xD9000000),
          ],
          stops: [0, 0.22, 0.55, 1],
        ),
      ),
      // SafeArea keeps the progress bar and buttons clear of the system
      // navigation bar (3-button or gesture pill) in portrait, and of
      // cutouts in landscape — the Scaffold only consumes the top inset
      // (via its AppBar), never the bottom one.
      child: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            Expanded(child: _buildMiddle()),
            _Controls(
              engine: _engine,
              format: _format,
              hasPrevious: widget.hasPrevious,
              hasNext: widget.hasNext,
              onPrevious: widget.onPrevious,
              onNext: widget.onNext,
              onSeekBack: () => _seekBy(-_seekStepSeconds),
              onSeekForward: () => _seekBy(_seekStepSeconds),
              onTogglePlay: _togglePlayback,
              onScrubStart: _cancelHideControls,
              onScrubEnd: _scheduleHideControls,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 0),
      child: Row(
        children: [
          PopupMenuButton<double>(
            tooltip: 'Velocidad de reproducción',
            initialValue: _speed,
            onSelected: _setSpeed,
            itemBuilder: (context) => [
              for (final speed in _speeds)
                PopupMenuItem(value: speed, child: Text(_speedLabel(speed))),
            ],
            child: _Pill(
              child: Text(
                _speedLabel(_speed),
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ),
          const Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _Pill(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock, size: 14, color: Colors.white),
                      SizedBox(width: 6),
                      Text(
                        'Contenido protegido',
                        style: TextStyle(color: Colors.white, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: widget.isFullscreen
                ? 'Salir de pantalla completa'
                : 'Pantalla completa',
            color: Colors.white,
            onPressed: widget.onToggleFullscreen,
            icon: Icon(
              widget.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
            ),
          ),
        ],
      ),
    );
  }

  /// Brightness bar (left), gesture hints (centre) and volume bar (right).
  Widget _buildMiddle() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final showBars = constraints.maxHeight >= 110;
        final barHeight = (constraints.maxHeight - 56).clamp(60.0, 150.0);
        return Row(
          children: [
            if (showBars)
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: _LevelBar(
                  icon: Icons.light_mode_outlined,
                  value: _brightness,
                  height: barHeight,
                  semanticsLabel: 'Brillo',
                  onChangeStart: () => _onSideBarStart(brightness: true),
                  onChanged: _setBrightness,
                  onChangeEnd: _onSideBarEnd,
                ),
              ),
            Expanded(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showGestureHints ? 1 : 0,
                  duration: const Duration(milliseconds: 300),
                  child: const Stack(
                    children: [
                      Align(
                        alignment: Alignment(-0.85, -0.15),
                        child: _GestureHint(
                          hint: 'Desliza arriba/abajo',
                          label: 'Brillo',
                          icon: Icons.unfold_more,
                        ),
                      ),
                      Align(
                        alignment: Alignment(0.85, -0.15),
                        child: _GestureHint(
                          hint: 'Desliza arriba/abajo',
                          label: 'Volumen',
                          icon: Icons.unfold_more,
                        ),
                      ),
                      Align(
                        alignment: Alignment(0, 0.85),
                        child: _GestureHint(
                          hint: 'Desliza izquierda/derecha',
                          label: 'Buscar',
                          icon: Icons.code,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (showBars)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: _LevelBar(
                  icon: _volume == 0 ? Icons.volume_off : Icons.volume_up,
                  value: _volume,
                  height: barHeight,
                  semanticsLabel: 'Volumen',
                  onChangeStart: () => _onSideBarStart(brightness: false),
                  onChanged: _setVolume,
                  onChangeEnd: _onSideBarEnd,
                ),
              ),
          ],
        );
      },
    );
  }
}

const _accent = Color(0xFF2DD4BF);

class _Controls extends StatefulWidget {
  const _Controls({
    required this.engine,
    required this.format,
    required this.hasPrevious,
    required this.hasNext,
    required this.onPrevious,
    required this.onNext,
    required this.onSeekBack,
    required this.onSeekForward,
    required this.onTogglePlay,
    required this.onScrubStart,
    required this.onScrubEnd,
  });

  final VideoEngine engine;
  final String Function(Duration) format;
  final bool hasPrevious;
  final bool hasNext;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;
  final VoidCallback onTogglePlay;
  final VoidCallback onScrubStart;
  final VoidCallback onScrubEnd;

  @override
  State<_Controls> createState() => _ControlsState();
}

class _ControlsState extends State<_Controls> {
  double? _dragValue;

  static const _timeStyle = TextStyle(
    color: Colors.white,
    fontSize: 13,
    fontWeight: FontWeight.w500,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final format = widget.format;
    final showQueueControls = widget.hasPrevious || widget.hasNext;
    return AnimatedBuilder(
      animation: engine,
      builder: (context, _) {
        final value = engine.value;
        final durationMs = value.duration.inMilliseconds;
        final max = durationMs > 0 ? durationMs.toDouble() : 1.0;
        final current = (_dragValue ?? value.position.inMilliseconds.toDouble())
            .clamp(0.0, max);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    format(Duration(milliseconds: current.round())),
                    style: _timeStyle,
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: _dragValue == null ? 4 : 6,
                        activeTrackColor: _accent,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: _accent,
                        overlayColor: _accent.withValues(alpha: 0.25),
                        trackShape: const RoundedRectSliderTrackShape(),
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 8,
                          elevation: 3,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 18,
                        ),
                        showValueIndicator:
                            ShowValueIndicator.onlyForContinuous,
                        valueIndicatorColor: _accent,
                        valueIndicatorTextStyle: const TextStyle(
                          color: Colors.black,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: Slider(
                        min: 0,
                        max: max,
                        value: current,
                        label: format(Duration(milliseconds: current.round())),
                        onChangeStart: (_) => widget.onScrubStart(),
                        onChanged: durationMs > 0
                            ? (v) => setState(() => _dragValue = v)
                            : null,
                        onChangeEnd: (v) {
                          engine.seekTo(Duration(milliseconds: v.round()));
                          setState(() => _dragValue = null);
                          widget.onScrubEnd();
                        },
                      ),
                    ),
                  ),
                  Text(format(value.duration), style: _timeStyle),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (showQueueControls)
                    IconButton(
                      tooltip: 'Anterior',
                      iconSize: 30,
                      color: Colors.white,
                      disabledColor: Colors.white24,
                      onPressed: widget.hasPrevious ? widget.onPrevious : null,
                      icon: const Icon(Icons.skip_previous),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Retroceder 10 segundos',
                    iconSize: 32,
                    color: Colors.white,
                    onPressed: widget.onSeekBack,
                    icon: const Icon(Icons.replay_10),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    tooltip: value.isPlaying ? 'Pausar' : 'Reproducir',
                    iconSize: 36,
                    style: IconButton.styleFrom(
                      fixedSize: const Size(64, 64),
                      backgroundColor: Colors.white.withValues(alpha: 0.14),
                      shape: const CircleBorder(
                        side: BorderSide(color: Colors.white24),
                      ),
                    ),
                    onPressed: widget.onTogglePlay,
                    icon: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      transitionBuilder: (child, animation) =>
                          ScaleTransition(scale: animation, child: child),
                      child: Icon(
                        value.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        key: ValueKey(value.isPlaying),
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  IconButton(
                    tooltip: 'Adelantar 10 segundos',
                    iconSize: 32,
                    color: Colors.white,
                    onPressed: widget.onSeekForward,
                    icon: const Icon(Icons.forward_10),
                  ),
                  const SizedBox(width: 8),
                  if (showQueueControls)
                    IconButton(
                      tooltip: 'Siguiente',
                      iconSize: 30,
                      color: Colors.white,
                      disabledColor: Colors.white24,
                      onPressed: widget.hasNext ? widget.onNext : null,
                      icon: const Icon(Icons.skip_next),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Vertical level indicator (brightness/volume) that can also be dragged or
/// tapped directly. Being deeper in the tree than the screen-wide vertical
/// drag detector, it wins the gesture arena for drags that start on it.
class _LevelBar extends StatelessWidget {
  const _LevelBar({
    required this.icon,
    required this.value,
    required this.height,
    required this.semanticsLabel,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final IconData icon;
  final double value;
  final double height;
  final String semanticsLabel;
  final VoidCallback onChangeStart;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  void _setFrom(Offset local) => onChanged(1 - local.dy / height);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      value: '${(value * 100).round()}%',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white12),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: Colors.white),
              const SizedBox(height: 10),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (d) {
                  onChangeStart();
                  _setFrom(d.localPosition);
                },
                onVerticalDragUpdate: (d) => _setFrom(d.localPosition),
                onVerticalDragEnd: (_) => onChangeEnd(),
                onTapDown: (d) {
                  onChangeStart();
                  _setFrom(d.localPosition);
                },
                onTapUp: (_) => onChangeEnd(),
                onTapCancel: onChangeEnd,
                child: SizedBox(
                  width: 40,
                  height: height,
                  child: CustomPaint(painter: _LevelBarPainter(value)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LevelBarPainter extends CustomPainter {
  _LevelBarPainter(this.value);

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    const trackWidth = 4.0;
    final x = size.width / 2;
    final track = RRect.fromRectAndRadius(
      Rect.fromLTWH(x - trackWidth / 2, 0, trackWidth, size.height),
      const Radius.circular(2),
    );
    canvas.drawRRect(track, Paint()..color = Colors.white24);
    final fillTop = size.height * (1 - value.clamp(0.0, 1.0));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          x - trackWidth / 2,
          fillTop,
          trackWidth,
          size.height - fillTop,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = _accent,
    );
    canvas.drawCircle(Offset(x, fillTop), 7, Paint()..color = _accent);
  }

  @override
  bool shouldRepaint(_LevelBarPainter oldDelegate) =>
      oldDelegate.value != value;
}

class _GestureHint extends StatelessWidget {
  const _GestureHint({
    required this.hint,
    required this.label,
    required this.icon,
  });

  final String hint;
  final String label;
  final IconData icon;

  static const _shadow = [Shadow(blurRadius: 6, color: Colors.black87)];

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            hint,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
              shadows: _shadow,
            ),
          ),
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: Colors.white70, shadows: _shadow),
              const SizedBox(width: 4),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  shadows: _shadow,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: child,
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final IconData icon;
  final String label;

  const _Badge({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 24),
            if (label.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
