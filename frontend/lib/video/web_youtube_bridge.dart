import 'dart:async';

import 'package:flutter/material.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../services/log_service.dart';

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

/// Returns true for 1080p and higher so background 480p->720p ramps do not
/// prematurely re-lock YouTube's quality menu before the user picks 1080p.
bool isHighDefYoutubeQuality(String? raw) {
  final key = raw?.trim().toLowerCase() ?? '';
  if (key == 'highres') return true;
  if (key.startsWith('hd')) {
    final height = int.tryParse(key.substring(2));
    return height != null && height >= 1080;
  }
  return false;
}

/// Abstraction over the YouTube IFrame controller so widget tests can drive
/// playback state, position updates, quality changes, errors, and seeks.
abstract class WebYoutubeBridge {
  Stream<PlayerState> get playerStateStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<YoutubeError> get errorStream;
  Stream<String?> get playbackQualityStream;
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
  final YoutubeError? error;
  final String? playbackQuality;

  const YoutubeValueDelta({
    this.state,
    this.duration,
    this.error,
    this.playbackQuality,
  });

  bool get isEmpty =>
      state == null &&
      duration == null &&
      error == null &&
      playbackQuality == null;
}

/// Snapshots `YoutubePlayerController.value` across match switches so sticky
/// fields from the previous video (error, playing state, duration, quality) are
/// never replayed onto the next video, while genuine repeat errors still fire.
class YoutubeValueFilter {
  String? _expectedVideoId;
  bool _awaitingNewVideo = false;
  bool _awaitingQuality = false;
  PlayerState? _lastState;
  Duration? _lastDuration;
  YoutubeError? _lastError;
  String? _lastQuality;
  String? _lastVideoId;

  void onLoadVideo(String videoId, {required YoutubePlayerValue currentValue}) {
    _expectedVideoId = videoId;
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
    final isPrePlayNewState =
        videoId.isEmpty &&
        (value.playerState == PlayerState.unStarted ||
            value.playerState == PlayerState.buffering ||
            value.playerState == PlayerState.cued);
    final wasAwaiting = _awaitingNewVideo;
    if (_awaitingNewVideo && (matchesExpected || isPrePlayNewState)) {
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
                matchesExpected &&
                value.playerState == PlayerState.playing))) {
      stateOut = value.playerState;
    }

    Duration? durationOut;
    if (value.metaData.duration != _lastDuration &&
        (!_awaitingNewVideo || matchesExpected)) {
      durationOut = value.metaData.duration;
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
      error: errorOut,
      playbackQuality: qualityOut,
    );
  }
}

class YoutubeIframeBridge implements WebYoutubeBridge {
  final YoutubePlayerController _controller;
  final YoutubeValueFilter _filter = YoutubeValueFilter();
  final StreamController<PlayerState> _stateController =
      StreamController<PlayerState>.broadcast();
  final StreamController<Duration> _durationController =
      StreamController<Duration>.broadcast();
  final StreamController<YoutubeError> _errorController =
      StreamController<YoutubeError>.broadcast();
  final StreamController<String?> _qualityController =
      StreamController<String?>.broadcast();
  StreamSubscription<YoutubePlayerValue>? _valueSub;

  YoutubeIframeBridge()
    : _controller = YoutubePlayerController(
        params: const YoutubePlayerParams(
          // Keep YouTube's native gear menu available when unlocked while
          // preventing iframe-only fullscreen or F-key hijacking.
          showControls: true,
          showFullscreenButton: false,
          mute: false,
          strictRelatedVideos: true,
          enableKeyboard: false,
          pointerEvents: PointerEvents.auto,
        ),
      ) {
    // Use controller.listen() instead of controller.stream directly so the
    // controller's internal _value stays updated across metaData updates.
    _valueSub = _controller.listen(
      (value) {
        final delta = _filter.process(value);
        if (delta.state != null && !_stateController.isClosed) {
          _stateController.add(delta.state!);
        }
        if (delta.duration != null && !_durationController.isClosed) {
          _durationController.add(delta.duration!);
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
  }

  @override
  Stream<PlayerState> get playerStateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream =>
      _controller.videoStateStream.map((state) => state.position);

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<YoutubeError> get errorStream => _errorController.stream;

  @override
  Stream<String?> get playbackQualityStream => _qualityController.stream;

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
  Widget buildPlayer(BuildContext context) =>
      YoutubePlayer(controller: _controller);

  @override
  void dispose() {
    _valueSub?.cancel();
    _stateController.close();
    _durationController.close();
    _errorController.close();
    _qualityController.close();
    unawaited(
      _controller.close().catchError((Object error) {
        // Iframe may already be detached or never reached onReady during dispose.
        LogService.instance.log('[WTT_WEB_PLAYER] close error: $error');
      }),
    );
  }
}
