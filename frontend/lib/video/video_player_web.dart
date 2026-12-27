import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../services/log_service.dart';
import 'video_player_service.dart';
import 'web_player_overlays.dart';
import 'web_progress_bar.dart';
import 'web_youtube_bridge.dart';

export 'web_youtube_bridge.dart' show WebYoutubeBridge;

VideoPlayerWidget createVideoPlayer({
  Key? key,
  ValueNotifier<bool>? resizingNotifier,
  required String? matchId,
  required String? youtubeId,
  required String imageUrl,
  required int offsetSeconds,
  int? matchDurationSeconds,
  bool isLive = false,
  int? startSq,
  required void Function() onDoubleTap,
  bool autoPlay = true,
  bool isFullscreen = false,
  bool isBrowserFullscreen = false,
  VoidCallback? onBack,
  void Function(Duration position)? onSeek,
}) {
  return WebVideoPlayerWidget(
    key: key,
    resizingNotifier: resizingNotifier,
    matchId: matchId,
    youtubeId: youtubeId,
    imageUrl: imageUrl,
    offsetSeconds: offsetSeconds,
    matchDurationSeconds: matchDurationSeconds,
    isLive: isLive,
    startSq: startSq,
    onDoubleTap: onDoubleTap,
    autoPlay: autoPlay,
    isFullscreen: isFullscreen,
    isBrowserFullscreen: isBrowserFullscreen,
    onBack: onBack,
    onSeek: onSeek,
  );
}

class WebVideoPlayerWidget extends VideoPlayerWidget {
  final WebYoutubeBridge Function()? createBridge;

  const WebVideoPlayerWidget({
    super.key,
    super.resizingNotifier,
    required super.matchId,
    required super.youtubeId,
    required super.imageUrl,
    required super.offsetSeconds,
    super.matchDurationSeconds,
    super.isLive = false,
    super.startSq,
    required super.onDoubleTap,
    super.autoPlay = true,
    super.isFullscreen = false,
    super.isBrowserFullscreen = false,
    super.onBack,
    super.onSeek,
    this.createBridge,
  });

  @override
  State<WebVideoPlayerWidget> createState() => _WebVideoPlayerState();
}

enum _PlaybackPhase { idle, loadingInitial, loading, playing, ended }

class _WebVideoPlayerState extends State<WebVideoPlayerWidget> {
  static const Duration _autoHideDelay = Duration(seconds: 3);
  static const Duration _seekHoldDelay = Duration(milliseconds: 500);
  static const Duration _doubleClickThreshold = Duration(milliseconds: 300);
  static const Duration _keyboardSeekStep = Duration(seconds: 10);
  static const Duration _loadingTimeout = Duration(seconds: 8);
  static const Duration _initialPauseGrace = Duration(milliseconds: 2500);

  late final WebYoutubeBridge _bridge;
  final FocusNode _playerFocusNode = FocusNode(debugLabel: 'web_video_player');
  final List<StreamSubscription<Object?>> _subs = [];
  Timer? _controlsTimer;
  Timer? _seekCommitTimer;
  Timer? _singleClickTimer;
  Timer? _loadingTimeoutTimer;
  Timer? _initialPauseGraceTimer;

  _PlaybackPhase _phase = _PlaybackPhase.idle;
  bool _isBuffering = false;
  bool _isMuted = false;
  bool _showControls = true;
  bool _isDraggingProgress = false;
  bool _youtubeControlsUnlocked = false;
  YoutubeError _playerError = YoutubeError.none;
  String? _playbackQuality;
  int _loadGen = 0;

  Duration _streamPosition = Duration.zero;
  Duration _streamDuration = Duration.zero;
  Duration? _pendingSeekPosition;

  bool get _isLoading =>
      _phase == _PlaybackPhase.loadingInitial ||
      _phase == _PlaybackPhase.loading;
  bool get _isPlaying => _phase == _PlaybackPhase.playing;
  bool get _isEnded => _phase == _PlaybackPhase.ended;
  bool get _inDoubleClickWindow => _singleClickTimer?.isActive ?? false;
  bool get _inInitialPauseGrace => _initialPauseGraceTimer?.isActive ?? false;

  bool get _hasVideo =>
      widget.youtubeId != null && widget.youtubeId!.isNotEmpty;

  bool get _hasMatchDuration =>
      widget.matchDurationSeconds != null && widget.matchDurationSeconds! > 0;

  Duration get _matchOffset => _hasMatchDuration
      ? Duration(seconds: widget.offsetSeconds < 0 ? 0 : widget.offsetSeconds)
      : Duration.zero;

  Duration get _effectiveDuration => _hasMatchDuration
      ? Duration(seconds: widget.matchDurationSeconds!)
      : _streamDuration;

  @override
  void initState() {
    super.initState();
    _bridge = widget.createBridge?.call() ?? YoutubeIframeBridge();
    _subs.addAll([
      _bridge.playerStateStream.listen(
        _onPlayerStateChanged,
        onError: (Object error) => _log('state stream error: $error'),
      ),
      _bridge.positionStream.listen(
        _onPositionChanged,
        onError: (Object error) => _log('position stream error: $error'),
      ),
      _bridge.durationStream.listen(
        _onDurationChanged,
        onError: (Object error) => _log('duration stream error: $error'),
      ),
      _bridge.errorStream.listen(
        _onErrorChanged,
        onError: (Object error) => _log('error stream error: $error'),
      ),
      _bridge.playbackQualityStream.listen(
        _onQualityChanged,
        onError: (Object error) => _log('quality stream error: $error'),
      ),
    ]);
    _loadCurrentVideo();
  }

  @override
  void didUpdateWidget(covariant WebVideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final videoChanged =
        oldWidget.matchId != widget.matchId ||
        oldWidget.youtubeId != widget.youtubeId ||
        oldWidget.offsetSeconds != widget.offsetSeconds;
    if (videoChanged) {
      _resetAndLoad();
      return;
    }

    if (!oldWidget.autoPlay && widget.autoPlay && _hasVideo && !_isPlaying) {
      _phase = _PlaybackPhase.loading;
      _startLoadingTimers();
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
    }
  }

  @override
  void dispose() {
    _loadGen++;
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    _cancelAllTimers();
    _playerFocusNode.dispose();
    _bridge.dispose();
    super.dispose();
  }

  void _cancelAllTimers() {
    _controlsTimer?.cancel();
    _seekCommitTimer?.cancel();
    _singleClickTimer?.cancel();
    _loadingTimeoutTimer?.cancel();
    _initialPauseGraceTimer?.cancel();
  }

  void _cancelPendingSingleClick() => _singleClickTimer?.cancel();

  void _resetAndLoad() {
    _loadGen++;
    _cancelAllTimers();
    _phase = _PlaybackPhase.idle;
    _isBuffering = false;
    _isDraggingProgress = false;
    _youtubeControlsUnlocked = false;
    _showControls = true;
    _playerError = YoutubeError.none;
    _playbackQuality = null;
    _streamPosition = Duration.zero;
    _streamDuration = Duration.zero;
    _pendingSeekPosition = null;
    _loadCurrentVideo();
  }

  void _retryCurrentVideo() {
    _cancelPendingSingleClick();
    _resetAndLoad();
    setState(() {});
  }

  void _unlockYoutubeControls() {
    _cancelPendingSingleClick();
    _controlsTimer?.cancel();
    _log('youtube_controls=unlocked');
    setState(() {
      _youtubeControlsUnlocked = true;
      _showControls = true;
    });
  }

  void _lockYoutubeControls({required String reason}) {
    _log('youtube_controls=locked reason=$reason');
    setState(() {
      _youtubeControlsUnlocked = false;
      _showControls = true;
    });
    _playerFocusNode.requestFocus();
    _resetControlsTimer();
  }

  void _log(String message) =>
      LogService.instance.log('[WTT_WEB_PLAYER] $message');

  void _runBridgeCommand(String name, Future<void> command) {
    unawaited(
      command.catchError((Object error) {
        _log('$name failed: $error');
      }),
    );
  }

  void _ensureAudible() {
    if (_isMuted) return;
    _runBridgeCommand('unMute', _bridge.unMute());
    _runBridgeCommand('setVolume', _bridge.setVolume(100));
  }

  void _cancelLoadingTimers() {
    _loadingTimeoutTimer?.cancel();
    _initialPauseGraceTimer?.cancel();
  }

  void _startLoadingTimers() {
    _cancelLoadingTimers();
    final gen = _loadGen;
    _initialPauseGraceTimer = Timer(_initialPauseGrace, () {});
    _loadingTimeoutTimer = Timer(_loadingTimeout, () {
      if (mounted &&
          gen == _loadGen &&
          (_isLoading || _isBuffering) &&
          !_isPlaying) {
        _log('loading_timeout (8s) -> showing play button');
        setState(() {
          if (_isLoading) _phase = _PlaybackPhase.idle;
          _isBuffering = false;
        });
      }
    });
  }

  void _loadCurrentVideo() {
    final videoId = widget.youtubeId;
    if (videoId == null || videoId.isEmpty) {
      _cancelLoadingTimers();
      _phase = _PlaybackPhase.idle;
      _log('load cleared (empty youtubeId)');
      _runBridgeCommand('pauseVideo', _bridge.pauseVideo());
      return;
    }
    final clampedOffset = widget.offsetSeconds < 0 ? 0 : widget.offsetSeconds;
    _streamPosition = Duration(seconds: clampedOffset);
    _log(
      'load match=${widget.matchId} yt=$videoId offset=${clampedOffset}s '
      'dur=${widget.matchDurationSeconds}s autoPlay=${widget.autoPlay}',
    );
    if (widget.autoPlay) {
      _phase = _PlaybackPhase.loadingInitial;
      _startLoadingTimers();
      _ensureAudible();
      _runBridgeCommand(
        'loadVideoById',
        _bridge.loadVideoById(
          videoId: videoId,
          startSeconds: clampedOffset.toDouble(),
        ),
      );
    } else {
      _cancelLoadingTimers();
      _phase = _PlaybackPhase.idle;
      _runBridgeCommand(
        'cueVideoById',
        _bridge.cueVideoById(
          videoId: videoId,
          startSeconds: clampedOffset.toDouble(),
        ),
      );
    }
  }

  void _onPlayerStateChanged(PlayerState state) {
    if (!mounted) return;
    if (_phase == _PlaybackPhase.loadingInitial) {
      _phase = _PlaybackPhase.loading;
    }
    _log('state=${state.name} isLoading=$_isLoading isPlaying=$_isPlaying');
    if (state == PlayerState.playing) {
      _cancelLoadingTimers();
      setState(() {
        _phase = _PlaybackPhase.playing;
        _isBuffering = false;
        _playerError = YoutubeError.none;
      });
      _ensureAudible();
      _resetControlsTimer();
      return;
    }
    if (state == PlayerState.buffering) {
      _controlsTimer?.cancel();
      setState(() {
        _isBuffering = true;
        _showControls = true;
      });
      return;
    }
    if (state == PlayerState.ended) {
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      setState(() {
        _phase = _PlaybackPhase.ended;
        _isBuffering = false;
        _showControls = true;
      });
      return;
    }
    if (_isLoading) {
      if (state == PlayerState.cued) {
        _log('ignoring transient cued during initial load');
        return;
      }
      if (state == PlayerState.paused && _inInitialPauseGrace) {
        _log('ignoring transient paused during initial load');
        return;
      }
    }
    if (state == PlayerState.paused || state == PlayerState.cued) {
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      });
      return;
    }
    if (state == PlayerState.unStarted && !_isLoading) {
      _controlsTimer?.cancel();
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      });
    }
  }

  void _onPositionChanged(Duration position) {
    if (!mounted || !_hasVideo || _isDraggingProgress) return;
    if (_phase == _PlaybackPhase.loadingInitial) return;
    final clamped = position < Duration.zero ? Duration.zero : position;
    final offset = Duration(
      seconds: widget.offsetSeconds < 0 ? 0 : widget.offsetSeconds,
    );
    final startedAdvancing =
        _phase == _PlaybackPhase.loading &&
        _pendingSeekPosition == null &&
        clamped > _streamPosition &&
        clamped > offset &&
        (clamped - offset) <= const Duration(seconds: 15);
    if (startedAdvancing) {
      _cancelLoadingTimers();
      setState(() {
        _streamPosition = clamped;
        _phase = _PlaybackPhase.playing;
        _isBuffering = false;
        _playerError = YoutubeError.none;
      });
      _ensureAudible();
      _resetControlsTimer();
      return;
    }
    if (_pendingSeekPosition != null) return;
    if (clamped != _streamPosition &&
        !(_isLoading &&
            (clamped - offset).abs() > const Duration(seconds: 15))) {
      setState(() => _streamPosition = clamped);
    }
  }

  void _onDurationChanged(Duration duration) {
    if (!mounted || !_hasVideo || duration <= Duration.zero) return;
    if (widget.isLive && !_hasMatchDuration && duration < _streamDuration) {
      return;
    }
    if (duration != _streamDuration) {
      setState(() => _streamDuration = duration);
    }
  }

  void _onErrorChanged(YoutubeError error) {
    if (!mounted || error == _playerError) return;
    if (error != YoutubeError.none) {
      _log('error=${error.name}');
      _cancelLoadingTimers();
    }
    setState(() {
      _playerError = error;
      if (error != YoutubeError.none) {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      }
    });
  }

  void _onQualityChanged(String? quality) {
    if (!mounted || quality == _playbackQuality) return;
    _log('quality=${quality ?? 'auto'}');
    final shouldAutoLock =
        _youtubeControlsUnlocked && isHighDefYoutubeQuality(quality);
    if (shouldAutoLock) {
      _log('youtube_controls=locked reason=hd_selected');
    }
    setState(() {
      _playbackQuality = quality;
      if (shouldAutoLock) {
        _youtubeControlsUnlocked = false;
        _showControls = true;
      }
    });
    if (shouldAutoLock) {
      _playerFocusNode.requestFocus();
      _resetControlsTimer();
    }
  }

  void _resetControlsTimer() {
    _controlsTimer?.cancel();
    if (_youtubeControlsUnlocked ||
        !_isPlaying ||
        _isBuffering ||
        _isDraggingProgress ||
        _playerError != YoutubeError.none) {
      return;
    }
    _controlsTimer = Timer(_autoHideDelay, () {
      if (mounted &&
          !_youtubeControlsUnlocked &&
          _isPlaying &&
          !_isBuffering &&
          !_isDraggingProgress) {
        setState(() => _showControls = false);
      }
    });
  }

  void _revealControls() {
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _resetControlsTimer();
  }

  void _togglePlayPause() {
    _cancelPendingSingleClick();
    _revealControls();
    if (_playerError != YoutubeError.none) return;
    if (_isEnded) {
      _commitSeekTo(_hasMatchDuration ? _matchOffset : Duration.zero);
      _cancelLoadingTimers();
      _log('user_replay');
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
      setState(() => _phase = _PlaybackPhase.playing);
      _resetControlsTimer();
      return;
    }
    if (_isPlaying) {
      _cancelLoadingTimers();
      _log('user_pause');
      _runBridgeCommand('pauseVideo', _bridge.pauseVideo());
      setState(() {
        _phase = _PlaybackPhase.idle;
        _showControls = true;
      });
      _controlsTimer?.cancel();
    } else {
      _cancelLoadingTimers();
      _log('user_play');
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
      setState(() => _phase = _PlaybackPhase.playing);
      _resetControlsTimer();
    }
  }

  void _toggleMute() {
    _cancelPendingSingleClick();
    _revealControls();
    final nextMuted = !_isMuted;
    setState(() => _isMuted = nextMuted);
    if (nextMuted) {
      _runBridgeCommand('mute', _bridge.mute());
    } else {
      _ensureAudible();
    }
  }

  void _handleBodyTap() {
    _playerFocusNode.requestFocus();
    if (_inDoubleClickWindow) {
      _cancelPendingSingleClick();
      // Trigger fullscreen synchronously to preserve browser user activation.
      widget.onDoubleTap();
      return;
    }
    _singleClickTimer?.cancel();
    if (!_showControls) {
      _singleClickTimer = Timer(_doubleClickThreshold, () {});
      _revealControls();
      return;
    }
    final gen = _loadGen;
    _singleClickTimer = Timer(_doubleClickThreshold, () {
      if (mounted && gen == _loadGen) _togglePlayPause();
    });
  }

  void _handleSeekPreview(Duration target) {
    _cancelPendingSingleClick();
    _controlsTimer?.cancel();
    setState(() {
      _isDraggingProgress = true;
      _showControls = true;
      _pendingSeekPosition = target;
    });
  }

  void _cancelSeekDrag() {
    _cancelPendingSingleClick();
    setState(() {
      _isDraggingProgress = false;
      _pendingSeekPosition = null;
    });
    _resetControlsTimer();
  }

  void _commitSeekTo(Duration seekTarget) {
    _cancelPendingSingleClick();
    _log('seek to=${seekTarget.inSeconds}s');
    _runBridgeCommand(
      'seekTo',
      _bridge.seekTo(
        seconds: seekTarget.inMilliseconds / 1000.0,
        allowSeekAhead: true,
      ),
    );
    widget.onSeek?.call(seekTarget);
    setState(() {
      _streamPosition = seekTarget;
      _pendingSeekPosition = seekTarget;
      _isDraggingProgress = false;
    });
    _seekCommitTimer?.cancel();
    _seekCommitTimer = Timer(_seekHoldDelay, () {
      if (mounted && !_isDraggingProgress) {
        setState(() => _pendingSeekPosition = null);
      }
    });
    _resetControlsTimer();
  }

  void _seekRelative(Duration delta) {
    final total = _effectiveDuration;
    if (total <= Duration.zero) return;
    final currentStreamPos = _pendingSeekPosition ?? _streamPosition;
    final minPos = _hasMatchDuration ? _matchOffset : Duration.zero;
    final maxPos = minPos + total;
    var target = currentStreamPos + delta;
    if (target < minPos) target = minPos;
    if (target > maxPos) target = maxPos;
    _revealControls();
    _commitSeekTo(target);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !_hasVideo) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.keyK) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekRelative(_keyboardSeekStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-_keyboardSeekStep);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _describeYoutubeError(YoutubeError error) {
    switch (error) {
      case YoutubeError.videoNotFound:
        return 'Video unavailable or removed on YouTube.';
      case YoutubeError.notEmbeddable:
      case YoutubeError.sameAsNotEmbeddable:
        return 'YouTube disabled embedded playback for this video.';
      case YoutubeError.cannotFindVideo:
        return 'Could not load this video in the web player.';
      case YoutubeError.html5Error:
        return 'HTML5 player error while playing this stream.';
      case YoutubeError.invalidParam:
        return 'Invalid YouTube video ID.';
      case YoutubeError.none:
      case YoutubeError.unknown:
        return 'Playback failed in the YouTube web player.';
    }
  }

  Widget _buildThumbnail() {
    return Container(
      color: Colors.black,
      child: widget.imageUrl.isNotEmpty
          ? Image.network(
              widget.imageUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const ColoredBox(color: Colors.black),
            )
          : const ColoredBox(color: Colors.black),
    );
  }

  Widget _buildIconPillButton({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
    required bool isCompact,
  }) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        shape: BoxShape.circle,
      ),
      child: IconButton(
        key: key,
        tooltip: tooltip,
        onPressed: onPressed,
        constraints: BoxConstraints(
          minWidth: isCompact ? 36 : 42,
          minHeight: isCompact ? 36 : 42,
        ),
        padding: EdgeInsets.all(isCompact ? 6 : 8),
        icon: Icon(icon, color: Colors.white, size: isCompact ? 20 : 24),
      ),
    );
  }

  Widget _buildBottomControls(bool isCompact, bool inFullscreen) {
    final streamPos = _pendingSeekPosition ?? _streamPosition;
    final totalDuration = _effectiveDuration;
    final rawElapsed = _hasMatchDuration
        ? (streamPos - _matchOffset)
        : streamPos;
    final displayPosition = rawElapsed < Duration.zero
        ? Duration.zero
        : (totalDuration > Duration.zero && rawElapsed > totalDuration
              ? totalDuration
              : rawElapsed);
    final playIcon = _isEnded
        ? Icons.replay_rounded
        : (_isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded);
    final playTooltip = _isEnded ? 'Replay' : (_isPlaying ? 'Pause' : 'Play');

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Absorb taps on gaps between controls so they do not toggle playback.
        onTap: () {},
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              stops: const [0.0, 0.55, 1.0],
              colors: [
                Colors.black.withValues(alpha: 0.92),
                Colors.black.withValues(alpha: 0.55),
                Colors.transparent,
              ],
            ),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 8 : 24,
            vertical: isCompact ? 6 : 16,
          ),
          child: Row(
            children: [
              _buildIconPillButton(
                key: const Key('web_play_pause_button'),
                tooltip: playTooltip,
                icon: playIcon,
                onPressed: _togglePlayPause,
                isCompact: isCompact,
              ),
              SizedBox(width: isCompact ? 4 : 8),
              _buildIconPillButton(
                key: const Key('web_mute_button'),
                tooltip: _isMuted ? 'Unmute' : 'Mute',
                icon: _isMuted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                onPressed: _toggleMute,
                isCompact: isCompact,
              ),
              SizedBox(width: isCompact ? 6 : 10),
              Expanded(
                child: WebMatchProgressBar(
                  displayPosition: displayPosition,
                  totalDuration: totalDuration,
                  matchOffset: _matchOffset,
                  showLiveBadge: widget.isLive && !_hasMatchDuration,
                  isCompact: isCompact,
                  isDragging: _isDraggingProgress,
                  onSeekPreview: _handleSeekPreview,
                  onSeekCommit: _commitSeekTo,
                  onSeekCancel: _cancelSeekDrag,
                ),
              ),
              SizedBox(width: isCompact ? 6 : 10),
              _buildIconPillButton(
                key: const Key('web_fullscreen_button'),
                tooltip: inFullscreen ? 'Exit fullscreen' : 'Enter fullscreen',
                icon: inFullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                onPressed: () {
                  _cancelPendingSingleClick();
                  _revealControls();
                  widget.onDoubleTap();
                },
                isCompact: isCompact,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCenterControl() {
    final showSpinner =
        (_isLoading || _isBuffering) && _playerError == YoutubeError.none;
    return Center(
      child: showSpinner
          ? const CircularProgressIndicator(
              key: Key('web_buffering_indicator'),
              color: Color(0xFF0D7FF2),
            )
          : Semantics(
              button: true,
              label: _isEnded ? 'Replay' : 'Play',
              child: Material(
                color: Colors.black.withValues(alpha: 0.65),
                shape: const CircleBorder(
                  side: BorderSide(color: Colors.white24),
                ),
                child: InkWell(
                  key: const Key('web_center_play_button'),
                  customBorder: const CircleBorder(),
                  onTap: _togglePlayPause,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Icon(
                      _isEnded
                          ? Icons.replay_rounded
                          : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 44,
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final inFullscreen = widget.isFullscreen || widget.isBrowserFullscreen;
    final qualityLabel = formatYoutubeQuality(_playbackQuality);
    final errorMessage =
        '${_describeYoutubeError(_playerError)} (${_playerError.name})';
    final showSpinner =
        (_isLoading || _isBuffering) && _playerError == YoutubeError.none;

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 600;
          final showCenterPlay =
              !isCompact &&
              !showSpinner &&
              (!_isPlaying || _isEnded) &&
              _playerError == YoutubeError.none;
          return Focus(
            focusNode: _playerFocusNode,
            onKeyEvent: _handleKeyEvent,
            child: MouseRegion(
              cursor:
                  (!_youtubeControlsUnlocked && !_showControls && _isPlaying)
                  ? SystemMouseCursors.none
                  : SystemMouseCursors.basic,
              onEnter: (_) =>
                  _youtubeControlsUnlocked ? null : _revealControls(),
              onHover: (_) =>
                  _youtubeControlsUnlocked ? null : _revealControls(),
              onExit: (_) =>
                  _youtubeControlsUnlocked ? null : _resetControlsTimer(),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Keep the iframe mounted across youtubeId changes to avoid
                  // re-registering the same platform view factory on a reused controller.
                  _bridge.buildPlayer(context),
                  if (!_hasVideo)
                    Positioned.fill(
                      child: PointerInterceptor(child: _buildThumbnail()),
                    )
                  else if (_youtubeControlsUnlocked) ...[
                    if (_playerError != YoutubeError.none)
                      WebPlayerErrorBanner(
                        message: errorMessage,
                        onRetry: _retryCurrentVideo,
                        wrapPointerInterceptor: true,
                      ),
                    if (inFullscreen)
                      WebBackButton(
                        isCompact: isCompact,
                        onTap: () => (widget.onBack ?? widget.onDoubleTap)(),
                        wrapPointerInterceptor: true,
                      ),
                    WebYoutubeUnlockBanner(
                      isCompact: isCompact,
                      qualityLabel: qualityLabel,
                      hasBackButton: inFullscreen,
                      onDone: () => _lockYoutubeControls(reason: 'done'),
                    ),
                  ] else
                    Positioned.fill(
                      child: PointerInterceptor(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _handleBodyTap,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              IgnorePointer(
                                ignoring: !_showControls,
                                child: ExcludeSemantics(
                                  excluding: !_showControls,
                                  child: AnimatedOpacity(
                                    opacity: _showControls ? 1.0 : 0.0,
                                    duration: const Duration(milliseconds: 180),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (inFullscreen)
                                          WebBackButton(
                                            isCompact: isCompact,
                                            onTap: () {
                                              _cancelPendingSingleClick();
                                              _revealControls();
                                              (widget.onBack ??
                                                  widget.onDoubleTap)();
                                            },
                                          ),
                                        WebQualityPill(
                                          isCompact: isCompact,
                                          qualityLabel: qualityLabel,
                                          onTap: _unlockYoutubeControls,
                                        ),
                                        if (showSpinner || showCenterPlay)
                                          _buildCenterControl(),
                                        _buildBottomControls(
                                          isCompact,
                                          inFullscreen,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              // Render above bottom controls so compact viewports
                              // never swallow taps intended for Retry.
                              if (_playerError != YoutubeError.none)
                                WebPlayerErrorBanner(
                                  message: errorMessage,
                                  onRetry: _retryCurrentVideo,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (widget.resizingNotifier != null)
                    ValueListenableBuilder<bool>(
                      valueListenable: widget.resizingNotifier!,
                      builder: (context, isResizing, _) {
                        if (isResizing) return _buildThumbnail();
                        return const SizedBox.shrink();
                      },
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
