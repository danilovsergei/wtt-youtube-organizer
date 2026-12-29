import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../services/log_service.dart';
import '../services/playback_progress_service.dart';
import '../widgets/youtube_quality_sheet.dart';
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
  bool useIframePlayer = false,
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
  final ValueChanged<bool>? onPlaybackActiveChanged;
  final ValueChanged<String>? onPreferredQualityChanged;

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
    this.onPlaybackActiveChanged,
    this.onPreferredQualityChanged,
  });

  @override
  State<WebVideoPlayerWidget> createState() => _WebVideoPlayerState();
}

enum _PlaybackPhase { idle, loadingInitial, loading, playing, ended }

class _WebVideoPlayerState extends State<WebVideoPlayerWidget>
    with WidgetsBindingObserver {
  static const Duration _autoHideDelay = Duration(seconds: 3);
  static const Duration _seekHoldDelay = Duration(milliseconds: 500);
  static const Duration _doubleClickThreshold = Duration(milliseconds: 300);
  static const Duration _keyboardSeekStep = Duration(seconds: 10);
  static const Duration _loadingTimeout = Duration(seconds: 15);
  static const Duration _initialPauseGrace = Duration(milliseconds: 2500);
  static const Duration _progressSaveInterval = Duration(seconds: 5);

  late final WebYoutubeBridge _bridge;
  final WebAdPlaybackTracker _adTracker = WebAdPlaybackTracker();
  final FocusNode _playerFocusNode = FocusNode(debugLabel: 'web_video_player');
  final List<StreamSubscription<Object?>> _subs = [];
  static const Duration _bufferingRevealDelay = Duration(milliseconds: 700);
  Timer? _controlsTimer;
  Timer? _bufferingRevealTimer;
  Timer? _seekCommitTimer;
  Timer? _singleClickTimer;
  Timer? _loadingTimeoutTimer;
  Timer? _initialPauseGraceTimer;
  Timer? _progressSaveTimer;

  _PlaybackPhase _phase = _PlaybackPhase.idle;
  bool _isBuffering = false;
  bool _isMuted = false;
  bool _showControls = true;
  bool _hideControlsOnPlay = false;
  bool _isDraggingProgress = false;
  bool _youtubeControlsUnlocked = false;
  bool _pauseAfterControlsReload = false;
  bool _temporarilyMutedForPauseReload = false;
  bool _hasPlaybackStarted = false;
  bool _lastTapRevealedControls = false;
  Offset? _lastPointerDownPosition;
  Offset? _lastRevealTapPosition;
  bool _lastReportedPlaybackActive = false;
  bool _isBackgrounded = false;
  YoutubeError _playerError = YoutubeError.none;
  int? _rawErrorCode;
  PlayerState? _lastPlayerState;
  int _retryCount = 0;
  String? _statusHint;
  String? _playbackQuality;
  List<String> _availableQualities = const [];
  String _preferredQuality = 'best';
  int _loadGen = 0;

  DirectYoutubeControlBridge? get _directBridge =>
      _bridge is DirectYoutubeControlBridge ? _bridge : null;
  String? _lastSavedMatchId;
  int? _lastSavedPositionSeconds;

  Duration _loadStartPosition = Duration.zero;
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
    WidgetsBinding.instance.addObserver(this);
    _bridge = widget.createBridge?.call() ?? YoutubeIframeBridge();
    final direct = _directBridge;
    if (direct != null) {
      _availableQualities = direct.availableQualities;
      _preferredQuality = direct.preferredQuality;
      _subs.addAll([
        direct.availableQualitiesStream.listen(
          (levels) {
            if (!mounted || listEquals(levels, _availableQualities)) return;
            setState(() => _availableQualities = levels);
          },
          onError: (Object error) =>
              _log('availableQualities stream error: $error'),
        ),
        direct.adStateStream.listen(
          _onDirectAdStateChanged,
          onError: (Object error) => _log('adState stream error: $error'),
        ),
      ]);
    }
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
      _bridge.videoIdStream.listen(
        _onVideoIdChanged,
        onError: (Object error) => _log('videoId stream error: $error'),
      ),
      _bridge.errorStream.listen(
        _onErrorChanged,
        onError: (Object error) => _log('error stream error: $error'),
      ),
      _bridge.playbackQualityStream.listen(
        _onQualityChanged,
        onError: (Object error) => _log('quality stream error: $error'),
      ),
      _bridge.rawIframeMessageStream.listen(
        _onRawIframeMessage,
        onError: (Object error) => _log('raw iframe stream error: $error'),
      ),
    ]);
    _loadCurrentVideo();
    if (!kIsWeb && widget.isFullscreen && _hasVideo) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playerFocusNode.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant WebVideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!kIsWeb &&
        !oldWidget.isFullscreen &&
        widget.isFullscreen &&
        _hasVideo) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playerFocusNode.requestFocus();
      });
    }
    final videoChanged =
        oldWidget.matchId != widget.matchId ||
        oldWidget.youtubeId != widget.youtubeId ||
        oldWidget.offsetSeconds != widget.offsetSeconds;
    if (videoChanged) {
      _saveCurrentProgress(sourceWidget: oldWidget);
      _resetAndLoad();
      return;
    }

    if (!oldWidget.autoPlay && widget.autoPlay && _hasVideo && !_isPlaying) {
      if (!kIsWeb && _isBackgrounded) return;
      _pauseAfterControlsReload = false;
      _temporarilyMutedForPauseReload = false;
      _rawErrorCode = null;
      _statusHint = null;
      _phase = _PlaybackPhase.loading;
      _startLoadingTimers();
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
    }
  }

  void _pauseForBackground(String? reason) {
    if (reason != null) _log(reason);
    _pauseAfterControlsReload = false;
    _clearHideControlsOnPlay();
    _restoreTemporaryMuteIfNeeded();
    _cancelLoadingTimers();
    _controlsTimer?.cancel();
    _stopProgressSaveTimer();
    _runBridgeCommand('pauseVideo', _bridge.pauseVideo());
    if (mounted) {
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      });
    } else {
      _phase = _PlaybackPhase.idle;
      _isBuffering = false;
    }
    _notifyPlaybackActive(false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
      if (!kIsWeb && widget.isFullscreen && _hasVideo) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _playerFocusNode.requestFocus();
        });
      }
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _saveCurrentProgress();
    }
    if (!kIsWeb &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _isBackgrounded = true;
      if (_isPlaying || _isLoading) {
        _pauseForBackground(null);
      } else {
        _pauseAfterControlsReload = false;
        _restoreTemporaryMuteIfNeeded();
        _cancelLoadingTimers();
        _controlsTimer?.cancel();
        _stopProgressSaveTimer();
        _notifyPlaybackActive(false);
      }
    }
  }

  void _notifyPlaybackActive(bool active) {
    if (_lastReportedPlaybackActive == active) return;
    _lastReportedPlaybackActive = active;
    widget.onPlaybackActiveChanged?.call(active);
  }

  @override
  void dispose() {
    _saveCurrentProgress();
    _notifyPlaybackActive(false);
    WidgetsBinding.instance.removeObserver(this);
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

  void _clearHideControlsOnPlay() {
    _bufferingRevealTimer?.cancel();
    _bufferingRevealTimer = null;
    _hideControlsOnPlay = false;
  }

  void _cancelAllTimers() {
    _controlsTimer?.cancel();
    _bufferingRevealTimer?.cancel();
    _bufferingRevealTimer = null;
    _seekCommitTimer?.cancel();
    _cancelPendingSingleClick();
    _loadingTimeoutTimer?.cancel();
    _initialPauseGraceTimer?.cancel();
    _stopProgressSaveTimer();
  }

  void _startProgressSaveTimer() {
    if (_progressSaveTimer?.isActive ?? false) return;
    _progressSaveTimer = Timer.periodic(_progressSaveInterval, (_) {
      if (mounted && _isPlaying) {
        _saveCurrentProgress();
      }
    });
  }

  void _stopProgressSaveTimer() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = null;
  }

  void _persistProgress({
    required String matchId,
    required int positionSeconds,
    required int defaultOffsetSeconds,
    int? matchDurationSeconds,
    String? youtubeId,
  }) {
    final deferNotify =
        WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks;
    unawaited(
      PlaybackProgressService.instance
          .saveProgress(
            matchId: matchId,
            positionSeconds: positionSeconds,
            defaultOffsetSeconds: defaultOffsetSeconds,
            matchDurationSeconds: matchDurationSeconds,
            youtubeId: youtubeId,
            notify: !deferNotify,
          )
          .catchError((Object error) {
            _log('saveProgress failed: $error');
          }),
    );
    if (deferNotify) {
      // Defer only sibling ListenableBuilder rebuilds past the active build/dispose frame
      // so same-frame didUpdateWidget -> getResumePositionSync reads the fresh cache.
      scheduleMicrotask(
        PlaybackProgressService.instance.notifyProgressListeners,
      );
    }
  }

  void _saveCurrentProgress({
    WebVideoPlayerWidget? sourceWidget,
    Duration? explicitPosition,
  }) {
    if (_adTracker.isAdDetected &&
        sourceWidget == null &&
        explicitPosition == null) {
      return;
    }
    if (!_hasPlaybackStarted && explicitPosition == null) return;
    if (sourceWidget == null && _isLoading && explicitPosition == null) return;
    final target = sourceWidget ?? widget;
    final mId = target.matchId;
    final ytId = target.youtubeId;
    if (mId == null || mId.isEmpty || ytId == null || ytId.isEmpty) return;
    final defOffset = target.offsetSeconds < 0 ? 0 : target.offsetSeconds;
    final effectivePosition =
        explicitPosition ??
        (_isDraggingProgress
            ? _streamPosition
            : (_pendingSeekPosition ?? _streamPosition));
    final currentPos = effectivePosition.inSeconds;
    if (currentPos < defOffset) return;
    if (explicitPosition == null &&
        mId == _lastSavedMatchId &&
        currentPos == _lastSavedPositionSeconds) {
      return;
    }
    _lastSavedMatchId = mId;
    _lastSavedPositionSeconds = currentPos;
    _persistProgress(
      matchId: mId,
      positionSeconds: currentPos,
      defaultOffsetSeconds: defOffset,
      matchDurationSeconds: target.matchDurationSeconds,
      youtubeId: ytId,
    );
  }

  void _cancelPendingSingleClick() {
    _singleClickTimer?.cancel();
    _lastTapRevealedControls = false;
    _lastRevealTapPosition = null;
  }

  void _resetAndLoad({bool isRetry = false}) {
    _loadGen++;
    _cancelAllTimers();
    _adTracker.reset();
    _phase = _PlaybackPhase.idle;
    _notifyPlaybackActive(false);
    _isBuffering = false;
    _isDraggingProgress = false;
    _youtubeControlsUnlocked = false;
    _pauseAfterControlsReload = false;
    _temporarilyMutedForPauseReload = false;
    _hasPlaybackStarted = false;
    _showControls = true;
    _clearHideControlsOnPlay();
    _lastPointerDownPosition = null;
    _lastRevealTapPosition = null;
    _playerError = YoutubeError.none;
    _rawErrorCode = null;
    _lastPlayerState = null;
    _statusHint = null;
    if (!isRetry) {
      _retryCount = 0;
    }
    _playbackQuality = null;
    _lastSavedMatchId = null;
    _lastSavedPositionSeconds = null;
    _loadStartPosition = Duration.zero;
    _streamPosition = Duration.zero;
    _streamDuration = Duration.zero;
    _pendingSeekPosition = null;
    if (_bridge.showYoutubeControls) {
      _bridge.setShowYoutubeControls(false);
    }
    _loadCurrentVideo();
  }

  void _retryCurrentVideo() {
    _cancelPendingSingleClick();
    _saveCurrentProgress();
    _retryCount++;
    _log(
      'retry attempt=$_retryCount yt=${widget.youtubeId} '
      'match=${widget.matchId} offset=${widget.offsetSeconds}s',
    );
    _resetAndLoad(isRetry: true);
    setState(() {});
  }

  void _onRawIframeMessage(String raw) {
    if (!mounted) return;
    final event = parseWebIframeMessage(
      raw,
      expectedPlayerId: _bridge.playerId,
    );
    if (event == null) return;
    if (event.rawErrorCode != null) {
      if (_rawErrorCode == event.rawErrorCode) return;
      _rawErrorCode = event.rawErrorCode;
      _log(
        'raw_iframe_error code=${event.rawErrorCode} '
        'yt=${widget.youtubeId} match=${widget.matchId}',
      );
      if (_playerError != YoutubeError.none) {
        setState(() {});
      }
      return;
    }
    if (event.autoplayBlocked) {
      if (!_hasVideo || _isPlaying || _playerError != YoutubeError.none) return;
      _pauseAfterControlsReload = false;
      _clearHideControlsOnPlay();
      _restoreTemporaryMuteIfNeeded();
      _log(
        'autoplay_blocked yt=${widget.youtubeId} match=${widget.matchId} '
        '-> waiting for user Play',
      );
      _cancelLoadingTimers();
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
        _statusHint = 'Browser blocked autoplay — click Play to start';
      });
    }
  }

  void _openOnYoutube() {
    final videoId = widget.youtubeId;
    if (videoId == null || videoId.isEmpty) return;
    final uri = buildYoutubeWatchUri(videoId, widget.offsetSeconds);
    _log('open_external_youtube url=$uri');
    unawaited(
      launchUrl(uri, mode: LaunchMode.externalApplication)
          .then((launched) {
            if (!launched) {
              _log(
                'open_external_youtube returned false (popup blocked?) url=$uri',
              );
            }
          })
          .catchError((Object error) {
            _log('open_external_youtube failed: $error');
          }),
    );
  }

  void _restoreTemporaryMuteIfNeeded() {
    if (!_temporarilyMutedForPauseReload) return;
    _temporarilyMutedForPauseReload = false;
    _ensureAudible();
  }

  void _completePausedControlsReload() {
    _pauseAfterControlsReload = false;
    _clearHideControlsOnPlay();
    _cancelLoadingTimers();
    _stopProgressSaveTimer();
    _log('pause_after_controls_reload -> pausing YouTube');
    _runBridgeCommand('pauseVideo', _bridge.pauseVideo());
    setState(() {
      _phase = _PlaybackPhase.idle;
      _isBuffering = false;
      _playerError = YoutubeError.none;
      _rawErrorCode = null;
      _statusHint = null;
      _showControls = true;
    });
  }

  void _reloadForYoutubeControls({required bool showControls}) {
    final videoId = widget.youtubeId;
    if (videoId == null || videoId.isEmpty) return;
    if (_bridge.showYoutubeControls == showControls) return;
    // Always load (not cue) when unlocking YouTube controls so the player
    // renders its active control bar and settings gear even if currently paused;
    // pause immediately after load when the player was not actively playing.
    final wasActive = (_isPlaying || _isLoading) && !_pauseAfterControlsReload;
    final shouldAutoPlay = showControls || wasActive;
    final pauseAfterLoad = showControls && !wasActive;
    final clampedOffset = widget.offsetSeconds < 0 ? 0 : widget.offsetSeconds;
    final rawPos = (_pendingSeekPosition ?? _streamPosition).inSeconds;
    final startSeconds = rawPos >= clampedOffset ? rawPos : clampedOffset;
    _loadGen++;
    _cancelLoadingTimers();
    _stopProgressSaveTimer();
    _pauseAfterControlsReload = pauseAfterLoad;
    _temporarilyMutedForPauseReload = pauseAfterLoad && !_isMuted;
    _adTracker.reset();
    _bridge.setShowYoutubeControls(showControls);
    _loadStartPosition = Duration(seconds: startSeconds);
    _streamPosition = _loadStartPosition;
    _pendingSeekPosition = null;
    _lastPlayerState = null;
    _rawErrorCode = null;
    _playbackQuality = null;
    _isBuffering = false;
    _statusHint = null;
    _log(
      'reload_controls showControls=$showControls yt=$videoId '
      'match=${widget.matchId} pos=${startSeconds}s autoPlay=$shouldAutoPlay '
      'pauseAfterLoad=$pauseAfterLoad',
    );
    if (shouldAutoPlay) {
      _phase = _PlaybackPhase.loadingInitial;
      _startLoadingTimers();
      if (_isMuted || _temporarilyMutedForPauseReload) {
        _runBridgeCommand('mute', _bridge.mute());
      } else {
        _ensureAudible();
      }
      _runBridgeCommand(
        'loadVideoById',
        _bridge.loadVideoById(
          videoId: videoId,
          startSeconds: startSeconds.toDouble(),
        ),
      );
    } else {
      _phase = _PlaybackPhase.idle;
      if (_isMuted) {
        _runBridgeCommand('mute', _bridge.mute());
      }
      _runBridgeCommand(
        'cueVideoById',
        _bridge.cueVideoById(
          videoId: videoId,
          startSeconds: startSeconds.toDouble(),
        ),
      );
    }
  }

  void _unlockYoutubeControls() {
    if (!mounted) return;
    _cancelPendingSingleClick();
    _controlsTimer?.cancel();
    _clearHideControlsOnPlay();
    _log('youtube_controls=unlocked');
    if (_hasVideo && _playerError == YoutubeError.none) {
      _saveCurrentProgress();
      _reloadForYoutubeControls(showControls: true);
    }
    setState(() {
      _youtubeControlsUnlocked = true;
      _showControls = true;
    });
  }

  void _lockYoutubeControls({required String reason}) {
    _log('youtube_controls=locked reason=$reason');
    // Keep errored iframe intact here; Retry resets showYoutubeControls via _resetAndLoad().
    if (_hasVideo && _playerError == YoutubeError.none) {
      _saveCurrentProgress();
      _reloadForYoutubeControls(showControls: false);
    }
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
        _log(
          'loading_timeout (${_loadingTimeout.inSeconds}s) yt=${widget.youtubeId} match=${widget.matchId} '
          'lastState=${_lastPlayerState?.name ?? 'none'} -> showing play button',
        );
        _pauseAfterControlsReload = false;
        _restoreTemporaryMuteIfNeeded();
        setState(() {
          if (_isLoading) _phase = _PlaybackPhase.idle;
          _isBuffering = false;
          _statusHint = _youtubeControlsUnlocked
              ? "Stream didn't start automatically — press Play in YouTube or click Done"
              : "Stream didn't start automatically — click Play or top-right ${formatYoutubeQuality(_playbackQuality)} • HTML5 to check YouTube";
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
    final resumeOffset = PlaybackProgressService.instance.getResumePositionSync(
      matchId: widget.matchId,
      defaultOffsetSeconds: clampedOffset,
      matchDurationSeconds: widget.matchDurationSeconds,
      youtubeId: videoId,
    );
    _loadStartPosition = Duration(seconds: resumeOffset);
    _streamPosition = _loadStartPosition;
    _lastSavedMatchId = widget.matchId;
    _lastSavedPositionSeconds = resumeOffset;
    _log(
      'load match=${widget.matchId} yt=$videoId offset=${clampedOffset}s '
      'resume=${resumeOffset}s dur=${widget.matchDurationSeconds}s '
      'autoPlay=${widget.autoPlay}',
    );
    final shouldAutoPlay = widget.autoPlay && (kIsWeb || !_isBackgrounded);
    if (shouldAutoPlay) {
      _phase = _PlaybackPhase.loadingInitial;
      _startLoadingTimers();
      if (_isMuted) {
        _runBridgeCommand('mute', _bridge.mute());
      } else {
        _ensureAudible();
      }
      _runBridgeCommand(
        'loadVideoById',
        _bridge.loadVideoById(
          videoId: videoId,
          startSeconds: resumeOffset.toDouble(),
        ),
      );
    } else {
      _cancelLoadingTimers();
      _phase = _PlaybackPhase.idle;
      if (_isMuted) {
        _runBridgeCommand('mute', _bridge.mute());
      }
      _runBridgeCommand(
        'cueVideoById',
        _bridge.cueVideoById(
          videoId: videoId,
          startSeconds: resumeOffset.toDouble(),
        ),
      );
    }
  }

  void _applyAdPassThroughState(bool wasAdDetected, bool passThroughChanged) {
    if (_adTracker.isAdDetected) {
      _stopProgressSaveTimer();
      _controlsTimer?.cancel();
    } else if (wasAdDetected && _isPlaying) {
      _startProgressSaveTimer();
      _resetControlsTimer();
    }
    if (passThroughChanged) {
      _log(
        'ad_passthrough=${_adTracker.isPassThroughActive ? 'active' : 'inactive'}',
      );
      setState(() {});
    }
  }

  void _handleAdSignal({
    String? activeVideoId,
    Duration? reportedDuration,
    Duration? reportedPosition,
  }) {
    final wasAdDetected = _adTracker.isAdDetected;
    final passThroughChanged = _adTracker.update(
      expectedVideoId: widget.youtubeId,
      matchOffsetSeconds: widget.offsetSeconds,
      matchDurationSeconds: widget.matchDurationSeconds,
      isPlaying: _isPlaying,
      activeVideoId: activeVideoId,
      reportedDuration: reportedDuration,
      reportedPosition: reportedPosition,
    );
    _applyAdPassThroughState(wasAdDetected, passThroughChanged);
  }

  void _onDirectAdStateChanged(bool isAd) {
    if (!mounted || !_hasVideo) return;
    final wasAdDetected = _adTracker.isAdDetected;
    final passThroughChanged = _adTracker.setDirectAdState(isAd);
    _applyAdPassThroughState(wasAdDetected, passThroughChanged);
  }

  void _handleQualityPillTap() {
    final direct = _directBridge;
    if (direct == null) {
      _unlockYoutubeControls();
      return;
    }
    _cancelPendingSingleClick();
    _controlsTimer?.cancel();
    unawaited(
      showYoutubeQualitySheet(
            context,
            currentQualityLabel: formatYoutubeQuality(_playbackQuality),
            preferredQuality: _preferredQuality,
            availableQualities: _availableQualities,
            onSelectQuality: (quality) {
              if (!mounted) return;
              setState(() => _preferredQuality = quality);
              widget.onPreferredQualityChanged?.call(quality);
              _runBridgeCommand(
                'setPreferredQuality',
                direct.setPreferredQuality(quality),
              );
            },
            onOpenYoutubeControls: _unlockYoutubeControls,
          )
          .then((_) {
            if (!mounted) return;
            if (!_adTracker.isPassThroughActive && !_youtubeControlsUnlocked) {
              _playerFocusNode.requestFocus();
              _resetControlsTimer();
            }
          })
          .catchError((Object error) {
            _log('quality sheet error: $error');
          }),
    );
  }

  void _onVideoIdChanged(String videoId) {
    if (!mounted || !_hasVideo) return;
    _handleAdSignal(activeVideoId: videoId);
  }

  void _dismissAdPassThrough() {
    _adTracker.dismissPassThrough();
    _log('ad_passthrough=dismissed');
    _clearHideControlsOnPlay();
    setState(() => _showControls = true);
    _playerFocusNode.requestFocus();
    _resetControlsTimer();
  }

  void _onPlayerStateChanged(PlayerState state) {
    if (!mounted) return;
    if (_phase == _PlaybackPhase.loadingInitial) {
      _phase = _PlaybackPhase.loading;
    }
    _lastPlayerState = state;
    _log('state=${state.name} isLoading=$_isLoading isPlaying=$_isPlaying');
    if (state == PlayerState.playing) {
      if (!kIsWeb && _isBackgrounded) {
        _pauseForBackground('ignoring late playing while backgrounded');
        return;
      }
      if (_pauseAfterControlsReload) {
        _completePausedControlsReload();
        return;
      }
      _temporarilyMutedForPauseReload = false;
      _cancelLoadingTimers();
      _hasPlaybackStarted = true;
      final hideAfterPlay = _hideControlsOnPlay;
      _clearHideControlsOnPlay();
      setState(() {
        _phase = _PlaybackPhase.playing;
        _isBuffering = false;
        _playerError = YoutubeError.none;
        _rawErrorCode = null;
        _statusHint = null;
        if (hideAfterPlay) {
          _showControls = false;
        }
      });
      _notifyPlaybackActive(true);
      _ensureAudible();
      _handleAdSignal();
      if (!_adTracker.isAdDetected) {
        _startProgressSaveTimer();
        if (hideAfterPlay) {
          _controlsTimer?.cancel();
        } else {
          _resetControlsTimer();
        }
      }
      return;
    }
    if (state == PlayerState.buffering) {
      _controlsTimer?.cancel();
      if (_hideControlsOnPlay && !(_bufferingRevealTimer?.isActive ?? false)) {
        _bufferingRevealTimer = Timer(_bufferingRevealDelay, () {
          if (mounted && _isBuffering && _hideControlsOnPlay) {
            _clearHideControlsOnPlay();
            setState(() => _showControls = true);
          }
        });
      }
      setState(() {
        _isBuffering = true;
        // Avoid popping the overlay (and Pause button) back on screen during
        // the brief buffering YouTube emits right after Play/Replay.
        if (!_hideControlsOnPlay) {
          _showControls = true;
        }
      });
      return;
    }
    if (state == PlayerState.ended) {
      if (_adTracker.isAdDetected) {
        _log('ignoring ended during ad playback');
        return;
      }
      _pauseAfterControlsReload = false;
      _restoreTemporaryMuteIfNeeded();
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      _stopProgressSaveTimer();
      _clearHideControlsOnPlay();
      setState(() {
        _phase = _PlaybackPhase.ended;
        _isBuffering = false;
        _showControls = true;
      });
      _notifyPlaybackActive(false);
      _saveCurrentProgress();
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
      _pauseAfterControlsReload = false;
      _restoreTemporaryMuteIfNeeded();
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      _stopProgressSaveTimer();
      _clearHideControlsOnPlay();
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      });
      _notifyPlaybackActive(false);
      _handleAdSignal();
      _saveCurrentProgress();
      return;
    }
    if (state == PlayerState.unStarted && !_isLoading) {
      _controlsTimer?.cancel();
      _stopProgressSaveTimer();
      _clearHideControlsOnPlay();
      setState(() {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _showControls = true;
      });
      _notifyPlaybackActive(false);
    }
  }

  void _onPositionChanged(Duration position) {
    if (!mounted || !_hasVideo || _isDraggingProgress) return;
    if (_phase == _PlaybackPhase.loadingInitial) return;
    final clamped = position < Duration.zero ? Duration.zero : position;
    if (_isPlaying || _adTracker.isAdDetected) {
      _handleAdSignal(reportedPosition: clamped);
    }
    if (_adTracker.isAdDetected) return;
    final startedAdvancing =
        _phase == _PlaybackPhase.loading &&
        _pendingSeekPosition == null &&
        clamped > _streamPosition &&
        clamped > _loadStartPosition &&
        (clamped - _loadStartPosition) <= const Duration(seconds: 15);
    if (startedAdvancing) {
      if (!kIsWeb && _isBackgrounded) {
        _pauseForBackground('ignoring position advance while backgrounded');
        return;
      }
      if (_pauseAfterControlsReload) {
        _completePausedControlsReload();
        return;
      }
      _cancelLoadingTimers();
      _hasPlaybackStarted = true;
      _startProgressSaveTimer();
      final hideAfterPlay = _hideControlsOnPlay;
      _clearHideControlsOnPlay();
      setState(() {
        _streamPosition = clamped;
        _phase = _PlaybackPhase.playing;
        _isBuffering = false;
        _playerError = YoutubeError.none;
        _rawErrorCode = null;
        _statusHint = null;
        if (hideAfterPlay) {
          _showControls = false;
        }
      });
      _notifyPlaybackActive(true);
      _ensureAudible();
      if (hideAfterPlay) {
        _controlsTimer?.cancel();
      } else {
        _resetControlsTimer();
      }
      return;
    }
    if (_pendingSeekPosition != null) return;
    if (clamped != _streamPosition &&
        !(_isLoading &&
            (clamped - _loadStartPosition).abs() >
                const Duration(seconds: 15))) {
      setState(() => _streamPosition = clamped);
    }
  }

  void _onDurationChanged(Duration duration) {
    if (!mounted || !_hasVideo || duration <= Duration.zero) return;
    _handleAdSignal(reportedDuration: duration);
    if (_adTracker.isAdDetected) return;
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
      _pauseAfterControlsReload = false;
      _clearHideControlsOnPlay();
      _restoreTemporaryMuteIfNeeded();
      final code = describeWebYoutubeError(error, rawCode: _rawErrorCode).code;
      _log(
        'error=${error.name} code=${code ?? 'unknown'} '
        'yt=${widget.youtubeId} match=${widget.matchId} '
        'offset=${widget.offsetSeconds}s '
        'lastState=${_lastPlayerState?.name ?? 'none'} attempt=$_retryCount',
      );
      _cancelLoadingTimers();
      _stopProgressSaveTimer();
    }
    setState(() {
      _playerError = error;
      if (error != YoutubeError.none) {
        _phase = _PlaybackPhase.idle;
        _isBuffering = false;
        _statusHint = null;
        _showControls = true;
      }
    });
    if (error != YoutubeError.none) {
      _notifyPlaybackActive(false);
      _saveCurrentProgress();
    }
  }

  void _onQualityChanged(String? quality) {
    if (!mounted || quality == _playbackQuality) return;
    _log('quality=${quality ?? 'auto'}');
    setState(() {
      _playbackQuality = quality;
    });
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
    _clearHideControlsOnPlay();
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _resetControlsTimer();
  }

  void _togglePlayPause() {
    _cancelPendingSingleClick();
    if (_playerError != YoutubeError.none) {
      _revealControls();
      return;
    }
    if (_isEnded) {
      _commitSeekTo(_hasMatchDuration ? _matchOffset : Duration.zero);
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      _log('user_replay');
      _hasPlaybackStarted = true;
      _hideControlsOnPlay = true;
      _startProgressSaveTimer();
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
      setState(() {
        _phase = _PlaybackPhase.playing;
        _statusHint = null;
        _showControls = false;
      });
      _notifyPlaybackActive(true);
      return;
    }
    if (_isPlaying) {
      _cancelLoadingTimers();
      _log('user_pause');
      _clearHideControlsOnPlay();
      _stopProgressSaveTimer();
      _saveCurrentProgress();
      _runBridgeCommand('pauseVideo', _bridge.pauseVideo());
      setState(() {
        _phase = _PlaybackPhase.idle;
        _showControls = true;
      });
      _notifyPlaybackActive(false);
      _controlsTimer?.cancel();
    } else {
      _pauseAfterControlsReload = false;
      _temporarilyMutedForPauseReload = false;
      _cancelLoadingTimers();
      _controlsTimer?.cancel();
      _log('user_play');
      _hasPlaybackStarted = true;
      _hideControlsOnPlay = true;
      _startProgressSaveTimer();
      _ensureAudible();
      _runBridgeCommand('playVideo', _bridge.playVideo());
      setState(() {
        _phase = _PlaybackPhase.playing;
        _statusHint = null;
        _showControls = false;
      });
      _notifyPlaybackActive(true);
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
    final tapPosition = _lastPointerDownPosition;
    _lastPointerDownPosition = null;
    if (_inDoubleClickWindow) {
      _cancelPendingSingleClick();
      // Trigger fullscreen synchronously to preserve browser user activation.
      widget.onDoubleTap();
      return;
    }
    _cancelPendingSingleClick();
    if (!_showControls) {
      _lastTapRevealedControls = true;
      _lastRevealTapPosition = tapPosition;
      _singleClickTimer = Timer(_doubleClickThreshold, () {
        _lastTapRevealedControls = false;
        _lastRevealTapPosition = null;
      });
      _revealControls();
      return;
    }
    final gen = _loadGen;
    _singleClickTimer = Timer(_doubleClickThreshold, () {
      _lastTapRevealedControls = false;
      _lastRevealTapPosition = null;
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
    _hasPlaybackStarted = true;
    _saveCurrentProgress(explicitPosition: seekTarget);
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
    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonSelect ||
        key == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (_adTracker.isAdDetected) return KeyEventResult.ignored;
      _seekRelative(_keyboardSeekStep);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (_adTracker.isAdDetected) return KeyEventResult.ignored;
      _seekRelative(-_keyboardSeekStep);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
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

  void _handleCenterPlayButtonTap() {
    _playerFocusNode.requestFocus();
    final tapPosition = _lastPointerDownPosition;
    _lastPointerDownPosition = null;
    final isNearRevealTap =
        _lastRevealTapPosition != null &&
        tapPosition != null &&
        (tapPosition - _lastRevealTapPosition!).distance <= kDoubleTapSlop;
    if (_inDoubleClickWindow && _lastTapRevealedControls && isNearRevealTap) {
      _cancelPendingSingleClick();
      widget.onDoubleTap();
      return;
    }
    _togglePlayPause();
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

    return WebBottomControlsBar(
      isCompact: isCompact,
      isMuted: _isMuted,
      inFullscreen: inFullscreen,
      progressBar: WebMatchProgressBar(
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
      onToggleMute: _toggleMute,
      onToggleFullscreen: () {
        _cancelPendingSingleClick();
        _revealControls();
        widget.onDoubleTap();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final inFullscreen = widget.isFullscreen || widget.isBrowserFullscreen;
    final qualityLabel = formatYoutubeQuality(_playbackQuality);
    final errorInfo = describeWebYoutubeError(
      _playerError,
      rawCode: _rawErrorCode,
    );
    final errorTitle = errorInfo.title;
    final showSpinner =
        (_isLoading || _isBuffering) && _playerError == YoutubeError.none;
    final adPassThrough =
        !_youtubeControlsUnlocked &&
        _playerError == YoutubeError.none &&
        _adTracker.isPassThroughActive;
    final passThroughToYoutube = _youtubeControlsUnlocked || adPassThrough;

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompact = constraints.maxWidth < 600;
          return Focus(
            focusNode: _playerFocusNode,
            onKeyEvent: _handleKeyEvent,
            child: MouseRegion(
              cursor: (!passThroughToYoutube && !_showControls && _isPlaying)
                  ? SystemMouseCursors.none
                  : SystemMouseCursors.basic,
              onEnter: (_) => passThroughToYoutube ? null : _revealControls(),
              onHover: (_) => passThroughToYoutube ? null : _revealControls(),
              onExit: (_) =>
                  passThroughToYoutube ? null : _resetControlsTimer(),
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
                  else if (passThroughToYoutube) ...[
                    if (!adPassThrough && showSpinner)
                      const IgnorePointer(
                        child: Center(
                          child: CircularProgressIndicator(
                            key: Key('web_buffering_indicator'),
                            color: kWebPlayerBrandBlue,
                          ),
                        ),
                      ),
                    if (!adPassThrough &&
                        _statusHint != null &&
                        _playerError == YoutubeError.none)
                      Positioned(
                        left: isCompact ? 12 : 24,
                        right: isCompact ? 12 : 24,
                        bottom: isCompact ? 60 : 68,
                        child: IgnorePointer(
                          child: Center(
                            child: WebPlayerStatusHint(
                              message: _statusHint!,
                              isCompact: isCompact,
                            ),
                          ),
                        ),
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
                      promptText: adPassThrough
                          ? 'Ad playing — click Skip in YouTube'
                          : (_playerError != YoutubeError.none
                                ? 'Inspect YouTube player, then click'
                                : null),
                      compactPromptText: adPassThrough ? 'Skip ad' : null,
                      doneTooltip: adPassThrough
                          ? 'Restore player controls without reloading'
                          : null,
                      onDone: adPassThrough
                          ? _dismissAdPassThrough
                          : () => _lockYoutubeControls(reason: 'done'),
                    ),
                  ] else
                    Positioned.fill(
                      child: PointerInterceptor(
                        child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerDown: (event) =>
                              _lastPointerDownPosition = event.position,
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
                                      duration:
                                          (!_showControls &&
                                              _hideControlsOnPlay)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 180),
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
                                          if (_playerError == YoutubeError.none)
                                            WebQualityPill(
                                              isCompact: isCompact,
                                              qualityLabel: qualityLabel,
                                              tooltip: _directBridge != null
                                                  ? 'Select video quality'
                                                  : null,
                                              onTap: _handleQualityPillTap,
                                            ),
                                          if (_playerError == YoutubeError.none)
                                            WebCenterPlayControl(
                                              isCompact: isCompact,
                                              showSpinner: showSpinner,
                                              isPlaying: _isPlaying,
                                              isEnded: _isEnded,
                                              statusHint: _statusHint,
                                              onTap: _handleCenterPlayButtonTap,
                                            ),
                                          if (_playerError == YoutubeError.none)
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
                                    title: errorTitle,
                                    hint: errorInfo.hint,
                                    isCompact: isCompact,
                                    onRetry: _retryCurrentVideo,
                                    onShowYoutube: _unlockYoutubeControls,
                                    onOpenYoutube: _hasVideo
                                        ? _openOnYoutube
                                        : null,
                                  ),
                              ],
                            ),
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
