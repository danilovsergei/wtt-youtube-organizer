import '../services/app_update_service.dart';
import 'package:native_surface_view/native_surface_view.dart';
import '../services/log_service.dart';
import '../widgets/tv_focusable.dart';
import '../main.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'screen_inhibitor.dart';
import 'video_player_service.dart';
import 'video_player_web.dart' as web_player;
import 'android_playback_pipeline.dart';
import 'android_webview_youtube_bridge.dart';
import 'playback_failure_guard.dart';
import 'player_lifecycle_coordinator.dart';
import 'ytdlp/ytdlp_service.dart';
import '../services/playback_progress_service.dart';
import '../services/settings_service.dart';
import '../services/proxy_discovery_service.dart';

class InstantPlayOrPauseButton extends StatefulWidget {
  final Player player;
  final double iconSize;
  final Color iconColor;
  final bool enabled;

  const InstantPlayOrPauseButton({
    super.key,
    required this.player,
    this.iconSize = 28.0,
    this.iconColor = Colors.white,
    this.enabled = true,
  });

  @override
  State<InstantPlayOrPauseButton> createState() => _InstantPlayOrPauseButtonState();
}

class _InstantPlayOrPauseButtonState extends State<InstantPlayOrPauseButton> {
  late bool _isPlaying;
  StreamSubscription<bool>? _sub;

  @override
  void initState() {
    super.initState();
    _isPlaying = widget.player.state.playing;
    _sub = widget.player.stream.playing.listen((playing) {
      if (mounted && _isPlaying != playing) {
                setState(() {
          _isPlaying = playing;
        });
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _toggle() {
    if (!widget.enabled) return;
    // Immediate optimistic state update (0ms latency, no animation lag)
    setState(() {
      _isPlaying = !_isPlaying;
    });
    widget.player.playOrPause();
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: _toggle,
      iconSize: widget.iconSize,
      color: widget.iconColor,
      splashRadius: widget.iconSize,
      icon: Icon(
        _isPlaying ? Icons.pause : Icons.play_arrow,
        size: widget.iconSize,
        color: widget.iconColor,
      ),
    );
  }
}


void _logPlayer(String message) {
  final now = DateTime.now().toIso8601String().substring(11, 23);
  final formatted = '[$now] [WTT_PLAYER] $message';
  debugPrint(formatted);
  LogService.instance.log(message);
  if (Platform.isLinux) {
    try {
      File('/tmp/wtt_player.log').writeAsStringSync('$formatted\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }
}

int? computeEffectiveStartSq({
  required bool isLive,
  required int? startSq,
  required int offsetSeconds,
}) {
  if (!isLive) return null;
  if (startSq != null && startSq >= 0) return startSq;
  if (offsetSeconds > 0) return offsetSeconds ~/ 5;
  return null;
}

bool isVirtualDvrPlaylistUrl(String streamUrl) {
  return streamUrl.contains('/hls/') && streamUrl.contains('start_sq=');
}

bool isProxyOrManifestStreamUrl(String url) {
  return url.contains('/stream/') ||
      url.contains('/hls/') ||
      url.contains('/dash_hls/') ||
      url.contains('manifest.googlevideo.com');
}

String computeDemuxerLavfOptions(String streamUrl) {
  return isVirtualDvrPlaylistUrl(streamUrl) ? 'live_start_index=0' : '';
}

int computeStreamOpenStartSeconds({
  required String streamUrl,
  required int matchOffsetSeconds,
  required int resumeOffsetSeconds,
}) {
  if (isVirtualDvrPlaylistUrl(streamUrl)) {
    final delta = resumeOffsetSeconds - matchOffsetSeconds;
    return delta > 0 ? delta : 0;
  }
  return resumeOffsetSeconds;
}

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
  if (useIframePlayer) {
    return web_player.WebVideoPlayerWidget(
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
      createBridge: () => AndroidWebViewYoutubeBridge(
        initialPreferredQuality:
            SettingsService.instance.getSynchronousAndroidIframePreferredQuality(),
      ),
      onPreferredQualityChanged: (quality) {
        unawaited(
          SettingsService.instance.saveAndroidIframePreferredQuality(quality),
        );
      },
      onPlaybackActiveChanged: (active) {
        if (active) {
          ScreenLockService.enable();
        } else {
          ScreenLockService.disable();
        }
      },
    );
  }
  return _DesktopVideoPlayerWidget(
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



class _DesktopVideoPlayerWidget extends VideoPlayerWidget {
  const _DesktopVideoPlayerWidget({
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
  });

  @override
  State<_DesktopVideoPlayerWidget> createState() => _DesktopVideoPlayerState();
}

class _DesktopVideoPlayerState extends State<_DesktopVideoPlayerWidget> with WidgetsBindingObserver {
  late final Player _player;
  Timer? _progressSaveTimer;

  bool get _isVirtualDvrPlaylist => isVirtualDvrPlaylistUrl(_selectedStream?.url ?? '');

  Duration get _effectiveDuration {
    if (widget.matchDurationSeconds != null && widget.matchDurationSeconds! > 0) {
      return Duration(seconds: widget.matchDurationSeconds!);
    }
    return _player.state.duration;
  }

  Duration get _matchOffset {
    if (_isVirtualDvrPlaylist) return Duration.zero;
    return Duration(seconds: widget.offsetSeconds);
  }
  final FocusNode _videoPlayerFocusNode = FocusNode(debugLabel: 'tv_video_root');
  VideoController? _controller;
  StreamSubscription? _durationSub;
  StreamSubscription? _playingSub;
  Timer? _singleClickTimer;

  List<YtStreamInfo> _availableStreams = [];
  YtStreamInfo? _selectedStream;
  String? _audioUrl;
  bool _isLoadingVideo = false;
  String? _errorMessage;
  bool _isServerUnavailable = false;
  StreamingServerAvailability? _serverAvailability;
  bool _hasStarted = false;
  bool _showTvControls = false;
  Timer? _tvControlsTimer;
  Timer? _syncDebugTimer;
  Timer? _failsafeTimer;
  int _retry403Count = 0;
  int _loadGeneration = 0;
  int? _activeStreamLoadGen;
  DateTime? _lastHttp403LogAt;
  String? _openFailureError;
  bool _isRetrying403 = false;
  Completer<void>? _activeOpenFailureCompleter;
  int _seekStreak = 0;
  DateTime? _lastSeekTime;
  bool _lastSeekForward = true;
  Duration? _targetSeekPosition;
  Duration? _dragSeekPosition;
  bool _isDraggingProgress = false;
  Timer? _seekCommitTimer;
  int _cumulativeSeekSeconds = 0;
  final Stopwatch _loadSw = Stopwatch();
  late final PlayerLifecycleCoordinator _lifecycleCoordinator;
  String? _directSurfaceFallbackYoutubeId;
  VideoStreamMetadata? _lastLoadedMetadata;
  int? _lastExplicitResumeSeconds;
  double _videoAspectRatio = 16 / 9;
  String? _activeHwdec;
  String? _activeVo;
  String? _activeVideoCodec;
  int _droppedFrames = 0;
  StreamSubscription? _videoParamsSub;
  StreamSubscription? _widthSub;
  StreamSubscription? _heightSub;

  bool get _directSurfaceFallbackActive =>
      _directSurfaceFallbackYoutubeId != null &&
      _directSurfaceFallbackYoutubeId == widget.youtubeId;

  AndroidPlaybackPipeline get _effectiveAndroidPipeline =>
      _directSurfaceFallbackActive
          ? AndroidPlaybackPipeline.gpuCopy
          : AndroidPlaybackPipeline.directSurface;

  Future<void> _triggerDirectSurfaceFallback({required String reason}) async {
    if (!Platform.isAndroid ||
        _directSurfaceFallbackActive ||
        !mounted ||
        widget.youtubeId == null) {
      return;
    }
    _directSurfaceFallbackYoutubeId = widget.youtubeId;
    _logPlayer('[PIPELINE_FALLBACK] Falling back from mediacodec_embed to gpu/mediacodec-copy: $reason');
    final canAutoReopen = (_isLoadingVideo ||
            (!_player.state.playing && _errorMessage != null && _openFailureError != null)) &&
        _lastLoadedMetadata != null &&
        !_isRetrying403;
    if (canAutoReopen) {
      final meta = _lastLoadedMetadata!;
      final stream = _selectedStream;
      final resumeSecs = _lastExplicitResumeSeconds;
      final int reopenGen = ++_loadGeneration;
      _activeStreamLoadGen = null;
      _failsafeTimer?.cancel();
      setState(() {
        _errorMessage = null;
        _isLoadingVideo = true;
      });
      await _lifecycleCoordinator.reapplyPipeline();
      if (!mounted || reopenGen != _loadGeneration) return;
      _startPlaybackWithMetadata(meta, widget.offsetSeconds, stream, resumeSecs);
      return;
    }
    await _lifecycleCoordinator.reapplyPipeline();
    await _refreshLiveDiagnostics(logSummary: true);
  }

  void _updateVideoAspectRatioFromState() {
    final vp = _player.state.videoParams;
    final nextRatio = computeVideoAspectRatio(
      width: vp.w ?? _player.state.width,
      height: vp.h ?? _player.state.height,
      displayWidth: vp.dw,
      displayHeight: vp.dh,
      aspect: vp.aspect,
      rotate: vp.rotate,
    );
    if ((nextRatio - _videoAspectRatio).abs() > 0.005 && mounted) {
      setState(() => _videoAspectRatio = nextRatio);
    }
  }

  Future<void> _refreshLiveDiagnostics({bool logSummary = false}) async {
    if (!mounted) return;
    final isHeadlessTest =
        WidgetsBinding.instance.runtimeType.toString().contains('Automated');
    if (isHeadlessTest) return;
    try {
      final np = _player.platform as dynamic;
      final rawHwdec = (await np.getProperty('hwdec-current'))?.toString().trim();
      final rawVo = (await np.getProperty('current-vo'))?.toString().trim();
      final rawCodec = (await np.getProperty('video-codec'))?.toString().trim();
      int parsedDrops = 0;
      for (final prop in const ['vo-drop-frame-count', 'frame-drop-count']) {
        try {
          final val = (await np.getProperty(prop))?.toString().trim();
          final parsed = int.tryParse(val ?? '') ?? 0;
          if (parsed > parsedDrops) parsedDrops = parsed;
        } catch (_) {}
      }
      if (!mounted) return;
      final changed = _activeHwdec != rawHwdec ||
          _activeVo != rawVo ||
          _activeVideoCodec != rawCodec ||
          _droppedFrames != parsedDrops;
      if (changed) {
        setState(() {
          _activeHwdec = rawHwdec;
          _activeVo = rawVo;
          _activeVideoCodec = rawCodec;
          _droppedFrames = parsedDrops;
        });
      }
      if (logSummary || changed) {
        final configuredSuffix = Platform.isAndroid ? ' (configured=${_effectiveAndroidPipeline.id})' : '';
        _logPlayer(
          '[HARDWARE_ACCELERATION] Active pipeline: vo=${rawVo ?? ''}, hwdec=${rawHwdec ?? ''}, codec=${rawCodec ?? ''}, drops=$parsedDrops$configuredSuffix',
        );
      }
    } catch (_) {}
  }

  void _startPeriodicTimers() {
    final isHeadlessTest =
        WidgetsBinding.instance.runtimeType.toString().contains('Automated');
    if (!isHeadlessTest && !(_progressSaveTimer?.isActive ?? false)) {
      _progressSaveTimer =
          Timer.periodic(const Duration(seconds: 5), (_) => _saveCurrentProgress());
    }
    if (!(_syncDebugTimer?.isActive ?? false)) {
      _syncDebugTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (!PlayerLifecycleCoordinator.shouldLogPlaybackClock(
          isPlaying: _player.state.playing,
          isLoading: _isLoadingVideo,
          isBuffering: _player.state.buffering,
        )) {
          return;
        }
        String cacheInfo = '';
        if (!Platform.isAndroid) {
          try {
            final np = _player.platform as dynamic;
            final pausedForCache = await np.getProperty('paused-for-cache');
            final cacheDuration = await np.getProperty('demuxer-cache-duration');
            if (!mounted) return;
            if (pausedForCache == 'yes' || _player.state.buffering) {
              cacheInfo =
                  ', [CACHE_STALL] paused-for-cache=$pausedForCache, cache-secs=${cacheDuration}s';
            }
          } catch (_) {}
        }
        _logPlayer(
            '[PLAY_CLOCK] pos=${_player.state.position.inSeconds}s / ${_player.state.duration.inSeconds}s, play=${_player.state.playing}, buf=${_player.state.buffering}$cacheInfo');
      });
    }
  }

  void _stopPeriodicTimers() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = null;
    _syncDebugTimer?.cancel();
    _syncDebugTimer = null;
  }


  void _handleShowControlsTrigger() {
    if (mounted) {
      setState(() {
        _showTvControls = true;
      });
      unawaited(_refreshLiveDiagnostics());
      _resetControlsTimer(seconds: 5);
    }
  }

  void _onControlFocusChanged(FocusNode node) {
    if (node.hasFocus) {
      if (mounted && !_showTvControls) {
        setState(() => _showTvControls = true);
      }
      if (_player.state.playing) {
        _resetControlsTimer(seconds: 3);
      }
    }
  }

  void _handlePlayButtonFocusChange() =>
      _onControlFocusChanged(filterController.playButtonFocusNode);

  void _handleFullscreenButtonFocusChange() =>
      _onControlFocusChanged(filterController.fullscreenButtonFocusNode);

  void _handleProgressBarFocusChange() =>
      _onControlFocusChanged(filterController.progressBarFocusNode);

  void _handleFullscreenStateChange() {
    if (isFullscreenNotifier.value && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && isFullscreenNotifier.value) {
          _videoPlayerFocusNode.requestFocus();
        }
      });
    }
  }

  void _performProgressiveSeek({required bool forward}) {
    final now = DateTime.now();
    final duration = _player.state.duration;
    final currentPos = _targetSeekPosition ?? _player.state.position;

    if (_lastSeekTime != null &&
        now.difference(_lastSeekTime!) < const Duration(milliseconds: 900) &&
        _lastSeekForward == forward) {
      _seekStreak++;
    } else {
      _seekStreak = 1;
      _cumulativeSeekSeconds = 0;
    }

    _lastSeekTime = now;
    _lastSeekForward = forward;

    // Progressive velocity ramp: 10s -> 20s -> 30s -> 60s -> 120s
    int stepSeconds;
    if (_seekStreak <= 2) {
      stepSeconds = 10;
    } else if (_seekStreak <= 5) {
      stepSeconds = 20;
    } else if (_seekStreak <= 9) {
      stepSeconds = 30;
    } else if (_seekStreak <= 15) {
      stepSeconds = 60;
    } else {
      stepSeconds = 120;
    }

    final delta = forward ? Duration(seconds: stepSeconds) : -Duration(seconds: stepSeconds);
    var newPos = currentPos + delta;
    if (newPos < Duration.zero) newPos = Duration.zero;
    final hasMatchDuration = widget.matchDurationSeconds != null && widget.matchDurationSeconds! > 0;
    final maxPos = hasMatchDuration ? (_matchOffset + _effectiveDuration) : duration;
    if (maxPos > Duration.zero && newPos > maxPos) newPos = maxPos;

    _cumulativeSeekSeconds += forward ? stepSeconds : -stepSeconds;

    setState(() {
      _targetSeekPosition = newPos;
      _showTvControls = true;
    });

    _resetControlsTimer(seconds: 5);

    _seekCommitTimer?.cancel();
    _seekCommitTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && _targetSeekPosition != null) {
        final seekTarget = _targetSeekPosition!;
        _logPlayer('[SEEK] Committing progressive seek to ${seekTarget.inSeconds}s (streak: $_seekStreak, delta: ${_cumulativeSeekSeconds}s)');
        _player.seek(seekTarget);
        widget.onSeek?.call(seekTarget);
        setState(() {
          _targetSeekPosition = null;
          _seekStreak = 0;
          _cumulativeSeekSeconds = 0;
        });
      }
    });
  }

  String _formatSeekDelta(int totalSeconds) {
    final absSecs = totalSeconds.abs();
    if (absSecs < 60) {
      return '${absSecs}s';
    }
    final mins = absSecs ~/ 60;
    final remSecs = absSecs % 60;
    return remSecs > 0 ? '${mins}m ${remSecs}s' : '${mins}m';
  }

  void _resetControlsTimer({int seconds = 3}) {
    _tvControlsTimer?.cancel();
    if (_isDraggingProgress) return;
    if (_player.state.playing) {
      _tvControlsTimer = Timer(Duration(seconds: seconds), () {
        if (mounted && _player.state.playing && !_isDraggingProgress) {
          final hasPlayerOverlayFocus = filterController.playButtonFocusNode.hasFocus ||
              filterController.fullscreenButtonFocusNode.hasFocus ||
              filterController.progressBarFocusNode.hasFocus;
          if (hasPlayerOverlayFocus) {
            _videoPlayerFocusNode.requestFocus();
          }
          setState(() => _showTvControls = false);
        }
      });
    }
  }

  void _toggleTvPlayback() {
    if (_isLoadingVideo) {
      _logPlayer('Ignoring play/pause toggle because video is still initializing/loading');
      return;
    }
    if ((!_hasStarted || _selectedStream == null) && widget.youtubeId != null) {
      _hasStarted = true;
      setState(() {
        _isLoadingVideo = true;
        _showTvControls = true;
      });
      _loadVideo(widget.youtubeId!, widget.offsetSeconds);
      _resetControlsTimer(seconds: 3);
      return;
    }
    final willPlay = !_player.state.playing;
    _player.playOrPause();
    setState(() {
      _showTvControls = true;
    });
    if (willPlay) {
      _resetControlsTimer(seconds: 3);
    } else {
      _tvControlsTimer?.cancel();
      filterController.focusPlayButton();
    }
  }

  String _formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _player = Player(
      configuration: const PlayerConfiguration(
        logLevel: MPVLogLevel.v,
        bufferSize: 16 * 1024 * 1024,
      ),
    );
    _lifecycleCoordinator = PlayerLifecycleCoordinator(
      isAndroidProvider: () => Platform.isAndroid,
      isPlayingProvider: () => mounted && _player.state.playing,
      pipelineProvider: () => _effectiveAndroidPipeline,
      setProperty: (key, value) async {
        if (!mounted) return;
        try {
          final np = _player.platform as dynamic;
          await np.setProperty(key, value);
        } catch (e) {
          _logPlayer('[LIFECYCLE] setProperty($key=$value) ignored: $e');
        }
      },
      pausePlayer: () async {
        if (!mounted) return;
        try {
          await _player.pause();
        } catch (_) {}
      },
      onSaveProgress: () {
        if (mounted) _saveCurrentProgress();
      },
      onDisableScreenLock: () => ScreenLockService.disable(),
      onStartTimers: () {
        if (mounted) _startPeriodicTimers();
      },
      onStopTimers: _stopPeriodicTimers,
      logger: _logPlayer,
    );
    _player.stream.log.listen((event) {
      _logPlayer('[MPV] ${event.prefix}: ${event.text}');
      if (PlaybackFailureGuard.isHttp403Log(event.prefix, event.text)) {
        if (!_isLoadingVideo || _activeStreamLoadGen == _loadGeneration) {
          _lastHttp403LogAt = DateTime.now();
        }
      }
      if (event.text.contains('finished playback, loading failed') &&
          _isLoadingVideo &&
          _activeStreamLoadGen == _loadGeneration) {
        _recordOpenFailure('Playback loading failed (${event.text.trim()})');
      }
      if (Platform.isAndroid &&
          _effectiveAndroidPipeline.supportsAutomaticFallback &&
          (!_isLoadingVideo || _activeStreamLoadGen == _loadGeneration) &&
          AndroidPlaybackPipeline.isDirectSurfaceFailureLog(event.prefix, event.text)) {
        unawaited(_triggerDirectSurfaceFallback(reason: '${event.prefix}: ${event.text.trim()}'));
      }
    });
    _player.stream.tracks.listen((tracks) {
      _logPlayer('[TRACKS] video=${tracks.video.map((t) => "${t.id}:${t.title}").toList()}, audio=${tracks.audio.map((t) => "${t.id}:${t.title}").toList()}');
    });
    _player.stream.position.listen((pos) {
      if (_errorMessage != null &&
          _player.state.playing &&
          _openFailureError == null &&
          _player.state.duration > Duration.zero &&
          mounted) {
        setState(() => _errorMessage = null);
      }
    });
    _player.stream.audioParams.listen((ap) {
      _logPlayer('[AUDIO_PARAMS] format=${ap.format}, rate=${ap.sampleRate}, channels=${ap.channels}');
    });
    _player.stream.buffering.listen((b) => _logPlayer('[BUFFER_EVENT] isBuffering=$b'));
    _player.stream.error.listen((e) {
      final errStr = e.toString();
      _logPlayer('[ERROR_EVENT] error=$errStr (isPlaying=${_player.state.playing}, pos=${_player.state.position.inSeconds}s)');
      // If playback is actively moving forward, ignore transient demuxer/segment warnings
      if (_player.state.playing && _player.state.position > Duration.zero) {
        return;
      }
      // Ignore late failure events from a superseded stream while the next match is still fetching metadata
      if (_isLoadingVideo && _activeStreamLoadGen != _loadGeneration) {
        return;
      }

      // Check for HTTP 403 Forbidden (or Failed to open correlated with recent 403 log) and trigger smart auto-retry
      if (PlaybackFailureGuard.shouldTrigger403Retry(
        error: errStr,
        lastHttp403LogAt: _lastHttp403LogAt,
        now: DateTime.now(),
      )) {
        _recordOpenFailure(errStr);
        if (!_isRetrying403) {
          _handle403ForbiddenRetry();
        }
        return;
      }

      if (PlaybackFailureGuard.isFatalOpenError(errStr) && _isLoadingVideo) {
        _recordOpenFailure(errStr);
        if (mounted && !_player.state.playing && !_isRetrying403) {
          _failsafeTimer?.cancel();
          setState(() {
            _isLoadingVideo = false;
            _errorMessage = errStr;
          });
        }
        return;
      }

      // Do not obscure the screen with error overlay if playback is already active or in progress
      if (mounted && !_player.state.playing && _isLoadingVideo) {
        setState(() {
          _isLoadingVideo = false;
          _errorMessage = errStr;
        });
      }
    });
    _startPeriodicTimers();
    if (!Platform.isAndroid) {
      _controller = VideoController(
        _player,
        configuration: const VideoControllerConfiguration(),
      );
    }
    _playingSub = _player.stream.playing.listen((isPlaying) {
      if (mounted) {
        setState(() {
          if (isPlaying) {
            if (_openFailureError == null && _player.state.duration > Duration.zero) {
              _errorMessage = null;
            }
          } else {
            _showTvControls = true;
          }
        });
        if (isPlaying) {
          _resetControlsTimer(seconds: 3);
        } else {
          unawaited(_refreshLiveDiagnostics());
          _saveCurrentProgress();
          _tvControlsTimer?.cancel();
          filterController.focusPlayButton();
        }
      }
      if (isPlaying && !_lifecycleCoordinator.isBackgrounded) {
        ScreenLockService.enable();
      } else {
        ScreenLockService.disable();
      }
    });

    filterController.showControlsTrigger.addListener(_handleShowControlsTrigger);
    filterController.playButtonFocusNode.addListener(_handlePlayButtonFocusChange);
    filterController.fullscreenButtonFocusNode.addListener(_handleFullscreenButtonFocusChange);
    filterController.progressBarFocusNode.addListener(_handleProgressBarFocusChange);
    isFullscreenNotifier.addListener(_handleFullscreenStateChange);
    _videoParamsSub = _player.stream.videoParams.listen((_) {
      _updateVideoAspectRatioFromState();
      unawaited(_refreshLiveDiagnostics());
    });
    _widthSub = _player.stream.width.listen((_) => _updateVideoAspectRatioFromState());
    _heightSub = _player.stream.height.listen((_) => _updateVideoAspectRatioFromState());

    if (widget.youtubeId != null && widget.autoPlay) {
      _hasStarted = true;
      _isLoadingVideo = true;
      _loadVideo(widget.youtubeId!, widget.offsetSeconds);
    }
  }

  @override
  void didUpdateWidget(_DesktopVideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final matchChanged = widget.matchId != oldWidget.matchId;
    if (matchChanged) {
      _saveCurrentProgress(oldWidget, true);
    }
    final autoPlayTriggered = !oldWidget.autoPlay && widget.autoPlay;

    if (matchChanged || (autoPlayTriggered && !_hasStarted)) {
      if (widget.youtubeId != null) {
        _hasStarted = true;
        setState(() {
          _errorMessage = null;
          _isLoadingVideo = true;
        });
        _loadVideo(widget.youtubeId!, widget.offsetSeconds);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(_lifecycleCoordinator.onAppLifecycleStateChanged(state));
  }

  void _saveCurrentProgress([
    _DesktopVideoPlayerWidget? sourceWidget,
    bool deferNotify = false,
  ]) {
    if (_isLoadingVideo || !_hasStarted) return;
    final target = sourceWidget ?? widget;
    final mId = target.matchId;
    final defOffset = target.offsetSeconds;
    final dur = target.matchDurationSeconds;
    final ytId = target.youtubeId;
    if (mId == null || mId.isEmpty) return;
    final rawPos = _player.state.position.inSeconds;
    final currentPos = _isVirtualDvrPlaylist ? (defOffset + rawPos) : rawPos;
    if (currentPos >= defOffset) {
      PlaybackProgressService.instance.saveProgress(
        matchId: mId,
        positionSeconds: currentPos,
        defaultOffsetSeconds: defOffset,
        matchDurationSeconds: dur,
        youtubeId: ytId,
        deferNotify: deferNotify,
      );
    }
  }

  @override
  void dispose() {
    _saveCurrentProgress(null, true);
    _stopPeriodicTimers();
    WidgetsBinding.instance.removeObserver(this);
    filterController.showControlsTrigger.removeListener(_handleShowControlsTrigger);
    filterController.playButtonFocusNode.removeListener(_handlePlayButtonFocusChange);
    filterController.fullscreenButtonFocusNode.removeListener(_handleFullscreenButtonFocusChange);
    filterController.progressBarFocusNode.removeListener(_handleProgressBarFocusChange);
    isFullscreenNotifier.removeListener(_handleFullscreenStateChange);
    _videoParamsSub?.cancel();
    _widthSub?.cancel();
    _heightSub?.cancel();
    _seekCommitTimer?.cancel();
    _videoPlayerFocusNode.dispose();
    _durationSub?.cancel();
    _playingSub?.cancel();
    _singleClickTimer?.cancel();
    _tvControlsTimer?.cancel();
    _failsafeTimer?.cancel();
    _lifecycleCoordinator.dispose();
    ScreenLockService.disable();
    try {
      _player.stop();
    } catch (_) {}
    _player.dispose();
    super.dispose();
  }

  void _recordOpenFailure(String reason) {
    _openFailureError ??= reason;
    if (_activeOpenFailureCompleter != null && !_activeOpenFailureCompleter!.isCompleted) {
      _activeOpenFailureCompleter!.complete();
    }
  }

  Future<bool> _abortIfLoadInvalidated(int loadGen) async {
    if (!mounted || loadGen != _loadGeneration || _isRetrying403) {
      return true;
    }
    if (_openFailureError != null) {
      final err = _openFailureError!;
      _failsafeTimer?.cancel();
      try {
        await _player.stop();
      } catch (_) {}
      if (mounted && loadGen == _loadGeneration && !_isRetrying403) {
        setState(() {
          _isLoadingVideo = false;
          _errorMessage = err;
        });
      }
      return true;
    }
    return false;
  }

  void _restoreAudioVolumeNonBlocking() {
    try {
      _player.setVolume(100).catchError((_) {});
    } catch (_) {}
  }

  /// Stops loading cleanly when the app enters the background mid-load
  /// (even if resumed before a wait completes), restoring audio volume while paused
  /// so playback is neither permanently muted nor falsely flagged as failed.
  Future<bool> _abortLoadIfBackgrounded({
    required int loadGen,
    required int startBgEpoch,
    bool pause = false,
    bool resetStarted = false,
    String logMessage = '[LIFECYCLE] Aborted playback load finalization because app entered background',
  }) async {
    if (!_lifecycleCoordinator.isBackgrounded &&
        _lifecycleCoordinator.backgroundEpoch == startBgEpoch) {
      return false;
    }
    _failsafeTimer?.cancel();
    if (pause) {
      try {
        await _player.pause();
      } catch (_) {}
    }
    _restoreAudioVolumeNonBlocking();
    if (mounted && loadGen == _loadGeneration) {
      setState(() {
        _isLoadingVideo = false;
        if (resetStarted) _hasStarted = false;
      });
    }
    _logPlayer(logMessage);
    return true;
  }

  Future<void> _waitPositionOrFailure(
    Duration timeout,
    Completer<void> failureCompleter,
    bool Function(Duration pos) predicate,
  ) async {
    final done = Completer<void>();
    late final StreamSubscription<Duration> sub;
    sub = _player.stream.position.listen(
      (pos) {
        if (!done.isCompleted && predicate(pos)) {
          done.complete();
        }
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    failureCompleter.future.then((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await done.future.timeout(timeout);
    } finally {
      await sub.cancel();
    }
  }

  YtStreamInfo? _selectFallback720Stream(List<YtStreamInfo> streams) {
    if (streams.length <= 1) return null;
    return streams.firstWhere(
      (s) => s.height <= 720,
      orElse: () => streams.last,
    );
  }

  Future<void> _handle403ForbiddenRetry() async {
    if (_retry403Count >= 2) {
      _loadGeneration++;
      _activeStreamLoadGen = null;
      _isRetrying403 = false;
      _failsafeTimer?.cancel();
      _logPlayer('❌ [403_RETRY] Maximum retry count reached for 403 error.');
      if (mounted) {
        setState(() {
          _isLoadingVideo = false;
          _errorMessage = 'Playback failed (HTTP 403 Forbidden).\n\n'
              'YouTube rejected the stream URL. Tap "Retry Playback" below to reopen the video.';
        });
      }
      return;
    }

    _retry403Count++;
    _isRetrying403 = true;
    final int retryGen = ++_loadGeneration;
    _activeStreamLoadGen = null;
    _failsafeTimer?.cancel();
    _logPlayer('🔄 [403_RETRY] HTTP 403 detected! Attempting automatic recovery (attempt $_retry403Count)...');

    try {
      final failingUrl = _selectedStream?.url ?? '';
      final isAlreadyProxyResolved = isProxyOrManifestStreamUrl(failingUrl);
      final effectiveStartSq = computeEffectiveStartSq(
        isLive: widget.isLive,
        startSq: widget.startSq,
        offsetSeconds: widget.offsetSeconds,
      );

      // Scenario A: If home proxy is active and available on current network,
      // switch to proxy-relayed streaming (/stream/$id?itag=...) or refresh cached HLS URLs.
      if (await ProxyDiscoveryService.instance.isProxyActiveAndAvailable()) {
        if (!mounted || retryGen != _loadGeneration) return;
        try {
          if (isAlreadyProxyResolved && _retry403Count == 1) {
            await Future.delayed(const Duration(seconds: 1));
            if (!mounted || retryGen != _loadGeneration) return;
          }
          _logPlayer('🔄 [403_RETRY] Home proxy is available on LAN! Requesting ${isAlreadyProxyResolved ? "fresh " : ""}proxy stream URLs...');
          final proxyMetadata = await ProxyDiscoveryService.instance.resolveViaStreamProxy(
            widget.youtubeId!,
            forceRefresh: isAlreadyProxyResolved,
            startSq: effectiveStartSq,
          );
          if (!mounted || retryGen != _loadGeneration) return;
          if (proxyMetadata.videoStreams.isNotEmpty) {
            final fallbackStream = (isAlreadyProxyResolved && _retry403Count >= 2)
                ? _selectFallback720Stream(proxyMetadata.videoStreams)
                : null;
            _logPlayer('✅ [403_RETRY] Successfully obtained proxy stream URLs! Restarting playback (${fallbackStream?.height ?? proxyMetadata.videoStreams.first.height}p)...');
            _isRetrying403 = false;
            _startPlaybackWithMetadata(proxyMetadata, widget.offsetSeconds, fallbackStream);
            return;
          }
        } catch (proxyErr) {
          _logPlayer('⚠️ [403_RETRY] Failed to get proxy stream URLs: $proxyErr');
        }
      }

      if (!mounted || retryGen != _loadGeneration) return;

      // Scenario B: Away from home, or proxy stream relay failed:
      // Invalidate cached stream URLs and force re-extraction with format fallback (e.g. 720p/H.264)!
      try {
        _logPlayer('🔄 [403_RETRY] Away from home or proxy unavailable. Forcing fresh extraction with format fallback...');
        final freshMetadata = await YtDlpService.instance.getVideoStreamMetadataForMatch(
          widget.youtubeId!,
          startSq: effectiveStartSq,
        );
        if (!mounted || retryGen != _loadGeneration) return;
        if (freshMetadata.videoStreams.isNotEmpty) {
          final fallbackStream = _selectFallback720Stream(freshMetadata.videoStreams);
          _logPlayer('✅ [403_RETRY] Obtained fresh stream metadata! Selected: ${fallbackStream?.height ?? freshMetadata.videoStreams.first.height}p');
          _isRetrying403 = false;
          _startPlaybackWithMetadata(freshMetadata, widget.offsetSeconds, fallbackStream);
          return;
        }
      } catch (e) {
        _logPlayer('❌ [403_RETRY] Fresh extraction failed: $e');
      }

      if (mounted && retryGen == _loadGeneration) {
        setState(() {
          _isLoadingVideo = false;
          _errorMessage = 'Playback failed (HTTP 403 Forbidden).\n\n'
              'YouTube rejected the stream URL. Tap "Retry Playback" below to reopen the video.';
        });
      }
    } finally {
      if (retryGen == _loadGeneration) {
        _isRetrying403 = false;
      }
    }
  }

  void _loadVideo(
    String youtubeId,
    int startSeconds, [
    YtStreamInfo? specificStream,
    int? explicitResumeSeconds,
  ]) async {
    final int videoLoadGen = ++_loadGeneration;
    _isRetrying403 = false;
    _selectedStream = null;
    _activeStreamLoadGen = null;
    _openFailureError = null;
    _lastHttp403LogAt = null;
    _activeOpenFailureCompleter = null;
    _failsafeTimer?.cancel();
    _loadSw.reset();
    _loadSw.start();
    _errorMessage = null;
    _retry403Count = 0;
    _videoAspectRatio = 16 / 9;
    _lastLoadedMetadata = null;
    _lastExplicitResumeSeconds = null;
    _activeHwdec = null;
    _activeVo = null;
    _activeVideoCodec = null;
    _droppedFrames = 0;
    final isHeadless = WidgetsBinding.instance.runtimeType.toString().contains('Automated');
    _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] _loadVideo START: yt=$youtubeId, offset=${startSeconds}s, specific=${specificStream?.height}p');
    
    final int startBgEpoch = _lifecycleCoordinator.backgroundEpoch;
    if (!isHeadless) {
      try {
        await _player.setVolume(0);
        await _player.stop();
      } catch (_) {}
      if (!mounted || videoLoadGen != _loadGeneration) return;
    }
    try {
      final effectiveStartSq = computeEffectiveStartSq(
        isLive: widget.isLive,
        startSq: widget.startSq,
        offsetSeconds: widget.offsetSeconds,
      );
      final metadata = await YtDlpService.instance.getVideoStreamMetadataForMatch(
        youtubeId,
        startSq: effectiveStartSq,
      );
      if (!mounted || videoLoadGen != _loadGeneration) return;
      if (await _abortLoadIfBackgrounded(
        loadGen: videoLoadGen,
        startBgEpoch: startBgEpoch,
        resetStarted: true,
        logMessage: '[LIFECYCLE] Aborted metadata load because app entered background',
      )) {
        return;
      }
      _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] Metadata received: streams=${metadata.videoStreams.length}, audioUrl=${metadata.audioUrl != null}');
      if (metadata.videoStreams.isEmpty) {
        _logPlayer('No video streams extracted for $youtubeId');
        _restoreAudioVolumeNonBlocking();
        if (mounted) setState(() => _isLoadingVideo = false);
        return;
      }

      _startPlaybackWithMetadata(
        metadata,
        startSeconds,
        specificStream,
        explicitResumeSeconds,
        startBgEpoch,
      );
    } catch (e, stack) {
      if (!mounted || videoLoadGen != _loadGeneration) return;
      _logPlayer('EXCEPTION in _loadVideo: $e\n$stack');
      _restoreAudioVolumeNonBlocking();
      if (mounted) {
        final errStr = e.toString();
        if (e is StreamingServerUnavailableException ||
            errStr.contains('StreamingServer') ||
            errStr.contains('Streaming Server')) {
          final currentAvailability = ProxyDiscoveryService.instance.availability;
          final serverStatus =
              (currentAvailability == StreamingServerAvailability.installedNotRunning ||
                      currentAvailability == StreamingServerAvailability.notInstalled)
                  ? currentAvailability
                  : await ProxyDiscoveryService.instance.checkServerStatus();
          if (mounted && videoLoadGen == _loadGeneration) {
            setState(() {
              _isLoadingVideo = false;
              _isServerUnavailable = true;
              _serverAvailability = serverStatus;
            });
          }
          return;
        }

        setState(() {
          _isLoadingVideo = false;
          _errorMessage = errStr;
        });
      }
    }
  }

  void _startPlaybackWithMetadata(
    VideoStreamMetadata metadata,
    int startSeconds, [
    YtStreamInfo? specificStream,
    int? explicitResumeSeconds,
    int? startBgEpoch,
  ]) async {
    final int initialBgEpoch = startBgEpoch ?? _lifecycleCoordinator.backgroundEpoch;
    final int loadGen = ++_loadGeneration;
    _lastLoadedMetadata = metadata;
    _lastExplicitResumeSeconds = explicitResumeSeconds;
    _openFailureError = null;
    _lastHttp403LogAt = null;
    final openFailureCompleter = Completer<void>();
    _activeOpenFailureCompleter = openFailureCompleter;
    try {
      if (mounted) {
        setState(() {
          _availableStreams = metadata.videoStreams;
          _selectedStream = specificStream ?? _availableStreams.first;
          _audioUrl = metadata.audioUrl;
          _errorMessage = null;
          _isServerUnavailable = false;
          _isLoadingVideo = true;
        });
        _logPlayer('Selected resolution: ${_selectedStream!.height}p');
      }

      _durationSub?.cancel();
      _singleClickTimer?.cancel();

      // In headless widget unit tests without a display server or GPU, avoid native C++ texture calls
      final isHeadlessWidgetTest = WidgetsBinding.instance.runtimeType.toString().contains('Automated');
      if (isHeadlessWidgetTest) {
        _logPlayer('Headless test detected, dismissing overlay immediately');
        if (mounted) setState(() => _isLoadingVideo = false);
        return;
      }

      final nativePlayer = _player.platform as dynamic;
      try { nativePlayer.setProperty('load-scripts', 'no'); } catch (_) {}
      try { nativePlayer.setProperty('ytdl', 'no'); } catch (e) { _logPlayer('MPV prop ytdl err: $e'); }
      try { nativePlayer.setProperty('tls-verify', 'no'); } catch (e) { _logPlayer('MPV prop tls-verify err: $e'); }

      // Set global User-Agent and Referrer on MPV directly (avoiding comma splitting in http-header-fields)
      try {
        final ua = metadata.httpHeaders['User-Agent'] ?? metadata.httpHeaders['user-agent'] ?? 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
        await nativePlayer.setProperty('user-agent', ua);
        await nativePlayer.setProperty('referrer', 'https://www.youtube.com/');
      } catch (e) {
        _logPlayer('Could not set MPV user-agent/referrer: $e');
      }

      try {
        // Release tournament card image bitmaps to free 60MB+ RAM before video playback
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();

        if (Platform.isAndroid) {
          await nativePlayer.setProperty('ao', 'aaudio,audiotrack,opensles');
          await nativePlayer.setProperty('hwdec', _effectiveAndroidPipeline.hwdec);
          await nativePlayer.setProperty('hwdec-codecs', 'all');
          await nativePlayer.setProperty('cache-on-disk', 'no');
          await nativePlayer.setProperty('cache', 'yes');
          await nativePlayer.setProperty('force-seekable', 'yes');
          await nativePlayer.setProperty('demuxer-max-bytes', '33554432');
          await nativePlayer.setProperty('demuxer-max-back-bytes', '8388608');
          await nativePlayer.setProperty('demuxer-readahead-secs', '20');
          await nativePlayer.setProperty('stream-lavf-o', 'reconnect=1,reconnect_delay_max=5');
        }
      } catch (e) {
        _logPlayer('Could not set pre-open properties: $e');
      }

      try {
        final lavfOpts = computeDemuxerLavfOptions(_selectedStream!.url);
        await nativePlayer.setProperty('demuxer-lavf-o', lavfOpts);
        if (lavfOpts.isNotEmpty) {
          _logPlayer('[LIVE_DVR] Set MPV demuxer-lavf-o=$lavfOpts for virtual DVR playlist');
        }
      } catch (e) {
        _logPlayer('Could not set MPV demuxer-lavf-o: $e');
      }

      // 1. Mute audio while buffering so no sound leaks under loading overlay
      try {
        await _player.setVolume(0);
      } catch (_) {}

      // 2. Register tracks listener before open to capture new media tracks without stale state
      final newTracksCompleter = Completer<void>();
      final tracksSub = _player.stream.tracks.listen((t) {
        if (t.video.any((v) => v.id != 'no' && v.id != 'auto')) {
          if (!newTracksCompleter.isCompleted) newTracksCompleter.complete();
        }
      });

      // 2. Check if user previously watched this match and calculate resume offset BEFORE opening!
      final savedResumeOffset = explicitResumeSeconds ??
          await PlaybackProgressService.instance.getResumePosition(
            matchId: widget.matchId,
            defaultOffsetSeconds: startSeconds,
            matchDurationSeconds: widget.matchDurationSeconds,
            youtubeId: widget.youtubeId,
          );
      final resumeOffset = computeStreamOpenStartSeconds(
        streamUrl: _selectedStream!.url,
        matchOffsetSeconds: startSeconds,
        resumeOffsetSeconds: savedResumeOffset,
      );

      _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] Calling _player.open with native start=${resumeOffset}s (res=${_selectedStream?.height}p)...');
      if (Platform.isAndroid) {
        await _lifecycleCoordinator.ensureSurfaceAttached();
      }
      if (!mounted || loadGen != _loadGeneration) {
        await tracksSub.cancel();
        return;
      }
      _activeStreamLoadGen = loadGen;

      // Pass start parameter directly to Media so MPV initializes playback natively at resume offset!
      await _player.open(
        Media(
          _selectedStream!.url,
          httpHeaders: metadata.httpHeaders,
          start: resumeOffset > 0 ? Duration(seconds: resumeOffset) : null,
        ),
        play: false,
      );
      _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] _player.open completed!');

      // Failsafe timer: Ensure loading overlay NEVER gets permanently stuck on screen
      final timeoutSeconds = await SettingsService.instance.loadPlaybackLoadingTimeoutSeconds();
      if (await _abortIfLoadInvalidated(loadGen)) {
        await tracksSub.cancel();
        return;
      }
      _failsafeTimer?.cancel();
      _failsafeTimer = Timer(Duration(seconds: timeoutSeconds), () {
        if (mounted && loadGen == _loadGeneration && _isLoadingVideo && !_player.state.playing) {
          _logPlayer('[FAILSAFE] Playback loading timed out after ${timeoutSeconds}s');
          try { _player.setVolume(100); } catch (_) {}
          setState(() {
            _isLoadingVideo = false;
            _showTvControls = false;
            _errorMessage = 'Playback initialization timed out after ${timeoutSeconds}s.\n\n'
                'The video stream took too long to load from YouTube or the streaming proxy.\n'
                'Tap "Retry Playback" below to reopen the video.';
          });
          _videoPlayerFocusNode.requestFocus();
        }
      });

      // 3. Track readiness confirmation (3.5s max timeout to accommodate HLS master playlist parsing)
      _logPlayer('Waiting for MPV video track readiness...');
      try {
        await Future.any([newTracksCompleter.future, openFailureCompleter.future])
            .timeout(const Duration(milliseconds: 3500));
        if (_openFailureError == null) {
          _logPlayer('Video track confirmed ready in MPV core!');
        }
      } catch (e) {
        _logPlayer('Video track wait fast-fallback: $e');
      } finally {
        await tracksSub.cancel();
      }
      if (await _abortIfLoadInvalidated(loadGen)) return;

      // 4. Always attach external audio track (YouTube adaptive HD streams, including HLS 312, are video-only!)
      if (_audioUrl != null && _audioUrl!.isNotEmpty) {
        try {
          _logPlayer('Attaching audio track from yt-dlp: $_audioUrl');
          await _player.setAudioTrack(AudioTrack.uri(_audioUrl!));
          _logPlayer('Audio track attached successfully!');
        } catch (e) {
          _logPlayer('Audio track attach error: $e');
        }
      } else {
        _logPlayer('Warning: No audio track URL provided by yt-dlp.');
      }

      if (Platform.isAndroid) {
        try {
          final nativePlayer = _player.platform as dynamic;
          await nativePlayer.setProperty('audio-delay', '-0.250');
        } catch (_) {}
      }

      // 5. Reinforce seek if current position is not yet at target offset
      if (resumeOffset > 0 && _player.state.position.inSeconds < (resumeOffset - 2)) {
        _logPlayer('Reinforcing seek to target offset ${resumeOffset}s (current=${_player.state.position.inSeconds}s)...');
        try {
          await _player.seek(Duration(seconds: resumeOffset));
        } catch (e) {
          _logPlayer('Seek reinforcement note: $e');
        }
      }

      if (await _abortIfLoadInvalidated(loadGen)) return;
      if (await _abortLoadIfBackgrounded(
        loadGen: loadGen,
        startBgEpoch: initialBgEpoch,
        logMessage: '[LIFECYCLE] Skipped auto-play because app entered background mid-load',
      )) {
        return;
      }

      // 6. Resume synchronized playback
      try {
        await _player.play();
        _logPlayer('Resumed synchronized playback from ${resumeOffset}s');
      } catch (_) {}

      // 6. Wait until playback has reached target match offset
      if (resumeOffset > 0) {
        final minTargetMs = (resumeOffset > 2 ? resumeOffset - 2 : 0) * 1000;
        try {
          await _waitPositionOrFailure(
            Duration(seconds: Platform.isAndroid ? 5 : 3),
            openFailureCompleter,
            (p) => p.inMilliseconds >= minTargetMs,
          );
          if (_openFailureError == null) {
            _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] Target offset reached! pos=${_player.state.position.inMilliseconds}ms');
          }
        } catch (e) {
          _logPlayer('⚠️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] Target offset wait fallback: $e (pos=${_player.state.position.inMilliseconds}ms)');
        }
      } else {
        try {
          await _waitPositionOrFailure(
            Duration(seconds: Platform.isAndroid ? 5 : 3),
            openFailureCompleter,
            (p) => p.inMilliseconds > 50,
          );
          if (_openFailureError == null) {
            _logPlayer('⏱️ [PLAY_TIMING +${_loadSw.elapsedMilliseconds}ms] Initial zero-offset frame decoded! pos=${_player.state.position.inMilliseconds}ms');
          }
        } catch (_) {}
      }
      if (await _abortIfLoadInvalidated(loadGen)) return;
      if (await _abortLoadIfBackgrounded(
        loadGen: loadGen,
        startBgEpoch: initialBgEpoch,
        pause: true,
      )) {
        return;
      }

      // 7. KEEP LOADING SHIELD AND SPINNER VISIBLE UNTIL ACTIVE MOTION CONFIRMED!
      // When MPV seeks to a keyframe, it decodes a single static image first and stalls while
      // filling its demuxer cache. Dismissing the loading overlay too early flashes a frozen frame.
      // We keep the overlay up and wait until the timeline actively advances forward by >= 150ms!
      final firstFrameMs = _loadSw.elapsedMilliseconds;
      final startPosMs = _player.state.position.inMilliseconds;
      _logPlayer('⏱️ [PLAY_TIMING +${firstFrameMs}ms] First frame decoded. Holding loading overlay until active playback motion starts...');

      int motionConfirmedMs = firstFrameMs;
      try {
        await _waitPositionOrFailure(
          const Duration(seconds: 8),
          openFailureCompleter,
          (p) {
            final advanced = p.inMilliseconds >= startPosMs + 150;
            final isPlayingAndNotBuffering = _player.state.playing && !_player.state.buffering;
            return advanced && isPlayingAndNotBuffering;
          },
        );

        motionConfirmedMs = _loadSw.elapsedMilliseconds;
        final currentPosMs = _player.state.position.inMilliseconds;
        final freezeGapMs = motionConfirmedMs - firstFrameMs;
        if (_openFailureError == null) {
          _logPlayer('🎬 [PLAY_TIMING +${motionConfirmedMs}ms] Active playback motion confirmed! (pos: ${startPosMs}ms -> ${currentPosMs}ms, first-frame-stall-gap: ${freezeGapMs}ms, buf=${_player.state.buffering})');
        }
      } catch (e) {
        motionConfirmedMs = _loadSw.elapsedMilliseconds;
        _logPlayer('⚠️ [PLAY_TIMING +${motionConfirmedMs}ms] Motion confirmation timeout ($e, pos=${_player.state.position.inMilliseconds}ms)');
      }
      if (await _abortIfLoadInvalidated(loadGen)) return;
      if (await _abortLoadIfBackgrounded(
        loadGen: loadGen,
        startBgEpoch: initialBgEpoch,
        pause: true,
      )) {
        return;
      }

      final hasVideoTrack = _player.state.tracks.video.any((v) => v.id != 'no' && v.id != 'auto') ||
          _player.state.width != null;
      if (PlaybackFailureGuard.didLoadFailWithoutPlayback(
        hadOpenFailure: _openFailureError != null,
        duration: _player.state.duration,
        position: _player.state.position,
        hasVideoTrack: hasVideoTrack,
      )) {
        _failsafeTimer?.cancel();
        try {
          await _player.stop();
        } catch (_) {}
        if (mounted && loadGen == _loadGeneration && !_isRetrying403) {
          setState(() {
            _isLoadingVideo = false;
            _errorMessage = _openFailureError ??
                'Playback failed to start (stream loaded with 0s duration).\n\nTap "Retry Playback" below to reopen the video.';
          });
        }
        return;
      }

      // Reveal video to user ONLY once it is actively playing in smooth motion!
      if (mounted) {
        setState(() {
          _isLoadingVideo = false;
          _showTvControls = false;
          _errorMessage = null;
        });
        _videoPlayerFocusNode.requestFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _videoPlayerFocusNode.requestFocus();
        });
      }
      _failsafeTimer?.cancel();
      unawaited(_refreshLiveDiagnostics(logSummary: true));
      final revealMs = _loadSw.elapsedMilliseconds;
      _logPlayer('✨ [PLAY_TIMING +${revealMs}ms] Dismissed loading shield! Revealed video to user (Total load-to-motion: ${revealMs}ms)');

      if (await _abortLoadIfBackgrounded(
        loadGen: loadGen,
        startBgEpoch: initialBgEpoch,
        pause: true,
      )) {
        return;
      }

      // Unmute audio non-blockingly
      _restoreAudioVolumeNonBlocking();
    } catch (e, stack) {
      if (loadGen != _loadGeneration) return;
      _logPlayer('EXCEPTION in _loadVideo: $e\n$stack');
      if (mounted) {
        setState(() {
          _isLoadingVideo = false;
          if (e is ProcessException) {
            _errorMessage = e.message.isNotEmpty ? e.message : e.toString();
          } else {
            _errorMessage = e.toString();
          }
        });
      }
    }
  }

  void _changeQuality(YtStreamInfo stream) {
    if (widget.youtubeId != null) {
      final currentPosition = _player.state.position.inSeconds;
      final resumeStreamSeconds = _isVirtualDvrPlaylist
          ? (widget.offsetSeconds + currentPosition)
          : currentPosition;
      if (mounted) setState(() => _isLoadingVideo = true);
      _loadVideo(
        widget.youtubeId!,
        widget.offsetSeconds,
        stream,
        resumeStreamSeconds,
      );
    }
  }


  Widget _buildQualitySelector() {
    return PopupMenuButton<YtStreamInfo>(
      key: const Key('quality_selector_btn'),
      icon: const Icon(Icons.settings, color: Colors.white, size: 28),
      color: Colors.black.withValues(alpha: 0.8),
      tooltip: 'Video Quality',
      onSelected: _changeQuality,
      itemBuilder: (BuildContext context) {
        return _availableStreams.map((stream) {
          final isSelected = stream.height == _selectedStream?.height;
          return PopupMenuItem<YtStreamInfo>(
            key: Key('quality_${stream.height}p'),
            value: stream,
            child: Row(
              children: [
                Icon(
                  isSelected ? Icons.check : Icons.circle,
                  color: isSelected ? Colors.red : Colors.transparent,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Text(
                  '${stream.height}p',
                  style: TextStyle(
                    color: isSelected ? Colors.red : Colors.white,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
              ],
            ),
          );
        }).toList();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    _logPlayer('BUILD: _isLoadingVideo=$_isLoadingVideo, matchId=${widget.matchId}, img=${widget.imageUrl.length > 30 ? widget.imageUrl.substring(0, 30) : widget.imageUrl}...');

    final thumbnailWidget = Container(
      decoration: BoxDecoration(
        color: Colors.black,
        image: DecorationImage(
          image: NetworkImage(widget.imageUrl),
          fit: BoxFit.cover,
        ),
      ),
      child: Center(
        child: TvFocusable(
          focusNode: filterController.playButtonFocusNode,
          onLeft: () => filterController.focusCurrentMatch(),
          onDown: () => filterController.focusProgressBar(),
          borderRadius: BorderRadius.circular(100),
          normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
          normalBorderColor: Colors.transparent,
          padding: const EdgeInsets.all(16),
          onTap: () {
            if (widget.youtubeId != null) {
              setState(() {
                _hasStarted = true;
                _isLoadingVideo = true;
              });
              _loadVideo(widget.youtubeId!, widget.offsetSeconds);
              isFullscreenNotifier.value = true;
            }
          },
          child: const Icon(
            Icons.play_arrow,
            size: 48,
            color: Colors.white,
          ),
        ),
      ),
    );



    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Focus(
        focusNode: _videoPlayerFocusNode,
        autofocus: true,
        onKeyEvent: (node, event) {
          final isDown = event is KeyDownEvent;
          final isRepeat = event is KeyRepeatEvent;

          if (isDown || isRepeat) {
            // DOWN: Focus progress bar (discrete only)
            if (isDown && event.logicalKey == LogicalKeyboardKey.arrowDown) {
              if (filterController.playButtonFocusNode.hasFocus ||
                  filterController.fullscreenButtonFocusNode.hasFocus) {
                filterController.focusProgressBar();
                return KeyEventResult.handled;
              } else if (!filterController.progressBarFocusNode.hasFocus) {
                setState(() => _showTvControls = true);
                filterController.focusProgressBar();
                return KeyEventResult.handled;
              }
            }
            // UP: Focus play/resume button (discrete only)
            if (isDown && event.logicalKey == LogicalKeyboardKey.arrowUp) {
              if (filterController.progressBarFocusNode.hasFocus ||
                  filterController.fullscreenButtonFocusNode.hasFocus) {
                filterController.focusPlayButton();
                return KeyEventResult.handled;
              } else if (!filterController.playButtonFocusNode.hasFocus) {
                setState(() => _showTvControls = true);
                filterController.focusPlayButton();
                return KeyEventResult.handled;
              }
            }
            if (isDown && event.logicalKey == LogicalKeyboardKey.keyF) {
              widget.onDoubleTap();
              return KeyEventResult.handled;
            }
            if (isDown &&
                (event.logicalKey == LogicalKeyboardKey.select ||
                    event.logicalKey == LogicalKeyboardKey.enter ||
                    event.logicalKey == LogicalKeyboardKey.space ||
                    event.logicalKey == LogicalKeyboardKey.gameButtonSelect ||
                    event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
              _toggleTvPlayback();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              if (filterController.fullscreenButtonFocusNode.hasFocus) {
                if (isDown) filterController.focusPlayButton();
                return KeyEventResult.handled;
              }
              if (filterController.playButtonFocusNode.hasFocus) {
                if (isDown) filterController.focusCurrentMatch();
                return KeyEventResult.handled;
              }
              _performProgressiveSeek(forward: false);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              // Suppress seek fall-through when overlay buttons have focus (including fullscreen where onRight is null)
              if (filterController.playButtonFocusNode.hasFocus) {
                if (isDown && !isFullscreenNotifier.value) {
                  filterController.focusFullscreenButton();
                }
                return KeyEventResult.handled;
              }
              if (filterController.fullscreenButtonFocusNode.hasFocus) {
                return KeyEventResult.handled;
              }
              _performProgressiveSeek(forward: true);
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: MouseRegion(key: const Key('video_player_mouse_region'),
          cursor: (_showTvControls || !_player.state.playing)
              ? SystemMouseCursors.basic
              : SystemMouseCursors.none,
          onHover: (event) {
            if (mounted && _player.state.playing) {
              if (!_showTvControls) {
                setState(() => _showTvControls = true);
              }
              _resetControlsTimer(seconds: 3);
            }
          },
          child: Stack(
            fit: StackFit.expand,
          children: [
            LayoutBuilder(
            builder: (context, constraints) {
              return Listener(
                behavior: HitTestBehavior.translucent,
                onPointerUp: (event) {
                  if (event.localPosition.dy < constraints.maxHeight - 80) {
                    if (Platform.isAndroid || Platform.isIOS) {
                      // On mobile, toggle immediately with 0ms delay!
                      _toggleTvPlayback();
                    } else {
                      if (_singleClickTimer != null && _singleClickTimer!.isActive) {
                        _singleClickTimer!.cancel();
                      } else {
                        // On desktop, tight 180ms window for double-click
                        _singleClickTimer = Timer(const Duration(milliseconds: 180), () {
                          _toggleTvPlayback();
                        });
                      }
                    }
                  }
                },
                child: GestureDetector(
                  // media_kit does not consume double taps by default, so this safely wins the arena
                  onDoubleTap: widget.onDoubleTap,
                  child: MaterialDesktopVideoControlsTheme(
                    normal: MaterialDesktopVideoControlsThemeData(
                      hideMouseOnControlsRemoval: true,
                      bufferingIndicatorBuilder: (context) => const SizedBox.shrink(),
                      topButtonBar: [
                        const Spacer(),
                        if (_availableStreams.isNotEmpty) _buildQualitySelector(),
                      ],
                      bottomButtonBar: [
                        const MaterialDesktopSkipPreviousButton(),
                        InstantPlayOrPauseButton(player: _player, enabled: !_isLoadingVideo),
                        const MaterialDesktopSkipNextButton(),
                        const MaterialDesktopVolumeButton(),
                        const MaterialDesktopPositionIndicator(),
                        const Spacer(),
                        const MaterialDesktopFullscreenButton(),
                      ],
                    ),
                    fullscreen: MaterialDesktopVideoControlsThemeData(
                      hideMouseOnControlsRemoval: true,
                      bufferingIndicatorBuilder: (context) => const SizedBox.shrink(),
                      topButtonBar: [
                        const Spacer(),
                        if (_availableStreams.isNotEmpty) _buildQualitySelector(),
                      ],
                      bottomButtonBar: [
                        const MaterialDesktopSkipPreviousButton(),
                        InstantPlayOrPauseButton(player: _player, enabled: !_isLoadingVideo),
                        const MaterialDesktopSkipNextButton(),
                        const MaterialDesktopVolumeButton(),
                        const MaterialDesktopPositionIndicator(),
                        const Spacer(),
                        const MaterialDesktopFullscreenButton(),
                      ],
                    ),
                    child: Platform.isAndroid
                        ? ColoredBox(
                            color: Colors.black,
                            child: Center(
                              child: AspectRatio(
                                key: const Key('android_video_aspect_ratio'),
                                aspectRatio: _videoAspectRatio,
                                child: NativeSurfaceView(
                                  player: _player,
                                  controls: NoVideoControls,
                                  onSurfaceCreated: _lifecycleCoordinator.onSurfaceCreated,
                                  onSurfaceChanged: _lifecycleCoordinator.onSurfaceChanged,
                                  onSurfaceDestroyed: _lifecycleCoordinator.onSurfaceDestroyed,
                                ),
                              ),
                            ),
                          )
                        : Video(controller: _controller!, controls: NoVideoControls),
                  ),
                ),
              );
            },
          ),

          if (!_hasStarted)
            Positioned.fill(child: thumbnailWidget),

          if (widget.resizingNotifier != null)
            ValueListenableBuilder<bool>(
              valueListenable: widget.resizingNotifier!,
              builder: (context, isResizing, _) {
                if (isResizing) {
                  return thumbnailWidget;
                }
                return const SizedBox.shrink();
              },
            ),

          if (_isLoadingVideo)
            Positioned.fill(
              child: Container(
                key: const Key('match_loading_overlay'),
                color: Colors.black,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (widget.imageUrl.isNotEmpty)
                      Image.network(
                        widget.imageUrl,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (context, error, stackTrace) => const SizedBox.shrink(),
                      ),
                    Container(
                      color: Colors.black.withValues(alpha: 0.5),
                    ),
                    const Center(
                      child: CircularProgressIndicator(
                        color: Color(0xFF0D7FF2),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          if (_isServerUnavailable)
            _buildServerSetupOverlay(),

          if (_errorMessage != null)
            Positioned.fill(
              child: Container(
                key: const Key('video_error_overlay'),
                padding: const EdgeInsets.all(24),
                color: Colors.black.withValues(alpha: 0.92),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E1E2E),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFFE53935),
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFFE53935).withValues(alpha: 0.3),
                            blurRadius: 16,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: Color(0xFFEF5350),
                                size: 28,
                              ),
                              const SizedBox(width: 12),
                              const Expanded(
                                child: Text(
                                  'Playback / Extraction Error',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SelectableText(
                            _errorMessage!,
                            style: const TextStyle(
                              color: Color(0xFFFFCDD2),
                              fontSize: 12,
                              fontFamily: 'monospace',
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              ElevatedButton.icon(
                                onPressed: () {
                                  setState(() {
                                    _errorMessage = null;
                                    _isLoadingVideo = true;
                                    _showTvControls = false;
                                  });
                                  _loadVideo(widget.youtubeId!, widget.offsetSeconds);
                                },
                                icon: const Icon(Icons.refresh_rounded, size: 18, color: Colors.white),
                                label: const Text('Retry Playback', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFE53935),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // TV Controls & Progress Bar Overlay
            if (!_isLoadingVideo && _errorMessage == null && (_showTvControls || !_player.state.playing)) ...[
              Builder(
                builder: (context) {
                  final isCompact = MediaQuery.sizeOf(context).width < 600;
                  final h = _player.state.height ?? _selectedStream?.height ?? 1080;
                  final badge = AndroidPlaybackPipeline.formatDiagnosticsBadge(
                    configuredPipeline: _effectiveAndroidPipeline,
                    hwdecCurrent: _activeHwdec,
                    currentVo: _activeVo,
                    videoCodec: _activeVideoCodec,
                    droppedFrames: _droppedFrames,
                    isAndroid: Platform.isAndroid,
                  );

                  return Positioned(
                    top: isCompact ? 8 : 20,
                    left: isCompact ? 12 : 24,
                    right: isCompact ? 12 : 24,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Container(
                          key: const Key("player_diagnostics_badge"),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: const Color(0xFF00E676).withValues(alpha: 0.5),
                              width: 1.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.6),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Color(0xFF00E676),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Color(0xFF00E676),
                                      blurRadius: 6,
                                      spreadRadius: 1,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                "${h}p",
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  fontFamily: "monospace",
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text("•", style: TextStyle(color: Colors.grey[500], fontSize: 12)),
                              const SizedBox(width: 6),
                              Text(
                                badge.codecLabel,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  fontFamily: "monospace",
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text("•", style: TextStyle(color: Colors.grey[500], fontSize: 12)),
                              const SizedBox(width: 6),
                              Text(
                                badge.decoderLabel,
                                style: TextStyle(
                                  color: badge.decoderLabel == 'SW'
                                      ? const Color(0xFFF59E0B)
                                      : const Color(0xFF00E676),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  fontFamily: "monospace",
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text("•", style: TextStyle(color: Colors.grey[500], fontSize: 12)),
                              const SizedBox(width: 6),
                              Text(
                                badge.voLabel,
                                style: TextStyle(
                                  color: Colors.grey[300],
                                  fontSize: 12,
                                  fontFamily: "monospace",
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text("•", style: TextStyle(color: Colors.grey[500], fontSize: 12)),
                              const SizedBox(width: 6),
                              Text(
                                badge.dropsLabel,
                                style: TextStyle(
                                  color: Colors.grey[400],
                                  fontSize: 12,
                                  fontFamily: "monospace",
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              Center(
                child: Builder(
                  builder: (context) {
                    final isCompact = MediaQuery.sizeOf(context).width < 600;
                    return ValueListenableBuilder<bool>(
                      valueListenable: isFullscreenNotifier,
                      builder: (context, isFullscreen, _) {
                        return TvFocusable(
                          key: const Key('tv_play_pause_button'),
                          focusNode: filterController.playButtonFocusNode,
                          onLeft: () => filterController.focusCurrentMatch(),
                          onRight: !isFullscreen
                              ? () => filterController.focusFullscreenButton()
                              : null,
                          onDown: () => filterController.focusProgressBar(),
                          borderRadius: BorderRadius.circular(100),
                          normalBackgroundColor: Colors.black.withValues(alpha: 0.65),
                          normalBorderColor: Colors.white24,
                          focusedBackgroundColor: const Color(0xFF0D7FF2),
                          focusedBorderColor: Colors.white,
                          focusedBorderWidth: 3.5,
                          scaleFactor: 1.15,
                          padding: EdgeInsets.all(isCompact ? 10 : 18),
                          onTap: _toggleTvPlayback,
                          child: StreamBuilder<bool>(
                            stream: _player.stream.playing,
                            initialData: _player.state.playing,
                            builder: (context, snapshot) {
                              final isPlaying = snapshot.data ?? false;
                              return Icon(
                                isPlaying ? Icons.pause : Icons.play_arrow,
                                color: Colors.white,
                                size: isCompact ? 32 : 44,
                              );
                            },
                          ),
                        );
                      },
                    );
                  },
                ),
              ),

              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Builder(
                  builder: (context) {
                    final isCompact = MediaQuery.sizeOf(context).width < 600;
                    return Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.85),
                            Colors.transparent,
                          ],
                        ),
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: isCompact ? 12 : 32,
                        vertical: isCompact ? 4 : 20,
                      ),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: isFullscreenNotifier,
                        builder: (context, isFullscreen, _) {
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: StreamBuilder<Duration>(
                    stream: _player.stream.position,
                    initialData: _player.state.position,
                    builder: (context, posSnapshot) {
                      final streamPos = _dragSeekPosition ?? _targetSeekPosition ?? (posSnapshot.data ?? Duration.zero);
                      final totalDuration = _effectiveDuration;
                      final hasMatchDuration = widget.matchDurationSeconds != null && widget.matchDurationSeconds! > 0;
                      final matchOffset = _matchOffset;

                      final elapsed = hasMatchDuration ? (streamPos - matchOffset) : streamPos;
                      final displayPosition = elapsed < Duration.zero ? Duration.zero : elapsed;

                      final totalMs = totalDuration.inMilliseconds;
                      final currentMs = displayPosition.inMilliseconds.clamp(0, totalMs > 0 ? totalMs : 1);
                      final progress = totalMs > 0 ? currentMs / totalMs : 0.0;
                      final isProgressFocused = filterController.progressBarFocusNode.hasFocus;

                      return TvFocusable(
                        focusNode: filterController.progressBarFocusNode,
                        onUp: () => filterController.focusPlayButton(),
                        onLeft: () => _performProgressiveSeek(forward: false),
                        onRight: () => _performProgressiveSeek(forward: true),
                        onTap: _toggleTvPlayback,
                        borderRadius: BorderRadius.circular(12),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        normalBackgroundColor: Colors.black.withValues(alpha: 0.5),
                        normalBorderColor: Colors.white10,
                        focusedBackgroundColor: Colors.black.withValues(alpha: 0.88),
                        focusedBorderColor: const Color(0xFF0D7FF2),
                        focusedBorderWidth: 3.0,
                        scaleFactor: 1.02,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_targetSeekPosition != null && _cumulativeSeekSeconds != 0)
                              Center(
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF0D7FF2),
                                    borderRadius: BorderRadius.circular(16),
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(0xFF0D7FF2).withValues(alpha: 0.6),
                                        blurRadius: 12,
                                        spreadRadius: 2,
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    '${_cumulativeSeekSeconds > 0 ? ">> +" : "<< "}${_formatSeekDelta(_cumulativeSeekSeconds)}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      fontFamily: "monospace",
                                    ),
                                  ),
                                ),
                              ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  key: const Key('progress_elapsed_time_text'),
                                  _formatDuration(displayPosition),
                                  style: TextStyle(
                                    color: isProgressFocused ? const Color(0xFF4FC3F7) : Colors.white,
                                    fontSize: isProgressFocused ? 15 : 14,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                                if (widget.isLive && (widget.matchDurationSeconds == null || widget.matchDurationSeconds! <= 0))
                                  Container(
                                    key: const Key('player_live_badge'),
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFE53935),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text(
                                      'LIVE',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 0.6,
                                      ),
                                    ),
                                  )
                                else
                                  Text(
                                    _formatDuration(totalDuration),
                                    style: TextStyle(
                                      color: Colors.grey[400],
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            LayoutBuilder(
                              builder: (context, barConstraints) {
                                final barWidth = barConstraints.maxWidth;
                                final dotDiameter = (_isDraggingProgress || isProgressFocused) ? 18.0 : 14.0;
                                final trackHeight = (_isDraggingProgress || isProgressFocused) ? 10.0 : 5.0;
                                final dotX = (progress * barWidth).clamp(0.0, barWidth);

                                void seekToFraction(double fraction) {
                                  final targetFraction = fraction.clamp(0.0, 1.0);
                                  final targetMs = (totalMs * targetFraction).round();
                                  final targetElapsed = Duration(milliseconds: targetMs);
                                  final newStreamPos = hasMatchDuration ? (matchOffset + targetElapsed) : targetElapsed;
                                  setState(() {
                                    _isDraggingProgress = true;
                                    _showTvControls = true;
                                    _dragSeekPosition = newStreamPos;
                                  });
                                }

                                void commitSeek() {
                                  if (_dragSeekPosition != null) {
                                    final seekTarget = _dragSeekPosition!;
                                    _logPlayer('[SEEK] Committing drag seek to ${seekTarget.inSeconds}s');
                                    _player.seek(seekTarget);
                                    widget.onSeek?.call(seekTarget);
                                    setState(() {
                                      _targetSeekPosition = seekTarget;
                                      _isDraggingProgress = false;
                                      _dragSeekPosition = null;
                                    });
                                    _seekCommitTimer?.cancel();
                                    _seekCommitTimer = Timer(const Duration(milliseconds: 500), () {
                                      if (mounted) {
                                        setState(() {
                                          _targetSeekPosition = null;
                                        });
                                      }
                                    });
                                  } else {
                                    setState(() {
                                      _isDraggingProgress = false;
                                    });
                                  }
                                  _resetControlsTimer(seconds: 3);
                                }

                                return GestureDetector(
                                  key: const Key('draggable_progress_bar'),
                                  behavior: HitTestBehavior.opaque,
                                  onHorizontalDragStart: (details) {
                                    _tvControlsTimer?.cancel();
                                    seekToFraction(details.localPosition.dx / barWidth);
                                  },
                                  onHorizontalDragUpdate: (details) {
                                    seekToFraction(details.localPosition.dx / barWidth);
                                  },
                                  onHorizontalDragEnd: (_) => commitSeek(),
                                  onHorizontalDragCancel: () => commitSeek(),
                                  onTapDown: (details) {
                                    _tvControlsTimer?.cancel();
                                    seekToFraction(details.localPosition.dx / barWidth);
                                    commitSeek();
                                  },
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: Container(
                                      height: 32, // Large touch/mouse target area
                                      alignment: Alignment.center,
                                      child: Stack(
                                        clipBehavior: Clip.none,
                                        alignment: Alignment.centerLeft,
                                        children: [
                                          // LinearProgressIndicator track (preserves E2E test tree invariants)
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(trackHeight / 2),
                                            child: SizedBox(
                                              width: barWidth,
                                              height: trackHeight,
                                              child: LinearProgressIndicator(
                                                value: progress.clamp(0.0, 1.0),
                                                minHeight: trackHeight,
                                                backgroundColor: Colors.white.withValues(alpha: 0.25),
                                                valueColor: AlwaysStoppedAnimation<Color>(
                                                  isProgressFocused ? const Color(0xFF4FC3F7) : const Color(0xFF0D7FF2),
                                                ),
                                              ),
                                            ),
                                          ),
                                          // Draggable Scrubber Dot
                                          Positioned(
                                            key: const Key('progress_bar_scrubber_dot'),
                                            left: (dotX - dotDiameter / 2).clamp(0.0, barWidth - dotDiameter),
                                            child: Container(
                                              width: dotDiameter,
                                              height: dotDiameter,
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                shape: BoxShape.circle,
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: (isProgressFocused ? const Color(0xFF4FC3F7) : const Color(0xFF0D7FF2))
                                                        .withValues(alpha: 0.8),
                                                    blurRadius: _isDraggingProgress ? 12 : 8,
                                                    spreadRadius: _isDraggingProgress ? 3 : 1.5,
                                                  ),
                                                  const BoxShadow(
                                                    color: Colors.black45,
                                                    blurRadius: 4,
                                                    offset: Offset(0, 2),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                            ),
                            if (!isFullscreen) ...[
                              SizedBox(width: isCompact ? 8 : 12),
                              TvFocusable(
                                key: const Key('tv_fullscreen_button'),
                                focusNode: filterController.fullscreenButtonFocusNode,
                                onLeft: () => filterController.focusPlayButton(),
                                onUp: () => filterController.focusPlayButton(),
                                onDown: () => filterController.focusProgressBar(),
                                borderRadius: BorderRadius.circular(10),
                                normalBackgroundColor: Colors.black.withValues(alpha: 0.55),
                                normalBorderColor: Colors.white24,
                                focusedBackgroundColor: const Color(0xFF0D7FF2),
                                focusedBorderColor: Colors.white,
                                focusedBorderWidth: 2.5,
                                scaleFactor: 1.08,
                                padding: EdgeInsets.all(isCompact ? 8 : 12),
                                onTap: () => filterController.enterFullscreen(),
                                child: Icon(
                                  Icons.fullscreen_rounded,
                                  color: Colors.white,
                                  size: isCompact ? 22 : 26,
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  );
                },
              ),
              ),
            ],
          ],
        ),
        ),
      ),
    );
  }


  Widget _buildServerSetupOverlay() {
    final proxy = ProxyDiscoveryService.instance;
    final status = _serverAvailability ?? StreamingServerAvailability.notInstalled;
    final proxyApkUrl = proxy.getProxyServerApkDownloadUrl();

    return Positioned.fill(
      child: Container(
        key: const Key('server_setup_overlay'),
        padding: const EdgeInsets.all(20),
        color: Colors.black.withValues(alpha: 0.94),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF38BDF8), width: 1.5),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF0D7FF2).withValues(alpha: 0.25),
                    blurRadius: 20,
                    spreadRadius: 4,
                  ),
                ],
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0284C7).withValues(alpha: 0.2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.dns_rounded, color: Color(0xFF38BDF8), size: 28),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Streaming Server Required',
                              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Google Play Store Compliant Architecture',
                              style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    status == StreamingServerAvailability.installedNotRunning
                        ? 'Your phone is away from home Wi-Fi and the local WTT Server companion app could not start automatically.'
                        : 'A companion WTT Streaming Server is required for local streaming on mobile network away from home Wi-Fi.',
                    style: const TextStyle(color: Color(0xFFCBD5E1), fontSize: 13, height: 1.4),
                  ),
                  const SizedBox(height: 20),

                  if (status == StreamingServerAvailability.installedNotRunning) ...[
                    ElevatedButton.icon(
                      icon: const Icon(Icons.rocket_launch_rounded, size: 20),
                      label: const Text('Start WTT Server on Phone'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0D7FF2),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: () async {
                        final ensured = await proxy.ensureBestServer(allowAutoStartLocal: true);
                        if ((ensured == StreamingServerAvailability.connectedLocalhost ||
                                ensured == StreamingServerAvailability.connectedLan) &&
                            mounted &&
                            widget.youtubeId != null) {
                          setState(() {
                            _isServerUnavailable = false;
                            _isLoadingVideo = true;
                          });
                          _loadVideo(widget.youtubeId!, widget.offsetSeconds);
                          return;
                        }
                        await proxy.launchServerCompanionApp();
                        for (int i = 0; i < 10; i++) {
                          await Future.delayed(const Duration(milliseconds: 500));
                          if (await proxy.isLocalhostServerRunning()) {
                            if (mounted && widget.youtubeId != null) {
                              setState(() {
                                _isServerUnavailable = false;
                                _isLoadingVideo = true;
                              });
                              _loadVideo(widget.youtubeId!, widget.offsetSeconds);
                              return;
                            }
                          }
                        }
                      },
                    ),
                  ] else ...[
                    ElevatedButton.icon(
                      icon: Icon(
                        proxyApkUrl != null ? Icons.download_rounded : Icons.open_in_browser_rounded,
                        size: 20,
                      ),
                      label: Text(
                        proxyApkUrl != null
                            ? 'Install Companion Server (Home Proxy)'
                            : 'Install Companion Server (GitHub Releases)',
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0D7FF2),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: () async {
                        await AppUpdateService.instance.launchDownload(
                          proxyApkUrl ?? proxy.getServerInstallGuideUrl(),
                        );
                      },
                    ),
                  ],

                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.wifi_find_rounded, size: 18),
                    label: const Text('Retry Home Wi-Fi Detection (PC / NAS)'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF38BDF8),
                      side: const BorderSide(color: Color(0xFF0284C7)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: () async {
                      if (mounted) {
                        setState(() {
                          _isServerUnavailable = false;
                          _isLoadingVideo = true;
                        });
                      }
                      await proxy.ensureBestServer();
                      if (widget.youtubeId != null) {
                        _loadVideo(widget.youtubeId!, widget.offsetSeconds);
                      }
                    },
                  ),

                  const SizedBox(height: 10),
                  TextButton.icon(
                    icon: const Icon(Icons.menu_book_rounded, size: 16),
                    label: const Text('How to Install Local Server on Phone'),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF94A3B8),
                    ),
                    onPressed: () {
                      AppUpdateService.instance.launchDownload(
                        proxy.getServerInstallGuideUrl(),
                      );
                    },
                  ),
                ],
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }

}
