/// Pure helpers for classifying MPV log/error events and detecting silent load failures.
class PlaybackFailureGuard {
  const PlaybackFailureGuard._();

  static final RegExp _urlPattern = RegExp(r'https?://\S+');
  static final RegExp _http403Token = RegExp(r'\b403\b');

  static bool _containsHttp403Status(String input) {
    final lower = input.replaceAll(_urlPattern, ' ').toLowerCase();
    return lower.contains('http error 403') ||
        _http403Token.hasMatch(lower) ||
        lower.contains('forbidden');
  }

  /// Returns true when an MPV log entry reports an HTTP 403 Forbidden error.
  static bool isHttp403Log(String prefix, String text) {
    final p = prefix.toLowerCase();
    final t = text.toLowerCase();
    if (t.contains('http error 403')) return true;
    final fromHttpLayer = p == 'ffmpeg' || p == 'stream' || p == 'lavf';
    return fromHttpLayer && _containsHttp403Status(text);
  }

  /// Returns true when an MPV error string indicates the stream could not be opened.
  static bool isFatalOpenError(String error) {
    final lower = error.toLowerCase();
    return lower.contains('failed to open') || lower.contains('loading failed');
  }

  /// Returns true if [error] directly mentions 403/Forbidden or correlates with
  /// a recent HTTP 403 MPV log within [window].
  static bool shouldTrigger403Retry({
    required String error,
    required DateTime? lastHttp403LogAt,
    required DateTime now,
    Duration window = const Duration(seconds: 5),
  }) {
    if (_containsHttp403Status(error)) {
      return true;
    }
    if (isFatalOpenError(error) && lastHttp403LogAt != null) {
      final diff = now.difference(lastHttp403LogAt);
      return !diff.isNegative && diff <= window;
    }
    return false;
  }

  /// Detects a failed load before dismissing the loading overlay so a 0s stuck screen is avoided.
  static bool didLoadFailWithoutPlayback({
    required bool hadOpenFailure,
    required Duration duration,
    required Duration position,
    required bool hasVideoTrack,
  }) {
    if (hadOpenFailure) return true;
    return duration <= Duration.zero && position <= Duration.zero && !hasVideoTrack;
  }
}
