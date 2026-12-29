import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../services/log_service.dart';
import 'web_youtube_bridge.dart';

const String kAndroidYoutubeAppOrigin = 'https://io.github.danilovsergei.wtt';
const String kAndroidYoutubeHost = 'https://www.youtube.com';
const String _kJsChannelName = 'WttAndroidYoutube';

String _safeInlineJson(Object value) =>
    jsonEncode(value).replaceAll('</', r'<\/');

/// Builds the direct top-level `https://www.youtube.com/embed/<videoId>` URI
/// loaded with `Referer: kAndroidYoutubeAppOrigin` so JS runs in YouTube's own
/// origin (enabling direct `#movie_player` quality control, exact `ad-showing`
/// detection, and in-place match switching without Error 152-4 / 153).
Uri buildAndroidYoutubeEmbedUri({
  required String videoId,
  required double startSeconds,
  required bool showControls,
  required bool autoPlay,
  String appOrigin = kAndroidYoutubeAppOrigin,
}) {
  final safeStart = startSeconds.isFinite && startSeconds >= 0
      ? startSeconds.floor()
      : 0;
  final params = <String, String>{
    'autoplay': autoPlay ? '1' : '0',
    'controls': showControls ? '1' : '0',
    'disablekb': '1',
    'enablejsapi': '1',
    'fs': '0',
    'hl': 'en',
    'iv_load_policy': '3',
    'modestbranding': '1',
    'origin': appOrigin,
    'playsinline': '1',
    'rel': '0',
    if (safeStart >= 1) 'start': '$safeStart',
  };
  return Uri(
    scheme: 'https',
    host: 'www.youtube.com',
    pathSegments: ['embed', videoId],
    queryParameters: params,
  );
}

/// Builds the idempotent main-world script injected into top-level
/// `youtube.com/embed/*` pages on Android WebView.
String buildAndroidYoutubeInjectionScript({
  required String playerId,
  required String initialPreferredQuality,
  bool hideYoutubeChrome = true,
}) {
  final jsPlayerId = _safeInlineJson(playerId);
  final jsInitialPref = _safeInlineJson(initialPreferredQuality);
  final jsHideChrome = hideYoutubeChrome ? 'true' : 'false';

  return '''(function() {
  var playerId = $jsPlayerId;
  if (window.__wttBridgeId === playerId) return;
  if (typeof window.__wttCleanup === 'function') {
    try { window.__wttCleanup(); } catch (e) {}
  }
  window.__wttBridgeId = playerId;
  window.__wttPreferredQuality = $jsInitialPref || 'best';

  function setRootFlag(cls, active) {
    try {
      var root = document.documentElement;
      if (!root || !root.classList) return;
      if (active) root.classList.add(cls);
      else root.classList.remove(cls);
    } catch (e) {}
  }

  var hideChrome = $jsHideChrome;
  setRootFlag('wtt-hide-chrome', hideChrome);
  var styleId = 'wtt-hide-yt-chrome';
  var existingStyle = document.getElementById(styleId);
  if (hideChrome) {
    if (!existingStyle) {
      var st = document.createElement('style');
      st.id = styleId;
      st.textContent =
        'html.wtt-hide-chrome, html.wtt-hide-chrome body { margin: 0 !important; padding: 0 !important; overflow: hidden !important; background: #000 !important; }' +
        'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #movie_player:not(.ad-showing):not(.ad-interrupting) > :not(.html5-video-container):not(.ytp-error):not(.ytp-caption-window-container):not(.video-ads),' +
        'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #player-controls,' +
        'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) .ytPlayerControlsContainerHost,' +
        'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #bottom-sheet-wrapper {' +
        '  visibility: hidden !important; opacity: 0 !important; pointer-events: none !important;' +
        '}';
      (document.head || document.documentElement).appendChild(st);
    }
  } else if (existingStyle && existingStyle.parentNode) {
    existingStyle.parentNode.removeChild(existingStyle);
  }

  var QUALITY_LADDER = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  var player = null;
  var bootTimer = null;
  var syncTimer = null;
  var adObserver = null;
  var bootTicks = 0;
  var lastAdState = null;
  var lastQualitiesKey = '';
  var lastState = null;
  var lastQuality = '';
  var lastErrorCode = null;
  var listenersAttached = false;

  function postEvent(payload) {
    try {
      payload.playerId = playerId;
      $_kJsChannelName.postMessage(JSON.stringify(payload));
    } catch (e) {}
  }

  function safeGetState(p) {
    try {
      return (p && typeof p.getPlayerState === 'function') ? p.getPlayerState() : -1;
    } catch (e) { return -1; }
  }

  function safeGetDuration(p) {
    try {
      var d = (p && typeof p.getDuration === 'function') ? p.getDuration() : 0;
      return (typeof d === 'number' && isFinite(d) && d > 0) ? d : 0;
    } catch (e) { return 0; }
  }

  function safeGetVideoId(p) {
    try {
      var data = (p && typeof p.getVideoData === 'function') ? p.getVideoData() : null;
      return (data && typeof data.video_id === 'string') ? data.video_id : '';
    } catch (e) { return ''; }
  }

  function safeGetQuality(p) {
    try {
      var q = (p && typeof p.getPlaybackQuality === 'function') ? p.getPlaybackQuality() : '';
      return (typeof q === 'string') ? q : '';
    } catch (e) { return ''; }
  }

  function safeGetQualityLevels(p) {
    try {
      if (!p || typeof p.getAvailableQualityLevels !== 'function') return [];
      var raw = p.getAvailableQualityLevels();
      if (!Array.isArray(raw)) return [];
      var seen = {};
      var out = [];
      for (var i = 0; i < raw.length; i++) {
        var q = String(raw[i] || '').trim().toLowerCase();
        if (!q || q === 'auto' || q === 'unknown' || seen[q]) continue;
        seen[q] = true;
        out.push(q);
      }
      return out;
    } catch (e) { return []; }
  }

  function isAdShowing(p) {
    try {
      return !!(p && p.classList && (p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting')));
    } catch (e) { return false; }
  }

  function pickTargetQuality(levels, pref) {
    if (!Array.isArray(levels) || levels.length === 0) return null;
    if (!pref || pref === 'best') return levels[0];
    var prefIdx = QUALITY_LADDER.indexOf(pref);
    if (prefIdx === -1) return levels[0];
    for (var i = prefIdx; i < QUALITY_LADDER.length; i++) {
      if (levels.indexOf(QUALITY_LADDER[i]) !== -1) return QUALITY_LADDER[i];
    }
    return levels[0];
  }

  window.__wttApplyQuality = function(pref) {
    if (typeof pref === 'string' && pref.trim().length > 0) {
      window.__wttPreferredQuality = pref.trim().toLowerCase();
    }
    var p = player || document.getElementById('movie_player');
    if (!p || isAdShowing(p)) return;
    try {
      var targetPref = window.__wttPreferredQuality || 'best';
      if (targetPref === 'auto') {
        if (typeof p.setPlaybackQualityRange === 'function') {
          p.setPlaybackQualityRange('tiny', 'highres');
        }
        if (typeof p.setPlaybackQuality === 'function') {
          p.setPlaybackQuality('default');
        }
        return;
      }
      var levels = safeGetQualityLevels(p);
      var target = pickTargetQuality(levels, targetPref) || (targetPref === 'best' ? 'hd2160' : targetPref);
      if (typeof p.setPlaybackQualityRange === 'function') {
        p.setPlaybackQualityRange(target, target);
      }
      if (typeof p.setPlaybackQuality === 'function') {
        p.setPlaybackQuality(target);
      }
    } catch (e) {}
  };

  window.__wttLoadVideo = function(videoId, startSeconds, autoPlay) {
    var p = player || document.getElementById('movie_player');
    if (!p) return false;
    try {
      // Reset per-video dedup state so the new match always re-emits its
      // quality ladder, ad state, and any repeat error code.
      lastQualitiesKey = '';
      lastAdState = null;
      lastErrorCode = null;
      setRootFlag('wtt-error-active', false);
      lastQuality = '';
      lastState = null;
      var args = { videoId: String(videoId), startSeconds: Number(startSeconds) || 0 };
      if (autoPlay && typeof p.loadVideoById === 'function') {
        p.loadVideoById(args);
      } else if (typeof p.cueVideoById === 'function') {
        p.cueVideoById(args);
      }
      var ad = isAdShowing(p);
      emitAdState(ad);
      if (!ad) {
        window.__wttApplyQuality(window.__wttPreferredQuality);
      }
      emitQualities(p);
      return true;
    } catch (e) {
      return false;
    }
  };

  window.__wttCleanup = function() {
    if (bootTimer !== null) { clearInterval(bootTimer); bootTimer = null; }
    if (syncTimer !== null) { clearInterval(syncTimer); syncTimer = null; }
    if (adObserver) { try { adObserver.disconnect(); } catch (e) {} adObserver = null; }
  };

  function detectRenderedErrorCode() {
    try {
      var nodes = document.querySelectorAll('.ytp-error-content-wrap-subreason, .ytp-error, yt-interstitial-view-model');
      for (var i = 0; i < nodes.length; i++) {
        var el = nodes[i];
        // Skip unrendered / collapsed stale nodes; do not check computed
        // visibility because our own chrome-hide rule sets visibility:hidden
        // on #player-controls until wtt-error-active flips true.
        if (!el || el.getClientRects().length === 0) continue;
        var st = window.getComputedStyle ? window.getComputedStyle(el) : null;
        if (st && st.display === 'none') continue;
        var text = el.textContent || '';
        var match = /Error\\s*code\\s*:\\s*(\\d+)/i.exec(text);
        if (match) return parseInt(match[1], 10);
      }
      return null;
    } catch (e) { return null; }
  }

  function emitAdState(ad) {
    setRootFlag('wtt-ad-active', ad);
    if (ad === lastAdState) return;
    var wasAd = lastAdState === true;
    lastAdState = ad;
    postEvent({ AdState: ad });
    if (wasAd && !ad) {
      window.__wttApplyQuality(window.__wttPreferredQuality);
    }
  }

  function emitQualities(p) {
    var levels = safeGetQualityLevels(p);
    var key = levels.join(',');
    if (levels.length > 0 && key !== lastQualitiesKey) {
      lastQualitiesKey = key;
      postEvent({ AvailableQualities: levels });
      if (!isAdShowing(p) && window.__wttPreferredQuality && window.__wttPreferredQuality !== 'auto') {
        window.__wttApplyQuality(window.__wttPreferredQuality);
      }
    }
    return levels;
  }

  function emitState(p, state) {
    lastState = state;
    if (state === 1) {
      setRootFlag('wtt-error-active', false);
    }
    postEvent({
      StateChange: state,
      duration: safeGetDuration(p),
      videoId: safeGetVideoId(p),
      quality: safeGetQuality(p)
    });
  }

  function attachPlayer(p) {
    player = p;
    if (!listenersAttached && typeof p.addEventListener === 'function') {
      listenersAttached = true;
      window.__wttOnState = function(s) {
        if (window.__wttBridgeId !== playerId) return;
        emitState(p, s);
        emitQualities(p);
        if (s === 1 && !isAdShowing(p) && window.__wttPreferredQuality && window.__wttPreferredQuality !== 'auto') {
          window.__wttApplyQuality(window.__wttPreferredQuality);
        }
        if (s === 1) {
          setRootFlag('wtt-error-active', false);
        }
      };
      window.__wttOnQuality = function(q) {
        if (window.__wttBridgeId !== playerId) return;
        lastQuality = String(q || '');
        postEvent({ PlaybackQualityChange: lastQuality });
      };
      window.__wttOnError = function(code) {
        if (window.__wttBridgeId !== playerId) return;
        lastErrorCode = code;
        setRootFlag('wtt-error-active', true);
        postEvent({ PlayerError: code });
      };
      window.__wttOnAutoplayBlocked = function(event) {
        if (window.__wttBridgeId !== playerId) return;
        postEvent({ AutoplayBlocked: (event && event.data !== undefined) ? event.data : true });
      };
      try { p.addEventListener('onStateChange', '__wttOnState'); } catch (e) {}
      try { p.addEventListener('onPlaybackQualityChange', '__wttOnQuality'); } catch (e) {}
      try { p.addEventListener('onError', '__wttOnError'); } catch (e) {}
      try { p.addEventListener('onAutoplayBlocked', '__wttOnAutoplayBlocked'); } catch (e) {}
    }

    if (typeof MutationObserver !== 'undefined' && !adObserver) {
      adObserver = new MutationObserver(function() {
        emitAdState(isAdShowing(p));
      });
      try {
        adObserver.observe(p, { attributes: true, attributeFilter: ['class'] });
      } catch (e) {}
    }

    var initState = safeGetState(p);
    var initQuality = safeGetQuality(p);
    var initLevels = safeGetQualityLevels(p);
    var initAd = isAdShowing(p);
    lastState = initState;
    lastQuality = initQuality;
    lastAdState = initAd;
    setRootFlag('wtt-ad-active', initAd);
    lastQualitiesKey = initLevels.join(',');

    postEvent({
      Ready: true,
      StateChange: initState,
      duration: safeGetDuration(p),
      videoId: safeGetVideoId(p),
      quality: initQuality,
      AvailableQualities: initLevels,
      AdState: initAd
    });

    if (!initAd) {
      window.__wttApplyQuality(window.__wttPreferredQuality);
    }

    syncTimer = setInterval(function() {
      if (window.__wttBridgeId !== playerId) {
        window.__wttCleanup();
        return;
      }
      var ad = isAdShowing(p);
      emitAdState(ad);
      emitQualities(p);
      var state = safeGetState(p);
      if (state !== lastState) {
        emitState(p, state);
      }
      var quality = safeGetQuality(p);
      if (quality && quality !== lastQuality) {
        lastQuality = quality;
        postEvent({ PlaybackQualityChange: quality });
      }
      if (state === 1) {
        try {
          postEvent({
            VideoState: {
              currentTime: p.getCurrentTime(),
              loadedFraction: typeof p.getVideoLoadedFraction === 'function' ? p.getVideoLoadedFraction() : 0
            }
          });
        } catch (e) {}
      }
      var renderedCode = detectRenderedErrorCode();
      if (renderedCode !== null && renderedCode !== lastErrorCode) {
        lastErrorCode = renderedCode;
        setRootFlag('wtt-error-active', true);
        postEvent({ PlayerError: renderedCode });
      }
    }, 250);
  }

  bootTimer = setInterval(function() {
    bootTicks++;
    var p = document.getElementById('movie_player');
    if (p && typeof p.getPlayerState === 'function') {
      clearInterval(bootTimer);
      bootTimer = null;
      attachPlayer(p);
      return;
    }
    var renderedCode = detectRenderedErrorCode();
    if (renderedCode !== null && renderedCode !== lastErrorCode) {
      lastErrorCode = renderedCode;
      setRootFlag('wtt-error-active', true);
      postEvent({ PlayerError: renderedCode });
      clearInterval(bootTimer);
      bootTimer = null;
      return;
    }
    if (bootTicks >= 60) {
      clearInterval(bootTimer);
      bootTimer = null;
    }
  }, 100);
})();''';
}

/// Returns true only for HTTPS top-level YouTube embed URIs.
bool isAllowedAndroidYoutubeEmbedUri(Uri uri) {
  if (uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  final isYoutubeHost =
      host == 'www.youtube.com' || host == 'www.youtube-nocookie.com';
  return isYoutubeHost && uri.path.startsWith('/embed/');
}

/// Navigation guard for direct top-level YouTube embed pages on Android.
NavigationDecision decideAndroidYoutubeNavigation(
  String url, {
  required bool isMainFrame,
}) {
  // Subframes include YouTube's inner resources and ad frames.
  if (!isMainFrame) return NavigationDecision.navigate;
  final uri = Uri.tryParse(url);
  if (uri != null && isAllowedAndroidYoutubeEmbedUri(uri)) {
    return NavigationDecision.navigate;
  }
  return NavigationDecision.prevent;
}

/// Structured result parsed from a single Android WebView JS channel message.
class AndroidYoutubeMessageResult {
  final bool ready;
  final Duration? position;
  final YoutubeValueDelta? delta;
  final YoutubeError? directError;
  final List<String>? availableQualities;
  final bool? adShowing;
  final String? rawMessage;

  const AndroidYoutubeMessageResult({
    this.ready = false,
    this.position,
    this.delta,
    this.directError,
    this.availableQualities,
    this.adShowing,
    this.rawMessage,
  });
}

/// Decodes and filters JS channel payloads from [buildAndroidYoutubeInjectionScript].
class AndroidWebViewYoutubeMessageHandler {
  final String playerId;
  final YoutubeValueFilter _filter = YoutubeValueFilter();
  YoutubePlayerValue _lastValue = YoutubePlayerValue();

  AndroidWebViewYoutubeMessageHandler({required this.playerId});

  void onLoadVideo(String videoId) {
    final prev = _lastValue;
    _lastValue = YoutubePlayerValue(
      playerState: prev.playerState,
      playbackQuality: prev.playbackQuality,
      error: YoutubeError.none,
      metaData: prev.metaData,
    );
    _filter.onLoadVideo(videoId, currentValue: _lastValue);
  }

  AndroidYoutubeMessageResult? handleMessage(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      // Ignore malformed payloads from the WebView JS channel.
      return null;
    }
    if (decoded is! Map) return null;
    if (decoded['playerId'] != playerId) return null;

    var ready = false;
    Duration? position;
    String? rawMessage;
    YoutubeError? directError;
    List<String>? availableQualities;
    bool? adShowing;

    PlayerState? nextState;
    Duration? nextDuration;
    String? nextVideoId;
    String? nextQuality;
    YoutubeError? nextFilterError;
    var hasDeltaCandidate = false;

    if (decoded.containsKey('Ready')) {
      ready = true;
      final quality = decoded['quality'];
      if (quality is String && quality.isNotEmpty) {
        nextQuality = quality;
        hasDeltaCandidate = true;
      }
    }

    if (decoded.containsKey('AvailableQualities')) {
      final rawList = decoded['AvailableQualities'];
      if (rawList is List) {
        final seen = <String>{};
        final cleaned = <String>[];
        for (final item in rawList) {
          if (item is! String) continue;
          final normalized = item.trim().toLowerCase();
          if (normalized.isEmpty ||
              normalized == 'auto' ||
              normalized == 'unknown' ||
              !seen.add(normalized)) {
            continue;
          }
          cleaned.add(normalized);
        }
        availableQualities = cleaned;
      }
    }

    if (decoded.containsKey('AdState')) {
      final rawAd = decoded['AdState'];
      if (rawAd is bool) {
        adShowing = rawAd;
      }
    }

    if (decoded.containsKey('StateChange')) {
      hasDeltaCandidate = true;
      final stateCode = decoded['StateChange'];
      final playerState = PlayerState.values.firstWhere(
        (s) => s.code == stateCode,
        orElse: () => PlayerState.unknown,
      );
      nextState = playerState;
      final durationRaw = decoded['duration'];
      if (durationRaw is num && durationRaw.isFinite && durationRaw > 0) {
        nextDuration = Duration(milliseconds: (durationRaw * 1000).truncate());
      }
      final videoIdRaw = decoded['videoId'];
      if (videoIdRaw is String) {
        nextVideoId = videoIdRaw;
      }
      final qualityRaw = decoded['quality'];
      if (qualityRaw is String && qualityRaw.isNotEmpty) {
        nextQuality = qualityRaw;
      }
      if (playerState == PlayerState.playing) {
        nextFilterError = YoutubeError.none;
      }
    }

    if (decoded.containsKey('VideoState')) {
      final rawState = decoded['VideoState'];
      final Object? stateMap = rawState is String
          ? _tryDecodeMap(rawState)
          : rawState;
      if (stateMap is Map) {
        final currentTime = stateMap['currentTime'];
        if (currentTime is num && currentTime.isFinite && currentTime >= 0) {
          position = Duration(milliseconds: (currentTime * 1000).truncate());
        }
      }
    }

    if (decoded.containsKey('PlaybackQualityChange')) {
      final quality = decoded['PlaybackQualityChange'];
      if (quality is String && quality.isNotEmpty) {
        nextQuality = quality;
        hasDeltaCandidate = true;
      }
    }

    if (decoded.containsKey('PlayerError')) {
      final rawCode = decoded['PlayerError'];
      final int? code = rawCode is num
          ? rawCode.toInt()
          : int.tryParse(rawCode?.toString() ?? '');
      if (code != null && code > 0) {
        rawMessage = raw;
        // Emit PlayerError directly rather than routing through YoutubeValueFilter
        // so repeat Error 152/153 events on Retry or consecutive failing matches
        // are never suppressed as sticky prior-load errors.
        directError = YoutubeError.values.firstWhere(
          (e) => e.code == code,
          orElse: () => YoutubeError.unknown,
        );
      }
    }

    if (decoded.containsKey('AutoplayBlocked')) {
      rawMessage = raw;
    }

    YoutubeValueDelta? delta;
    if (hasDeltaCandidate) {
      final prevMeta = _lastValue.metaData;
      final nextValue = YoutubePlayerValue(
        playerState: nextState ?? _lastValue.playerState,
        playbackQuality: nextQuality ?? _lastValue.playbackQuality,
        error: nextFilterError ?? _lastValue.error,
        metaData: YoutubeMetaData(
          videoId: nextVideoId ?? prevMeta.videoId,
          duration: nextDuration ?? prevMeta.duration,
        ),
      );
      _lastValue = nextValue;
      final processed = _filter.process(nextValue);
      if (!processed.isEmpty) {
        delta = processed;
      }
    }

    if (!ready &&
        position == null &&
        delta == null &&
        directError == null &&
        availableQualities == null &&
        adShowing == null &&
        rawMessage == null) {
      return null;
    }
    return AndroidYoutubeMessageResult(
      ready: ready,
      position: position,
      delta: delta,
      directError: directError,
      availableQualities: availableQualities,
      adShowing: adShowing,
      rawMessage: rawMessage,
    );
  }

  Map<Object?, Object?>? _tryDecodeMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}

/// Minimal WebView surface contract used by [AndroidWebViewYoutubeBridge].
abstract class AndroidYoutubeWebViewSurface {
  Future<void> loadRequest(Uri uri, {Map<String, String> headers = const {}});
  Future<void> runJavaScript(String javaScript);
  Future<Object> runJavaScriptReturningResult(String javaScript);
  void stopAndCleanup();
  Widget buildWidget({Key? key});
}

typedef AndroidYoutubeWebViewSurfaceFactory =
    AndroidYoutubeWebViewSurface Function({
      required void Function(String message) onJsMessage,
      required NavigationDecision Function(String url, bool isMainFrame)
      onNavigationRequest,
      required void Function(String url) onPageFinished,
      required void Function(
        bool? isForMainFrame,
        String description,
        int errorCode,
        String? url,
      )
      onWebResourceError,
    });

class _FlutterWebViewYoutubeSurface implements AndroidYoutubeWebViewSurface {
  final WebViewController _controller;

  _FlutterWebViewYoutubeSurface({
    required void Function(String message) onJsMessage,
    required NavigationDecision Function(String url, bool isMainFrame)
    onNavigationRequest,
    required void Function(String url) onPageFinished,
    required void Function(
      bool? isForMainFrame,
      String description,
      int errorCode,
      String? url,
    )
    onWebResourceError,
  }) : _controller = WebViewController() {
    _controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..enableZoom(false)
      ..addJavaScriptChannel(
        _kJsChannelName,
        onMessageReceived: (message) => onJsMessage(message.message),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              onNavigationRequest(request.url, request.isMainFrame),
          onPageFinished: onPageFinished,
          onWebResourceError: (error) => onWebResourceError(
            error.isForMainFrame,
            error.description,
            error.errorCode,
            error.url,
          ),
        ),
      );

    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      unawaited(
        platform.setMediaPlaybackRequiresUserGesture(false).catchError((
          Object error,
        ) {
          LogService.instance.log(
            '[WTT_WEB_PLAYER] setMediaPlaybackRequiresUserGesture error: $error',
          );
        }),
      );
      unawaited(
        platform
            .setInsetsForWebContentToIgnore(const [
              AndroidWebViewInsets.systemBars,
              AndroidWebViewInsets.displayCutout,
            ])
            .catchError((Object error) {
              LogService.instance.log(
                '[WTT_WEB_PLAYER] setInsetsForWebContentToIgnore error: $error',
              );
            }),
      );
    }
  }

  @override
  Future<void> loadRequest(Uri uri, {Map<String, String> headers = const {}}) =>
      _controller.loadRequest(uri, headers: headers);

  @override
  Future<void> runJavaScript(String javaScript) =>
      _controller.runJavaScript(javaScript);

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) =>
      _controller.runJavaScriptReturningResult(javaScript);

  @override
  void stopAndCleanup() {
    unawaited(
      _controller
          .runJavaScript(
            'try{if(typeof window.__wttCleanup==="function")window.__wttCleanup();'
            'var p=document.getElementById("movie_player");'
            'if(p&&p.stopVideo)p.stopVideo();'
            'if(p&&p.destroy)p.destroy();}catch(e){}',
          )
          .catchError((Object _) {
            // Controller may already be detached during view swap/teardown.
          }),
    );
    unawaited(
      _controller.removeJavaScriptChannel(_kJsChannelName).catchError((
        Object _,
      ) {
        // Ignore teardown errors on already-detached WebViews.
      }),
    );
    unawaited(
      _controller
          .loadHtmlString(
            '<!DOCTYPE html><html><body style="background:#000"></body></html>',
          )
          .catchError((Object _) {
            // Stop orphaned timers/audio even if player never finished boot.
          }),
    );
  }

  @override
  Widget buildWidget({Key? key}) =>
      WebViewWidget(key: key, controller: _controller);
}

AndroidYoutubeWebViewSurface _createDefaultSurface({
  required void Function(String message) onJsMessage,
  required NavigationDecision Function(String url, bool isMainFrame)
  onNavigationRequest,
  required void Function(String url) onPageFinished,
  required void Function(
    bool? isForMainFrame,
    String description,
    int errorCode,
    String? url,
  )
  onWebResourceError,
}) => _FlutterWebViewYoutubeSurface(
  onJsMessage: onJsMessage,
  onNavigationRequest: onNavigationRequest,
  onPageFinished: onPageFinished,
  onWebResourceError: onWebResourceError,
);

/// Direct top-level `youtube.com/embed` Android WebView bridge implementing
/// [DirectYoutubeControlBridge] for native quality selection, exact
/// `ad-showing` detection, and in-place match switching.
class AndroidWebViewYoutubeBridge implements DirectYoutubeControlBridge {
  static int _nextControllerKey = 0;

  final AndroidYoutubeWebViewSurfaceFactory _surfaceFactory;
  final Duration _readyTimeout;

  late String _controllerKey;
  late String _widgetKey;
  late AndroidYoutubeWebViewSurface _surface;
  late AndroidWebViewYoutubeMessageHandler _messageHandler;
  Completer<void> _readyCompleter = Completer<void>();
  int _controllerGen = 0;
  int _loadSeq = 0;
  bool _hasLoadedEmbedPage = false;
  String? _activeEmbedVideoId;
  bool _showYoutubeControls = false;
  bool _disposed = false;
  List<String> _availableQualities = const [];
  String _preferredQuality;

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
  final StreamController<String> _rawMessageController =
      StreamController<String>.broadcast();
  final StreamController<List<String>> _availableQualitiesController =
      StreamController<List<String>>.broadcast();
  final StreamController<bool> _adStateController =
      StreamController<bool>.broadcast();

  AndroidWebViewYoutubeBridge({String initialPreferredQuality = 'best'})
    : _surfaceFactory = _createDefaultSurface,
      _readyTimeout = const Duration(seconds: 7),
      _preferredQuality = initialPreferredQuality.trim().isNotEmpty
          ? initialPreferredQuality.trim().toLowerCase()
          : 'best' {
    _attachNewController(showControls: false);
  }

  @visibleForTesting
  AndroidWebViewYoutubeBridge.forTesting({
    required AndroidYoutubeWebViewSurfaceFactory surfaceFactory,
    Duration readyTimeout = const Duration(seconds: 7),
    String initialPreferredQuality = 'best',
  }) : _surfaceFactory = surfaceFactory,
       _readyTimeout = readyTimeout,
       _preferredQuality = initialPreferredQuality.trim().isNotEmpty
           ? initialPreferredQuality.trim().toLowerCase()
           : 'best' {
    _attachNewController(showControls: false);
  }

  void _rotateMessageEpoch() {
    _controllerKey = 'wtt_android_${_nextControllerKey++}';
    _messageHandler = AndroidWebViewYoutubeMessageHandler(
      playerId: _controllerKey,
    );
  }

  void _resetEmbedLoadLatch() {
    _hasLoadedEmbedPage = false;
    _activeEmbedVideoId = null;
    // Rotate playerId so late JS channel events from the dying embed page
    // cannot complete the next load's latch or flash stale errors.
    _rotateMessageEpoch();
    final prev = _readyCompleter;
    if (!prev.isCompleted) {
      prev.completeError(StateError('Embed page reset before Ready'));
    }
    final fresh = Completer<void>();
    fresh.future.ignore();
    _readyCompleter = fresh;
  }

  void _dispatchMessage(String raw) {
    final result = _messageHandler.handleMessage(raw);
    if (result == null) return;
    if (result.ready && !_readyCompleter.isCompleted) {
      _readyCompleter.complete();
    }
    if (result.rawMessage != null && !_rawMessageController.isClosed) {
      _rawMessageController.add(result.rawMessage!);
    }
    if (result.availableQualities != null) {
      _availableQualities = result.availableQualities!;
      if (!_availableQualitiesController.isClosed) {
        _availableQualitiesController.add(_availableQualities);
      }
    }
    if (result.adShowing != null && !_adStateController.isClosed) {
      _adStateController.add(result.adShowing!);
    }
    final delta = result.delta;
    if (delta != null) {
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
    }
    if (result.position != null && !_positionController.isClosed) {
      _positionController.add(result.position!);
    }
    if (result.directError != null) {
      if (!_readyCompleter.isCompleted) {
        // Pre-Ready fatal error (e.g. .ytp-error before #movie_player mounted):
        // clear latch so Retry / next match performs a fresh loadRequest.
        _resetEmbedLoadLatch();
      }
      if (!_errorController.isClosed) {
        _errorController.add(result.directError!);
      }
    }
  }

  void _attachNewController({required bool showControls}) {
    final gen = ++_controllerGen;
    _widgetKey = 'wtt_android_view_$gen';
    _hasLoadedEmbedPage = false;
    _activeEmbedVideoId = null;
    _availableQualities = const [];
    _rotateMessageEpoch();
    final ready = Completer<void>();
    ready.future.ignore();
    _readyCompleter = ready;

    _surface = _surfaceFactory(
      onJsMessage: (message) {
        if (_disposed || gen != _controllerGen) return;
        _dispatchMessage(message);
      },
      onNavigationRequest: (url, isMainFrame) =>
          decideAndroidYoutubeNavigation(url, isMainFrame: isMainFrame),
      onPageFinished: (url) {
        if (_disposed || gen != _controllerGen) return;
        final uri = Uri.tryParse(url);
        if (uri == null || !isAllowedAndroidYoutubeEmbedUri(uri)) return;
        final activeVideoId = _activeEmbedVideoId;
        if (activeVideoId == null ||
            uri.pathSegments.length != 2 ||
            uri.pathSegments[0] != 'embed' ||
            uri.pathSegments[1] != activeVideoId) {
          return;
        }
        final script = buildAndroidYoutubeInjectionScript(
          playerId: _controllerKey,
          initialPreferredQuality: _preferredQuality,
          hideYoutubeChrome: !showControls,
        );
        unawaited(
          _surface.runJavaScript(script).catchError((Object error) {
            LogService.instance.log('[WTT_WEB_PLAYER] inject error: $error');
          }),
        );
      },
      onWebResourceError: (isForMainFrame, description, errorCode, url) {
        if (_disposed || gen != _controllerGen) return;
        LogService.instance.log(
          '[WTT_WEB_PLAYER] webview_error mainFrame=$isForMainFrame '
          'code=$errorCode desc=$description url=$url',
        );
        if (isForMainFrame == true) {
          _resetEmbedLoadLatch();
        }
      },
    );
  }

  Future<void> _loadOrSwitchVideo({
    required String videoId,
    required double startSeconds,
    required bool autoPlay,
  }) async {
    final seq = ++_loadSeq;
    _messageHandler.onLoadVideo(videoId);
    _availableQualities = const [];
    if (!_availableQualitiesController.isClosed) {
      _availableQualitiesController.add(_availableQualities);
    }
    final safeStart = startSeconds.isFinite && startSeconds >= 0
        ? startSeconds
        : 0.0;

    if (!_hasLoadedEmbedPage) {
      _hasLoadedEmbedPage = true;
      _activeEmbedVideoId = videoId;
      final gen = _controllerGen;
      final embedUri = buildAndroidYoutubeEmbedUri(
        videoId: videoId,
        startSeconds: safeStart,
        showControls: _showYoutubeControls,
        autoPlay: autoPlay,
      );
      try {
        await _surface.loadRequest(
          embedUri,
          headers: const {'Referer': '$kAndroidYoutubeAppOrigin/'},
        );
      } catch (error) {
        LogService.instance.log('[WTT_WEB_PLAYER] loadRequest error: $error');
        if (!_disposed && gen == _controllerGen && seq == _loadSeq) {
          _resetEmbedLoadLatch();
        }
      }
      return;
    }

    final gen = _controllerGen;
    final ready = _readyCompleter;
    try {
      await ready.future.timeout(_readyTimeout);
    } catch (error) {
      LogService.instance.log('[WTT_WEB_PLAYER] ready wait failed: $error');
      if (!_disposed && gen == _controllerGen && seq == _loadSeq) {
        // Recover from a wedged pre-Ready page by falling back to a fresh loadRequest.
        _resetEmbedLoadLatch();
        await _loadOrSwitchVideo(
          videoId: videoId,
          startSeconds: safeStart,
          autoPlay: autoPlay,
        );
      }
      return;
    }
    if (_disposed || gen != _controllerGen || seq != _loadSeq) return;
    final jsId = jsonEncode(videoId);
    try {
      final result = await _surface.runJavaScriptReturningResult(
        '(function(){return !!(window.__wttLoadVideo&&window.__wttLoadVideo($jsId,$safeStart,$autoPlay));})()',
      );
      final switched = result == true || result.toString() == 'true';
      if (!switched && !_disposed && gen == _controllerGen && seq == _loadSeq) {
        _resetEmbedLoadLatch();
        await _loadOrSwitchVideo(
          videoId: videoId,
          startSeconds: safeStart,
          autoPlay: autoPlay,
        );
      }
    } catch (error) {
      LogService.instance.log(
        '[WTT_WEB_PLAYER] in-place switch failed: $error',
      );
      if (!_disposed && gen == _controllerGen && seq == _loadSeq) {
        _resetEmbedLoadLatch();
        await _loadOrSwitchVideo(
          videoId: videoId,
          startSeconds: safeStart,
          autoPlay: autoPlay,
        );
      }
    }
  }

  Future<void> _runWhenReady(String script, {bool gateByLoadSeq = true}) async {
    final gen = _controllerGen;
    final seq = _loadSeq;
    final ready = _readyCompleter;
    try {
      await ready.future.timeout(_readyTimeout);
    } catch (error) {
      LogService.instance.log('[WTT_WEB_PLAYER] ready wait failed: $error');
      return;
    }
    if (_disposed ||
        gen != _controllerGen ||
        (gateByLoadSeq && seq != _loadSeq)) {
      return;
    }
    await _surface.runJavaScript(script);
  }

  @override
  String? get playerId => _controllerKey;

  @override
  bool get showYoutubeControls => _showYoutubeControls;

  @override
  List<String> get availableQualities => _availableQualities;

  @override
  String get preferredQuality => _preferredQuality;

  @override
  void setShowYoutubeControls(bool show) {
    if (_disposed || show == _showYoutubeControls) return;
    _showYoutubeControls = show;
    final oldSurface = _surface;
    final oldReady = _readyCompleter;
    if (!oldReady.isCompleted) oldReady.complete();
    _attachNewController(showControls: show);
    oldSurface.stopAndCleanup();
  }

  @override
  Future<void> setPreferredQuality(String quality) {
    final normalized = quality.trim().isNotEmpty
        ? quality.trim().toLowerCase()
        : 'best';
    _preferredQuality = normalized;
    final jsPref = jsonEncode(normalized);
    return _runWhenReady(
      'try{window.__wttApplyQuality&&window.__wttApplyQuality($jsPref);}catch(e){}',
      gateByLoadSeq: false,
    );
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
  Stream<String> get rawIframeMessageStream => _rawMessageController.stream;

  @override
  Stream<List<String>> get availableQualitiesStream =>
      _availableQualitiesController.stream;

  @override
  Stream<bool> get adStateStream => _adStateController.stream;

  @override
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  }) => _loadOrSwitchVideo(
    videoId: videoId,
    startSeconds: startSeconds,
    autoPlay: true,
  );

  @override
  Future<void> cueVideoById({
    required String videoId,
    double startSeconds = 0,
  }) => _loadOrSwitchVideo(
    videoId: videoId,
    startSeconds: startSeconds,
    autoPlay: false,
  );

  @override
  Future<void> seekTo({required double seconds, bool allowSeekAhead = true}) {
    final safeSeconds = seconds.isFinite && seconds >= 0 ? seconds : 0.0;
    return _runWhenReady(
      'try{var p=document.getElementById("movie_player");'
      'if(p&&p.seekTo)p.seekTo($safeSeconds,$allowSeekAhead);}catch(e){}',
    );
  }

  @override
  Future<void> playVideo() => _runWhenReady(
    'try{var p=document.getElementById("movie_player");'
    'if(p&&p.playVideo)p.playVideo();}catch(e){}',
  );

  @override
  Future<void> pauseVideo() => _runWhenReady(
    'try{var p=document.getElementById("movie_player");'
    'if(p&&p.pauseVideo)p.pauseVideo();}catch(e){}',
  );

  @override
  Future<void> mute() => _runWhenReady(
    'try{var p=document.getElementById("movie_player");'
    'if(p&&p.mute)p.mute();}catch(e){}',
    gateByLoadSeq: false,
  );

  @override
  Future<void> unMute() => _runWhenReady(
    'try{var p=document.getElementById("movie_player");'
    'if(p&&p.unMute)p.unMute();}catch(e){}',
    gateByLoadSeq: false,
  );

  @override
  Future<void> setVolume(int volume) {
    final safeVolume = volume.clamp(0, 100);
    return _runWhenReady(
      'try{var p=document.getElementById("movie_player");'
      'if(p&&p.setVolume)p.setVolume($safeVolume);}catch(e){}',
      gateByLoadSeq: false,
    );
  }

  @override
  Widget buildPlayer(BuildContext context) =>
      _surface.buildWidget(key: ValueKey(_widgetKey));

  @override
  void dispose() {
    _disposed = true;
    if (!_readyCompleter.isCompleted) _readyCompleter.complete();
    _surface.stopAndCleanup();
    _stateController.close();
    _positionController.close();
    _durationController.close();
    _videoIdController.close();
    _errorController.close();
    _qualityController.close();
    _rawMessageController.close();
    _availableQualitiesController.close();
    _adStateController.close();
  }
}
