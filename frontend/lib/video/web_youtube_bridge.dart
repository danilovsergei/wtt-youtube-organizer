import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../services/log_service.dart';
import 'web_iframe_messages.dart';

const _qualityLabels = <String, String>{
  'highres': '4K',
  'hd2160': '2160p',
  'hd1440': '1440p',
  'hd1080': '1080p',
  'hd720': '720p',
  'large': '480p',
  'medium': '360p',
  'small': '240p',
  'tiny': '144p',
};

/// Formats a YouTube IFrame `playbackQuality` code into a compact resolution label.
String formatYoutubeQuality(String? raw) {
  final key = raw?.trim().toLowerCase() ?? '';
  final mapped = _qualityLabels[key];
  if (mapped != null) return mapped;
  if (key.startsWith('hd')) {
    final height = int.tryParse(key.substring(2));
    if (height != null && height > 0) return '${height}p';
  }
  return 'Auto';
}

/// Parsed diagnostic event from a raw YouTube IFrame `postMessage` payload.
class WebIframeRawEvent {
  final int? rawErrorCode;
  final bool autoplayBlocked;

  const WebIframeRawEvent({this.rawErrorCode, this.autoplayBlocked = false});
}

/// Extracts raw `PlayerError` codes (e.g. `153`) and `AutoplayBlocked` events
/// that `youtube_player_iframe` otherwise collapses to `unknown` or drops.
WebIframeRawEvent? parseWebIframeMessage(
  String raw, {
  String? expectedPlayerId,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    // Non-JSON window.postMessage payloads from browser extensions or Flutter.
    return null;
  }
  if (decoded is! Map) return null;
  final playerId = decoded['playerId'];
  if (playerId is! String || playerId.isEmpty) return null;
  if (expectedPlayerId != null && playerId != expectedPlayerId) return null;

  if (decoded.containsKey('PlayerError')) {
    final value = decoded['PlayerError'];
    final code = value is num
        ? value.toInt()
        : int.tryParse(value?.toString() ?? '');
    if (code == null || code <= 0) return null;
    return WebIframeRawEvent(rawErrorCode: code);
  }
  if (decoded.containsKey('AutoplayBlocked')) {
    return const WebIframeRawEvent(autoplayBlocked: true);
  }
  return null;
}

/// Structured user-facing error details for the Web player overlay.
class WebYoutubeErrorInfo {
  final String title;
  final String hint;
  final int? code;

  const WebYoutubeErrorInfo({
    required this.title,
    required this.hint,
    this.code,
  });
}

/// Maps a [YoutubeError] (plus optional raw iframe error code) to clear copy.
WebYoutubeErrorInfo describeWebYoutubeError(
  YoutubeError error, {
  int? rawCode,
}) {
  final validRaw = (rawCode != null && rawCode > 0) ? rawCode : null;
  final isKnownError =
      error != YoutubeError.unknown && error != YoutubeError.none;
  // Known enum errors carry the authoritative YouTube code; rawCode only
  // refines unknown codes (such as Error 153) so stale raw messages cannot
  // mislabel a later known error.
  final effectiveCode = isKnownError
      ? (error.code > 0 ? error.code : validRaw)
      : validRaw;
  if (!isKnownError && effectiveCode == 152) {
    return const WebYoutubeErrorInfo(
      title: 'YouTube embed error (Error 152)',
      hint:
          'YouTube rejected embedded playback for this video or client origin. Try Retry, Show YouTube to inspect the code, or Open on YouTube.',
      code: 152,
    );
  }
  if (!isKnownError && effectiveCode == 153) {
    return const WebYoutubeErrorInfo(
      title: 'YouTube embed configuration error (Error 153)',
      hint:
          'Your browser or privacy extension blocked the Referer header required by YouTube embeds. Try disabling strict referrer blocking or open the video on YouTube.',
      code: 153,
    );
  }
  switch (error) {
    case YoutubeError.html5Error:
      return WebYoutubeErrorInfo(
        title:
            'YouTube HTML5 player failed to load this video (Error ${effectiveCode ?? error.code})',
        hint:
            'Often caused by a temporary YouTube glitch, ad-blocker/privacy extension, or browser media error. Try Retry, Show YouTube to inspect YouTube\'s message, or Open on YouTube.',
        code: effectiveCode,
      );
    case YoutubeError.notEmbeddable:
    case YoutubeError.sameAsNotEmbeddable:
      return WebYoutubeErrorInfo(
        title:
            'Embedded playback is disabled for this video (Error ${effectiveCode ?? error.code})',
        hint:
            'YouTube or the uploader restricted embedding for this stream. Watch it directly on YouTube.',
        code: effectiveCode,
      );
    case YoutubeError.videoNotFound:
    case YoutubeError.cannotFindVideo:
      return WebYoutubeErrorInfo(
        title:
            'Video unavailable on YouTube (Error ${effectiveCode ?? error.code})',
        hint: 'The video may be private, removed, or temporarily unavailable.',
        code: effectiveCode,
      );
    case YoutubeError.invalidParam:
      return WebYoutubeErrorInfo(
        title: 'Invalid YouTube video ID (Error ${effectiveCode ?? 2})',
        hint: 'This match entry has an invalid video link.',
        code: effectiveCode,
      );
    case YoutubeError.none:
    case YoutubeError.unknown:
      final suffix = effectiveCode != null ? ' (Error $effectiveCode)' : '';
      return WebYoutubeErrorInfo(
        title: 'YouTube playback failed$suffix',
        hint:
            'Try Retry, Show YouTube to view YouTube\'s message, or Open on YouTube.',
        code: effectiveCode,
      );
  }
}

/// Builds a direct YouTube watch URL anchored to the match start offset.
Uri buildYoutubeWatchUri(String videoId, int offsetSeconds) {
  final clamped = offsetSeconds < 0 ? 0 : offsetSeconds;
  return Uri.https('www.youtube.com', '/watch', {
    'v': videoId,
    if (clamped > 0) 't': '${clamped}s',
  });
}

/// Heuristic detector for active YouTube ad playback using signals already
/// exposed by `youtube_player_iframe` (`videoId`, `duration`, `currentTime`).
bool isLikelyYoutubeAd({
  required String? expectedVideoId,
  required String? activeVideoId,
  required Duration streamDuration,
  required Duration? position,
  required int matchOffsetSeconds,
  required int? matchDurationSeconds,
  required bool isPlaying,
}) {
  if (expectedVideoId == null || expectedVideoId.isEmpty) return false;
  final active = activeVideoId?.trim() ?? '';
  // Signal 1: YouTube switched the active videoId to an ad video.
  if (active.isNotEmpty && active != expectedVideoId) return true;
  if (!isPlaying) return false;

  final clampedOffset = matchOffsetSeconds < 0 ? 0 : matchOffsetSeconds;
  final expectedMinStreamSeconds = clampedOffset + (matchDurationSeconds ?? 0);
  final durSec = streamDuration.inSeconds;
  // Signal 2: Short ad duration compared to a full WTT match/stream.
  if (durSec > 0 && durSec <= 180 && expectedMinStreamSeconds >= 300) {
    return true;
  }
  // Signal 3: Playing timestamp dropped well below the match start offset.
  if (position != null &&
      clampedOffset >= 30 &&
      position.inSeconds < clampedOffset - 15 &&
      (position.inSeconds <= 180 ||
          (matchDurationSeconds != null && matchDurationSeconds > 0))) {
    return true;
  }
  return false;
}

/// Tracks YouTube ad signals and temporary overlay pass-through suppression.
class WebAdPlaybackTracker {
  String? _activeVideoId;
  Duration _reportedDuration = Duration.zero;
  Duration? _reportedPosition;
  bool _adDetected = false;
  bool _suppressed = false;
  bool? _directAdShowing;

  bool get isAdDetected => _adDetected;
  bool get isPassThroughActive => _adDetected && !_suppressed;

  void reset() {
    _activeVideoId = null;
    _reportedDuration = Duration.zero;
    _reportedPosition = null;
    _adDetected = false;
    _suppressed = false;
    _directAdShowing = null;
  }

  /// Applies an authoritative ad-state signal (e.g., from YouTube's DOM
  /// `#movie_player` `ad-showing` class) and returns true if
  /// [isPassThroughActive] changed.
  bool setDirectAdState(bool isAd) {
    final wasPassThrough = isPassThroughActive;
    _directAdShowing = isAd;
    _adDetected = isAd;
    if (!isAd) {
      _suppressed = false;
    }
    return isPassThroughActive != wasPassThrough;
  }

  void dismissPassThrough() {
    if (_adDetected) {
      _suppressed = true;
    }
  }

  /// Updates the latest playback signals and returns true if
  /// [isPassThroughActive] changed.
  bool update({
    required String? expectedVideoId,
    required int matchOffsetSeconds,
    required int? matchDurationSeconds,
    required bool isPlaying,
    String? activeVideoId,
    Duration? reportedDuration,
    Duration? reportedPosition,
  }) {
    final wasPassThrough = isPassThroughActive;
    final normalizedId = activeVideoId?.trim() ?? '';
    if (normalizedId.isNotEmpty) {
      final wasAdId =
          _activeVideoId != null &&
          _activeVideoId!.isNotEmpty &&
          _activeVideoId != expectedVideoId;
      if (wasAdId && normalizedId == expectedVideoId) {
        // Drop stale ad position and short duration so returning to the match
        // does not keep Signal 2/3 pass-through stuck.
        _reportedPosition = null;
        if (_reportedDuration.inSeconds <= 180) {
          _reportedDuration = Duration.zero;
        }
      } else if (normalizedId != _activeVideoId &&
          normalizedId != expectedVideoId) {
        _suppressed = false;
      }
      _activeVideoId = normalizedId;
    }
    if (reportedDuration != null && reportedDuration > Duration.zero) {
      if (_reportedDuration > Duration.zero &&
          _reportedDuration.inSeconds <= 180 &&
          reportedDuration.inSeconds > 180) {
        _reportedPosition = null;
      }
      _reportedDuration = reportedDuration;
    }
    if (reportedPosition != null) {
      _reportedPosition = reportedPosition;
    }

    // Keep authoritative DOM ad detection from fighting playback heuristics.
    if (_directAdShowing != null) {
      _adDetected = _directAdShowing!;
    } else {
      // Keep Signal 2/3 sticky while paused once an ad is already active so
      // pausing an ad never slams our overlay back over YouTube's controls.
      _adDetected = isLikelyYoutubeAd(
        expectedVideoId: expectedVideoId,
        activeVideoId: _activeVideoId,
        streamDuration: _reportedDuration,
        position: _reportedPosition,
        matchOffsetSeconds: matchOffsetSeconds,
        matchDurationSeconds: matchDurationSeconds,
        isPlaying: isPlaying || _adDetected,
      );
    }
    if (!_adDetected) {
      _suppressed = false;
    }
    return isPassThroughActive != wasPassThrough;
  }
}

/// Extended bridge capability exposed when the host WebView runs directly
/// inside `youtube.com/embed` (Android), enabling native quality selection,
/// exact `ad-showing` detection, and in-place match switching.
abstract class DirectYoutubeControlBridge implements WebYoutubeBridge {
  Stream<List<String>> get availableQualitiesStream;
  Stream<bool> get adStateStream;
  List<String> get availableQualities;
  String get preferredQuality;
  Future<void> setPreferredQuality(String quality);
}

/// Abstraction over the YouTube IFrame controller so widget tests can drive
/// playback state, position updates, quality changes, errors, and seeks.
abstract class WebYoutubeBridge {
  String? get playerId;
  bool get showYoutubeControls;
  Stream<PlayerState> get playerStateStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<String> get videoIdStream;
  Stream<YoutubeError> get errorStream;
  Stream<String?> get playbackQualityStream;
  Stream<String> get rawIframeMessageStream;
  void setShowYoutubeControls(bool show);
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  });
  Future<void> cueVideoById({required String videoId, double startSeconds = 0});
  Future<void> seekTo({required double seconds, bool allowSeekAhead = true});
  Future<void> playVideo();
  Future<void> pauseVideo();
  Future<void> mute();
  Future<void> unMute();
  Future<void> setVolume(int volume);
  Widget buildPlayer(BuildContext context);
  void dispose();
}

/// Filtered incremental emissions produced by [YoutubeValueFilter].
class YoutubeValueDelta {
  final PlayerState? state;
  final Duration? duration;
  final String? videoId;
  final YoutubeError? error;
  final String? playbackQuality;

  const YoutubeValueDelta({
    this.state,
    this.duration,
    this.videoId,
    this.error,
    this.playbackQuality,
  });

  bool get isEmpty =>
      state == null &&
      duration == null &&
      videoId == null &&
      error == null &&
      playbackQuality == null;
}

/// Snapshots `YoutubePlayerController.value` across match switches so sticky
/// fields from the previous video (error, playing state, duration, quality) are
/// never replayed onto the next video, while genuine repeat errors still fire.
class YoutubeValueFilter {
  String? _expectedVideoId;
  String? _previousVideoId;
  bool _awaitingNewVideo = false;
  bool _awaitingQuality = false;
  PlayerState? _lastState;
  Duration? _lastDuration;
  YoutubeError? _lastError;
  String? _lastQuality;
  String? _lastVideoId;

  void onLoadVideo(String videoId, {required YoutubePlayerValue currentValue}) {
    _expectedVideoId = videoId;
    _previousVideoId = currentValue.metaData.videoId;
    _awaitingNewVideo = true;
    _awaitingQuality = true;
    _lastState = currentValue.playerState;
    _lastDuration = currentValue.metaData.duration;
    _lastError = currentValue.error;
    _lastQuality = currentValue.playbackQuality;
    _lastVideoId = currentValue.metaData.videoId;
  }

  YoutubeValueDelta process(YoutubePlayerValue value) {
    final videoId = value.metaData.videoId;
    final matchesExpected =
        _expectedVideoId != null && videoId == _expectedVideoId;
    final isStalePreviousVideo =
        _previousVideoId != null &&
        _previousVideoId!.isNotEmpty &&
        _previousVideoId != _expectedVideoId &&
        videoId == _previousVideoId;
    final isAdVideo =
        videoId.isNotEmpty &&
        _expectedVideoId != null &&
        videoId != _expectedVideoId &&
        !isStalePreviousVideo;
    final isPrePlayNewState =
        videoId.isEmpty &&
        (value.playerState == PlayerState.unStarted ||
            value.playerState == PlayerState.buffering ||
            value.playerState == PlayerState.cued);
    final wasAwaiting = _awaitingNewVideo;
    if (_awaitingNewVideo &&
        (matchesExpected || isPrePlayNewState || isAdVideo)) {
      _awaitingNewVideo = false;
    }

    PlayerState? stateOut;
    final isStaleTerminalOrPlay =
        _awaitingNewVideo &&
        !matchesExpected &&
        (value.playerState == PlayerState.playing ||
            value.playerState == PlayerState.ended);
    if (!isStaleTerminalOrPlay &&
        (value.playerState != _lastState ||
            (wasAwaiting &&
                (matchesExpected || isAdVideo) &&
                value.playerState == PlayerState.playing))) {
      stateOut = value.playerState;
    }

    Duration? durationOut;
    if (value.metaData.duration != _lastDuration &&
        (!_awaitingNewVideo || matchesExpected || isAdVideo)) {
      durationOut = value.metaData.duration;
    }

    String? videoIdOut;
    if (videoId.isNotEmpty &&
        !isStalePreviousVideo &&
        (videoId != _lastVideoId ||
            (wasAwaiting && (matchesExpected || isAdVideo)))) {
      videoIdOut = videoId;
    }

    final sameMetaAndState =
        value.playerState == _lastState &&
        videoId == _lastVideoId &&
        value.metaData.duration == _lastDuration;
    YoutubeError? errorOut;
    if (value.error != _lastError) {
      // youtube_player_iframe does not update metaData.videoId on onError, so
      // any genuinely new non-none error must surface even while awaiting.
      if (value.error != YoutubeError.none || !_awaitingNewVideo) {
        errorOut = value.error;
      }
    } else if (!wasAwaiting &&
        !_awaitingNewVideo &&
        matchesExpected &&
        value.error != YoutubeError.none &&
        sameMetaAndState) {
      errorOut = value.error;
    }

    String? qualityOut;
    final incomingQuality = value.playbackQuality;
    if (incomingQuality != null && incomingQuality.isNotEmpty) {
      final changed =
          incomingQuality != _lastQuality &&
          (!_awaitingQuality || matchesExpected);
      if (changed || (_awaitingQuality && matchesExpected)) {
        qualityOut = incomingQuality;
        _awaitingQuality = false;
      }
    }

    _lastState = value.playerState;
    _lastDuration = value.metaData.duration;
    _lastError = value.error;
    _lastQuality = value.playbackQuality;
    _lastVideoId = videoId;

    return YoutubeValueDelta(
      state: stateOut,
      duration: durationOut,
      videoId: videoIdOut,
      error: errorOut,
      playbackQuality: qualityOut,
    );
  }
}

class YoutubeIframeBridge implements WebYoutubeBridge {
  static int _nextControllerKey = 0;

  late String _controllerKey;
  late YoutubePlayerController _controller;
  bool _showYoutubeControls = false;
  bool _disposed = false;
  final YoutubeValueFilter _filter = YoutubeValueFilter();
  final StreamController<PlayerState> _stateController =
      StreamController<PlayerState>.broadcast();
  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<String> _videoIdController =
      StreamController<String>.broadcast();
  final StreamController<YoutubeError> _errorController =
      StreamController<YoutubeError>.broadcast();
  final StreamController<String?> _qualityController =
      StreamController<String?>.broadcast();
  StreamSubscription<YoutubePlayerValue>? _valueSub;
  StreamSubscription<YoutubeVideoState>? _positionSub;

  YoutubeIframeBridge() {
    _attachNewController(showControls: false);
  }

  void _attachNewController({required bool showControls}) {
    _controllerKey = 'wtt_${_nextControllerKey++}';
    _controller = YoutubePlayerController(
      key: _controllerKey,
      onWebResourceError: (error) => LogService.instance.log(
        '[WTT_WEB_PLAYER] webview_error mainFrame=${error.isForMainFrame} '
        'type=${error.errorType} code=${error.errorCode} '
        'desc=${error.description} url=${error.url}',
      ),
      params: YoutubePlayerParams(
        showControls: showControls,
        showFullscreenButton: false,
        mute: false,
        strictRelatedVideos: true,
        enableKeyboard: false,
        pointerEvents: PointerEvents.auto,
      ),
    );
    // Use controller.listen() instead of controller.stream directly so the
    // controller's internal _value stays updated across metaData updates.
    _valueSub = _controller.listen(
      (value) {
        final delta = _filter.process(value);
        // Emit videoId and duration before state so single-delta ad updates
        // classify the ad before _onPlayerStateChanged reacts to playing/ended.
        if (delta.videoId != null && !_videoIdController.isClosed) {
          _videoIdController.add(delta.videoId!);
        }
        if (delta.duration != null && !_durationController.isClosed) {
          _durationController.add(delta.duration!);
        }
        if (delta.state != null && !_stateController.isClosed) {
          _stateController.add(delta.state!);
        }
        if (delta.error != null && !_errorController.isClosed) {
          _errorController.add(delta.error!);
        }
        if (delta.playbackQuality != null && !_qualityController.isClosed) {
          _qualityController.add(delta.playbackQuality);
        }
      },
      onError: (Object error) => LogService.instance.log(
        '[WTT_WEB_PLAYER] value stream error: $error',
      ),
    );
    _positionSub = _controller.videoStateStream.listen(
      (state) {
        if (!_positionController.isClosed) {
          _positionController.add(state.position);
        }
      },
      onError: (Object error) => LogService.instance.log(
        '[WTT_WEB_PLAYER] position stream error: $error',
      ),
    );
  }

  @override
  String? get playerId => 'Youtube$_controllerKey';

  @override
  bool get showYoutubeControls => _showYoutubeControls;

  void _closeController(YoutubePlayerController controller) {
    unawaited(
      controller.close().timeout(const Duration(seconds: 2)).catchError((
        Object error,
      ) {
        // Upstream youtube_player_iframe-5.2.2 close() awaits stopVideo() -> isReady
        // (which can stall if swapped before onReady), and youtube_player_iframe_web-3.1.3
        // treats removeJavaScriptChannel as a no-op so window.onMessage listeners stay
        // attached until tab close. Timeout prevents hanging futures; removing hd1080
        // auto-lock limits swap frequency to explicit user toggles.
        LogService.instance.log('[WTT_WEB_PLAYER] close error: $error');
      }),
    );
  }

  @override
  void setShowYoutubeControls(bool show) {
    if (_disposed || show == _showYoutubeControls) return;
    _showYoutubeControls = show;
    _valueSub?.cancel();
    _positionSub?.cancel();
    final oldController = _controller;
    _attachNewController(showControls: show);
    _closeController(oldController);
  }

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<String> get videoIdStream => _videoIdController.stream;

  @override
  Stream<YoutubeError> get errorStream => _errorController.stream;

  @override
  Stream<String?> get playbackQualityStream => _qualityController.stream;

  @override
  Stream<String> get rawIframeMessageStream => watchWebIframeMessages();

  @override
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  }) {
    _filter.onLoadVideo(videoId, currentValue: _controller.value);
    return _controller.loadVideoById(
      videoId: videoId,
      startSeconds: startSeconds,
    );
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double startSeconds = 0,
  }) {
    _filter.onLoadVideo(videoId, currentValue: _controller.value);
    return _controller.cueVideoById(
      videoId: videoId,
      startSeconds: startSeconds,
    );
  }

  @override
  Future<void> seekTo({required double seconds, bool allowSeekAhead = true}) {
    return _controller.seekTo(seconds: seconds, allowSeekAhead: allowSeekAhead);
  }

  @override
  Future<void> playVideo() => _controller.playVideo();

  @override
  Future<void> pauseVideo() => _controller.pauseVideo();

  @override
  Future<void> mute() => _controller.mute();

  @override
  Future<void> unMute() => _controller.unMute();

  @override
  Future<void> setVolume(int volume) => _controller.setVolume(volume);

  @override
  Widget buildPlayer(BuildContext context) => YoutubePlayer(
    key: ValueKey(_controllerKey),
    controller: _controller,
    enableFullScreenOnVerticalDrag: false,
    backgroundColor: Colors.black,
  );

  @override
  void dispose() {
    _disposed = true;
    _valueSub?.cancel();
    _positionSub?.cancel();
    _stateController.close();
    _positionController.close();
    _durationController.close();
    _videoIdController.close();
    _errorController.close();
    _qualityController.close();
    _closeController(_controller);
  }
}
