import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_app/video/android_webview_youtube_bridge.dart';
import 'package:flutter_app/video/web_youtube_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

void main() {
  group('buildAndroidYoutubeEmbedUri', () {
    test(
      'builds direct youtube.com/embed URI with expected params and start',
      () {
        final uri = buildAndroidYoutubeEmbedUri(
          videoId: 'KsEpi_OfBfo',
          startSeconds: 828.7,
          showControls: false,
          autoPlay: true,
        );

        expect(uri.scheme, 'https');
        expect(uri.host, 'www.youtube.com');
        expect(uri.path, '/embed/KsEpi_OfBfo');
        expect(uri.queryParameters['autoplay'], '1');
        expect(uri.queryParameters['controls'], '0');
        expect(uri.queryParameters['enablejsapi'], '1');
        expect(uri.queryParameters['playsinline'], '1');
        expect(uri.queryParameters['rel'], '0');
        expect(uri.queryParameters['origin'], kAndroidYoutubeAppOrigin);
        expect(uri.queryParameters['start'], '828');
      },
    );

    test(
      'omits start when less than 1 second and honors showControls/autoPlay',
      () {
        final uri = buildAndroidYoutubeEmbedUri(
          videoId: 'abc123',
          startSeconds: 0.4,
          showControls: true,
          autoPlay: false,
        );

        expect(uri.queryParameters.containsKey('start'), isFalse);
        expect(uri.queryParameters['controls'], '1');
        expect(uri.queryParameters['autoplay'], '0');
      },
    );
  });

  group('buildAndroidYoutubeInjectionScript', () {
    test(
      'includes movie_player hooks, MutationObserver ad detection, quality APIs, and safe JSON escaping',
      () {
        final script = buildAndroidYoutubeInjectionScript(
          playerId: 'player"</script>0',
          initialPreferredQuality: 'best',
        );

        expect(script, contains('movie_player'));
        expect(script, contains('MutationObserver'));
        expect(script, contains('ad-showing'));
        expect(script, contains('ad-interrupting'));
        expect(script, contains('getAvailableQualityLevels'));
        expect(script, contains('setPlaybackQualityRange'));
        expect(script, contains('__wttLoadVideo'));
        final loadStart = script.indexOf('window.__wttLoadVideo = function');
        final loadEnd = script.indexOf('window.__wttCleanup = function');
        expect(loadStart, greaterThanOrEqualTo(0));
        expect(loadEnd, greaterThan(loadStart));
        final loadBody = script.substring(loadStart, loadEnd);
        expect(loadBody, contains("lastQualitiesKey = ''"));
        expect(loadBody, contains('lastAdState = null'));
        expect(loadBody, contains('lastErrorCode = null'));
        expect(script, contains('__wttApplyQuality'));
        expect(script, contains('__wttCleanup'));
        expect(script, contains('WttAndroidYoutube.postMessage'));
        expect(script, contains('event.data !== undefined'));
        expect(script, contains(r'var playerId = "player\"<\/script>0";'));
      },
    );

    test(
      'injects wtt-hide-yt-chrome style by default while preserving ads, errors, captions, and video',
      () {
        final script = buildAndroidYoutubeInjectionScript(
          playerId: 'player0',
          initialPreferredQuality: 'best',
        );

        expect(script, contains('var hideChrome = true;'));
        expect(script, contains("setRootFlag('wtt-hide-chrome', hideChrome);"));
        expect(script, contains("var styleId = 'wtt-hide-yt-chrome';"));
        expect(
          script,
          contains(
            'html.wtt-hide-chrome, html.wtt-hide-chrome body { margin: 0 !important; padding: 0 !important; overflow: hidden !important; background: #000 !important; }',
          ),
        );
        expect(
          script,
          contains(
            'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #movie_player:not(.ad-showing):not(.ad-interrupting) > :not(.html5-video-container):not(.ytp-error):not(.ytp-caption-window-container):not(.video-ads)',
          ),
        );
        expect(
          script,
          contains(
            'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #player-controls',
          ),
        );
        expect(
          script,
          contains(
            'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) .ytPlayerControlsContainerHost',
          ),
        );
        expect(
          script,
          contains(
            'html.wtt-hide-chrome:not(.wtt-ad-active):not(.wtt-error-active) #bottom-sheet-wrapper',
          ),
        );
        expect(script, contains('visibility: hidden !important;'));
        expect(script, contains('opacity: 0 !important;'));
        expect(script, contains('pointer-events: none !important;'));
        final cssStart = script.indexOf('st.textContent =');
        final cssEnd = script.indexOf(
          '(document.head || document.documentElement).appendChild(st);',
        );
        expect(cssStart, greaterThanOrEqualTo(0));
        expect(cssEnd, greaterThan(cssStart));
        final cssBlock = script.substring(cssStart, cssEnd);
        expect(
          cssBlock,
          isNot(matches(RegExp(r'display\s*:\s*none', caseSensitive: false))),
        );
        expect(
          script,
          contains(
            "document.querySelectorAll('.ytp-error-content-wrap-subreason, .ytp-error, yt-interstitial-view-model')",
          ),
        );
        expect(script, contains('el.getClientRects().length === 0'));
        expect(script, contains("setRootFlag('wtt-ad-active', initAd);"));
        expect(script, contains("setRootFlag('wtt-ad-active', ad);"));
        expect(script, contains("setRootFlag('wtt-error-active', true);"));
        expect(script, contains("setRootFlag('wtt-error-active', false);"));
      },
    );

    test('sets hideChrome to false when hideYoutubeChrome is false', () {
      final script = buildAndroidYoutubeInjectionScript(
        playerId: 'player0',
        initialPreferredQuality: 'best',
        hideYoutubeChrome: false,
      );

      expect(script, contains('var hideChrome = false;'));
      expect(script, isNot(contains('var hideChrome = true;')));
    });
  });

  group('decideAndroidYoutubeNavigation', () {
    test(
      'allows subframes and matching https YouTube embed main-frame loads',
      () {
        expect(
          decideAndroidYoutubeNavigation(
            'https://googleads.g.doubleclick.net/pagead/ads',
            isMainFrame: false,
          ),
          NavigationDecision.navigate,
        );
        expect(
          decideAndroidYoutubeNavigation(
            'https://www.youtube.com/embed/KsEpi_OfBfo?enablejsapi=1',
            isMainFrame: true,
          ),
          NavigationDecision.navigate,
        );
        expect(
          decideAndroidYoutubeNavigation(
            'https://www.youtube-nocookie.com/embed/KsEpi_OfBfo',
            isMainFrame: true,
          ),
          NavigationDecision.navigate,
        );
      },
    );

    test(
      'blocks watch pages, insecure http embeds, javascript, and external hosts',
      () {
        expect(
          decideAndroidYoutubeNavigation(
            'https://www.youtube.com/watch?v=KsEpi_OfBfo',
            isMainFrame: true,
          ),
          NavigationDecision.prevent,
        );
        expect(
          decideAndroidYoutubeNavigation(
            'http://www.youtube.com/embed/KsEpi_OfBfo',
            isMainFrame: true,
          ),
          NavigationDecision.prevent,
        );
        expect(
          decideAndroidYoutubeNavigation(
            'javascript:alert(1)',
            isMainFrame: true,
          ),
          NavigationDecision.prevent,
        );
        expect(
          decideAndroidYoutubeNavigation(
            'https://evil.example/embed/KsEpi_OfBfo',
            isMainFrame: true,
          ),
          NavigationDecision.prevent,
        );
      },
    );
  });

  group('AndroidWebViewYoutubeMessageHandler', () {
    late AndroidWebViewYoutubeMessageHandler handler;

    setUp(() {
      handler = AndroidWebViewYoutubeMessageHandler(playerId: 'wtt_android_1');
    });

    test('ignores malformed JSON and mismatched playerId', () {
      expect(handler.handleMessage('not json'), isNull);
      expect(
        handler.handleMessage(
          jsonEncode({'playerId': 'other', 'PlayerError': 152}),
        ),
        isNull,
      );
    });

    test('parses Ready with initial state, qualities, and adShowing', () {
      handler.onLoadVideo('vid_match');
      final ready = handler.handleMessage(
        jsonEncode({
          'playerId': 'wtt_android_1',
          'Ready': true,
          'StateChange': 1,
          'videoId': 'vid_match',
          'duration': 540.5,
          'quality': 'hd1080',
          'AvailableQualities': [
            'hd2160',
            'hd1080',
            'hd720',
            'auto',
            'hd1080',
            '',
          ],
          'AdState': true,
        }),
      );

      expect(ready?.ready, isTrue);
      expect(ready?.delta?.videoId, 'vid_match');
      expect(ready?.delta?.duration, const Duration(milliseconds: 540500));
      expect(ready?.delta?.state, PlayerState.playing);
      expect(ready?.delta?.playbackQuality, 'hd1080');
      expect(ready?.availableQualities, ['hd2160', 'hd1080', 'hd720']);
      expect(ready?.adShowing, isTrue);
    });

    test('parses standalone AvailableQualities and AdState transitions', () {
      final quals = handler.handleMessage(
        jsonEncode({
          'playerId': 'wtt_android_1',
          'AvailableQualities': ['hd1080', 'unknown', 'hd720', 'large', 'auto'],
        }),
      );
      expect(quals?.availableQualities, ['hd1080', 'hd720', 'large']);

      final adOn = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'AdState': true}),
      );
      expect(adOn?.adShowing, isTrue);

      final adOff = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'AdState': false}),
      );
      expect(adOff?.adShowing, isFalse);
    });

    test('parses VideoState object and double-encoded JSON', () {
      final obj = handler.handleMessage(
        jsonEncode({
          'playerId': 'wtt_android_1',
          'VideoState': {'currentTime': 123.4, 'loadedFraction': 0.5},
        }),
      );
      expect(obj?.position, const Duration(milliseconds: 123400));

      final str = handler.handleMessage(
        jsonEncode({
          'playerId': 'wtt_android_1',
          'VideoState': jsonEncode({'currentTime': 12.25}),
        }),
      );
      expect(str?.position, const Duration(milliseconds: 12250));
    });

    test('forwards raw PlayerError 152, 153, 150 and AutoplayBlocked', () {
      final e152 = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 152}),
      );
      final e153 = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 153}),
      );
      final e150 = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 150}),
      );
      final blocked = handler.handleMessage(
        jsonEncode({'playerId': 'wtt_android_1', 'AutoplayBlocked': true}),
      );

      expect(e152?.directError, YoutubeError.unknown);
      expect(jsonDecode(e152!.rawMessage!)['PlayerError'], 152);
      expect(e153?.directError, YoutubeError.unknown);
      expect(jsonDecode(e153!.rawMessage!)['PlayerError'], 153);
      expect(e150?.directError, YoutubeError.sameAsNotEmbeddable);
      expect(jsonDecode(e150!.rawMessage!)['PlayerError'], 150);
      expect(jsonDecode(blocked!.rawMessage!)['AutoplayBlocked'], isTrue);
    });

    test(
      'does not suppress repeat PlayerError 152 on Retry or match switch',
      () {
        handler.onLoadVideo('vid_a');
        handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'StateChange': -1}),
        );
        final first = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 152}),
        );
        expect(first?.directError, YoutubeError.unknown);

        handler.onLoadVideo('vid_a');
        final retry = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 152}),
        );
        expect(retry?.directError, YoutubeError.unknown);
        expect(jsonDecode(retry!.rawMessage!)['PlayerError'], 152);

        handler.onLoadVideo('vid_b');
        final next = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 152}),
        );
        expect(next?.directError, YoutubeError.unknown);
        expect(jsonDecode(next!.rawMessage!)['PlayerError'], 152);
      },
    );
  });

  group('WebAdPlaybackTracker.setDirectAdState', () {
    test(
      'overrides heuristics, preserves manual dismiss until ad ends, and resets cleanly',
      () {
        final tracker = WebAdPlaybackTracker();

        // Authoritative false prevents heuristic false positive on short duration.
        tracker.setDirectAdState(false);
        expect(
          tracker.update(
            expectedVideoId: 'match_1',
            matchOffsetSeconds: 60,
            matchDurationSeconds: 1800,
            isPlaying: true,
            reportedDuration: const Duration(seconds: 30),
          ),
          isFalse,
        );
        expect(tracker.isAdDetected, isFalse);

        // Authoritative true activates pass-through immediately.
        expect(tracker.setDirectAdState(true), isTrue);
        expect(tracker.isPassThroughActive, isTrue);

        // Manual Done suppresses pass-through while ad continues.
        tracker.dismissPassThrough();
        expect(tracker.isAdDetected, isTrue);
        expect(tracker.isPassThroughActive, isFalse);
        expect(tracker.setDirectAdState(true), isFalse);

        // Clearing ad resets suppression so the next ad auto-activates.
        expect(tracker.setDirectAdState(false), isFalse);
        expect(tracker.setDirectAdState(true), isTrue);
        expect(tracker.isPassThroughActive, isTrue);

        // reset() restores heuristic mode.
        tracker.reset();
        expect(tracker.isAdDetected, isFalse);
        expect(
          tracker.update(
            expectedVideoId: 'match_1',
            matchOffsetSeconds: 60,
            matchDurationSeconds: 1800,
            isPlaying: true,
            activeVideoId: 'ad_vid',
          ),
          isTrue,
        );
      },
    );
  });

  group('AndroidWebViewYoutubeBridge input validation & error guards', () {
    test('percent-encodes path traversal characters in videoId', () {
      final uri = buildAndroidYoutubeEmbedUri(
        videoId: '../bad/id',
        startSeconds: 0,
        showControls: false,
        autoPlay: true,
      );
      expect(uri.path, startsWith('/embed/'));
      expect(uri.path, '/embed/..%2Fbad%2Fid');
      expect(uri.pathSegments, equals(['embed', '../bad/id']));
      expect(isAllowedAndroidYoutubeEmbedUri(uri), isTrue);
    });

    test(
      'ignores PlayerError code <= 0, parses string error codes, and ignores negative currentTime',
      () {
        final handler = AndroidWebViewYoutubeMessageHandler(
          playerId: 'wtt_android_1',
        );

        final zeroErr = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': 0}),
        );
        expect(zeroErr?.directError, isNull);
        expect(zeroErr?.rawMessage, isNull);

        final negErr = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': -1}),
        );
        expect(negErr?.directError, isNull);

        final strErr = handler.handleMessage(
          jsonEncode({'playerId': 'wtt_android_1', 'PlayerError': '101'}),
        );
        expect(strErr?.directError, YoutubeError.notEmbeddable);
        expect(strErr?.rawMessage, isNotNull);

        final negTime = handler.handleMessage(
          jsonEncode({
            'playerId': 'wtt_android_1',
            'VideoState': {'currentTime': -5},
          }),
        );
        expect(negTime?.position, isNull);
      },
    );
  });

  group('AndroidWebViewYoutubeBridge lifecycle & concurrency', () {
    test(
      'loads initial embed with Referer, injects playerId on matching page finish, and switches in-place after Ready',
      () async {
        final surfaces = <_FakeYoutubeWebViewSurface>[];
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                final s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                surfaces.add(s);
                return s;
              },
        );
        addTearDown(bridge.dispose);

        await bridge.loadVideoById(videoId: 'vidA', startSeconds: 12);
        expect(surfaces.length, 1);
        final s = surfaces.first;
        expect(s.loadedUris.length, 1);
        expect(s.loadedUris.first.path, '/embed/vidA');
        expect(s.loadedHeaders.first['Referer'], '$kAndroidYoutubeAppOrigin/');

        final initialPlayerId = bridge.playerId!;
        s.onPageFinished('https://www.youtube.com/embed/vidA?autoplay=1');
        expect(s.runJsCalls.length, 1);
        expect(
          s.runJsCalls.first,
          contains('var playerId = "$initialPlayerId";'),
        );

        s.onJsMessage(jsonEncode({'playerId': initialPlayerId, 'Ready': true}));

        await bridge.loadVideoById(videoId: 'vidB', startSeconds: 34);
        expect(s.loadedUris.length, 1);
        expect(s.runJsResultCalls.length, 1);
        expect(s.runJsResultCalls.first, contains('window.__wttLoadVideo'));
        expect(s.runJsResultCalls.first, contains('"vidB"'));
      },
    );

    test(
      'falls back to fresh loadRequest when in-place switch returns false or throws',
      () async {
        late _FakeYoutubeWebViewSurface s;
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                return s;
              },
        );
        addTearDown(bridge.dispose);

        await bridge.loadVideoById(videoId: 'vidA');
        s.onJsMessage(jsonEncode({'playerId': bridge.playerId, 'Ready': true}));
        s.nextJsResult = false;
        await bridge.loadVideoById(videoId: 'vidB');
        expect(s.loadedUris.length, 2);
        expect(s.loadedUris.last.path, '/embed/vidB');

        s.onJsMessage(jsonEncode({'playerId': bridge.playerId, 'Ready': true}));
        s.jsResultError = StateError('boom');
        await bridge.loadVideoById(videoId: 'vidC');
        expect(s.loadedUris.length, 3);
        expect(s.loadedUris.last.path, '/embed/vidC');
      },
    );

    test(
      'stale loadRequest rejection does not reset a newer match latch',
      () async {
        late _FakeYoutubeWebViewSurface s;
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                return s;
              },
        );
        addTearDown(bridge.dispose);

        final loadAGate = Completer<void>();
        s.loadRequestHandler = (uri) => loadAGate.future;
        final loadA = bridge.loadVideoById(videoId: 'vidA');
        final playerIdAtStart = bridge.playerId;

        final loadB = bridge.loadVideoById(videoId: 'vidB');
        loadAGate.completeError(StateError('stale A error'));
        await loadA;
        expect(bridge.playerId, playerIdAtStart);

        s.onJsMessage(jsonEncode({'playerId': bridge.playerId, 'Ready': true}));
        await loadB;
        expect(s.runJsResultCalls.single, contains('"vidB"'));
      },
    );

    test(
      'resetEmbedLoadLatch rotates playerId and ignores dying-page Ready/Error/onPageFinished',
      () async {
        late _FakeYoutubeWebViewSurface s;
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          readyTimeout: const Duration(milliseconds: 50),
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                return s;
              },
        );
        addTearDown(bridge.dispose);

        final errors = <YoutubeError>[];
        bridge.errorStream.listen(errors.add);

        await bridge.loadVideoById(videoId: 'vidA');
        final oldPlayerId = bridge.playerId!;

        s.onJsMessage(
          jsonEncode({'playerId': oldPlayerId, 'PlayerError': 152}),
        );
        await pumpEventQueue();
        expect(errors.length, 1);
        final rotatedAfterError = bridge.playerId!;
        expect(rotatedAfterError, isNot(equals(oldPlayerId)));

        await bridge.loadVideoById(videoId: 'vidB');
        expect(s.loadedUris.last.path, '/embed/vidB');

        s.runJsCalls.clear();
        s.onPageFinished('https://www.youtube.com/embed/vidA');
        expect(s.runJsCalls, isEmpty);

        s.onJsMessage(
          jsonEncode({'playerId': oldPlayerId, 'PlayerError': 150}),
        );
        s.onJsMessage(jsonEncode({'playerId': oldPlayerId, 'Ready': true}));
        await pumpEventQueue();
        expect(errors.length, 1);
        expect(bridge.playerId, rotatedAfterError);

        s.onWebResourceError(
          true,
          'ERR_FAILED',
          -2,
          'https://www.youtube.com/embed/vidB',
        );
        final rotatedAfterWebErr = bridge.playerId!;
        expect(rotatedAfterWebErr, isNot(equals(rotatedAfterError)));

        await bridge.loadVideoById(videoId: 'vidC');
        final preTimeoutId = bridge.playerId!;
        await bridge.loadVideoById(videoId: 'vidD');
        expect(bridge.playerId, isNot(equals(preTimeoutId)));
        expect(s.loadedUris.last.path, '/embed/vidD');
      },
    );

    test(
      'setShowYoutubeControls swaps surface, stops old surface, and ignores old generation callbacks',
      () async {
        final surfaces = <_FakeYoutubeWebViewSurface>[];
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                final s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                surfaces.add(s);
                return s;
              },
        );
        addTearDown(bridge.dispose);

        final errors = <YoutubeError>[];
        bridge.errorStream.listen(errors.add);
        final oldSurface = surfaces.single;
        final oldId = bridge.playerId!;

        bridge.setShowYoutubeControls(true);
        expect(surfaces.length, 2);
        expect(oldSurface.stopped, isTrue);

        oldSurface.onJsMessage(
          jsonEncode({'playerId': oldId, 'PlayerError': 152}),
        );
        await pumpEventQueue();
        expect(errors, isEmpty);
      },
    );

    test(
      'runWhenReady drops stale per-video commands after switch while keeping global quality and clamping volume',
      () async {
        late _FakeYoutubeWebViewSurface s;
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                return s;
              },
        );
        addTearDown(bridge.dispose);

        await bridge.loadVideoById(videoId: 'vidA');
        final staleSeek = bridge.seekTo(seconds: 99);
        final stalePlay = bridge.playVideo();
        final qualityCmd = bridge.setPreferredQuality('hd1080');
        final volCmd = bridge.setVolume(250);

        final switchGate = bridge.loadVideoById(videoId: 'vidB');
        s.onJsMessage(jsonEncode({'playerId': bridge.playerId, 'Ready': true}));
        await Future.wait([
          staleSeek,
          stalePlay,
          qualityCmd,
          volCmd,
          switchGate,
        ]);

        expect(s.runJsCalls.where((c) => c.contains('seekTo(99')), isEmpty);
        expect(s.runJsCalls.where((c) => c.contains('playVideo()')), isEmpty);
        expect(
          s.runJsCalls.any((c) => c.contains('__wttApplyQuality("hd1080")')),
          isTrue,
        );
        expect(s.runJsCalls.any((c) => c.contains('setVolume(100)')), isTrue);
      },
    );

    testWidgets(
      'keeps widget key stable across latch reset, rejects onPageFinished while activeVideoId is null, and isolates old surface gen even with new playerId',
      (tester) async {
        final surfaces = <_FakeYoutubeWebViewSurface>[];
        final bridge = AndroidWebViewYoutubeBridge.forTesting(
          surfaceFactory:
              ({
                required onJsMessage,
                required onNavigationRequest,
                required onPageFinished,
                required onWebResourceError,
              }) {
                final s = _FakeYoutubeWebViewSurface(
                  onJsMessage: onJsMessage,
                  onNavigationRequest: onNavigationRequest,
                  onPageFinished: onPageFinished,
                  onWebResourceError: onWebResourceError,
                );
                surfaces.add(s);
                return s;
              },
        );
        addTearDown(bridge.dispose);

        final errors = <YoutubeError>[];
        bridge.errorStream.listen(errors.add);

        await tester.pumpWidget(Builder(builder: bridge.buildPlayer));
        final initialKey = tester.widget<SizedBox>(find.byType(SizedBox)).key;

        final oldSurface = surfaces.single;
        final oldPlayerId = bridge.playerId!;
        await bridge.loadVideoById(videoId: 'vidA');

        // Pre-Ready fatal error resets latch and clears _activeEmbedVideoId.
        oldSurface.onJsMessage(
          jsonEncode({'playerId': oldPlayerId, 'PlayerError': 152}),
        );
        await tester.pump();
        expect(errors.length, 1);
        expect(bridge.playerId, isNot(equals(oldPlayerId)));

        // Late onPageFinished while _activeEmbedVideoId == null must be ignored.
        oldSurface.runJsCalls.clear();
        oldSurface.onPageFinished('https://www.youtube.com/embed/vidA');
        expect(oldSurface.runJsCalls, isEmpty);

        // Widget key must NOT churn on latch reset (same underlying surface).
        await tester.pumpWidget(Builder(builder: bridge.buildPlayer));
        final keyAfterReset = tester
            .widget<SizedBox>(find.byType(SizedBox))
            .key;
        expect(keyAfterReset, equals(initialKey));

        // Swapping controls replaces surface and changes widget key.
        bridge.setShowYoutubeControls(true);
        await tester.pumpWidget(Builder(builder: bridge.buildPlayer));
        final keyAfterSwap = tester.widget<SizedBox>(find.byType(SizedBox)).key;
        expect(keyAfterSwap, isNot(equals(initialKey)));

        // Sending the NEW bridge.playerId on the OLD surface must still be rejected
        // by gen != _controllerGen.
        oldSurface.onJsMessage(
          jsonEncode({'playerId': bridge.playerId, 'PlayerError': 150}),
        );
        await tester.pump();
        expect(errors.length, 1);
      },
    );
  });
}

class _FakeYoutubeWebViewSurface implements AndroidYoutubeWebViewSurface {
  final void Function(String message) onJsMessage;
  final NavigationDecision Function(String url, bool isMainFrame)
  onNavigationRequest;
  final void Function(String url) onPageFinished;
  final void Function(
    bool? isForMainFrame,
    String description,
    int errorCode,
    String? url,
  )
  onWebResourceError;

  final List<Uri> loadedUris = [];
  final List<Map<String, String>> loadedHeaders = [];
  final List<String> runJsCalls = [];
  final List<String> runJsResultCalls = [];
  Future<void> Function(Uri uri)? loadRequestHandler;
  Object nextJsResult = true;
  Object? jsResultError;
  bool stopped = false;

  _FakeYoutubeWebViewSurface({
    required this.onJsMessage,
    required this.onNavigationRequest,
    required this.onPageFinished,
    required this.onWebResourceError,
  });

  @override
  Future<void> loadRequest(Uri uri, {Map<String, String> headers = const {}}) {
    loadedUris.add(uri);
    loadedHeaders.add(headers);
    final handler = loadRequestHandler;
    if (handler != null) {
      return handler(uri);
    }
    return Future.value();
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    runJsCalls.add(javaScript);
  }

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    runJsResultCalls.add(javaScript);
    if (jsResultError != null) {
      throw jsResultError!;
    }
    return nextJsResult;
  }

  @override
  void stopAndCleanup() {
    stopped = true;
  }

  @override
  Widget buildWidget({Key? key}) => SizedBox(key: key);
}
