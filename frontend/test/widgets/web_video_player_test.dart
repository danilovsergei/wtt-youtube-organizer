import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/services/log_service.dart';
import 'package:flutter_app/video/video_player_web.dart';
import 'package:flutter_app/video/web_progress_bar.dart';
import 'package:flutter_app/video/web_youtube_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart' as yt;

class _FakeWebYoutubeBridge implements WebYoutubeBridge {
  final _stateController = StreamController<yt.PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _errorController = StreamController<yt.YoutubeError>.broadcast();
  final _qualityController = StreamController<String?>.broadcast();

  final List<String> loadedVideoIds = [];
  final List<double> loadedStartSeconds = [];
  final List<String> cuedVideoIds = [];
  final List<double> seekCalls = [];
  final List<int> volumeCalls = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int muteCalls = 0;
  int unMuteCalls = 0;
  bool disposed = false;

  @override
  Stream<yt.PlayerState> get playerStateStream => _stateController.stream;
  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get durationStream => _durationController.stream;
  @override
  Stream<yt.YoutubeError> get errorStream => _errorController.stream;
  @override
  Stream<String?> get playbackQualityStream => _qualityController.stream;

  void emitState(yt.PlayerState s) => _stateController.add(s);
  void emitPosition(Duration p) => _positionController.add(p);
  void emitDuration(Duration d) => _durationController.add(d);
  void emitError(yt.YoutubeError e) => _errorController.add(e);
  void emitQuality(String? q) => _qualityController.add(q);

  @override
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {
    loadedVideoIds.add(videoId);
    loadedStartSeconds.add(startSeconds);
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {
    cuedVideoIds.add(videoId);
    loadedStartSeconds.add(startSeconds);
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = true,
  }) async => seekCalls.add(seconds);
  @override
  Future<void> playVideo() async => playCalls++;
  @override
  Future<void> pauseVideo() async => pauseCalls++;
  @override
  Future<void> mute() async => muteCalls++;
  @override
  Future<void> unMute() async => unMuteCalls++;
  @override
  Future<void> setVolume(int volume) async => volumeCalls.add(volume);

  @override
  Widget buildPlayer(BuildContext context) => const ColoredBox(
    key: Key('fake_youtube_iframe'),
    color: Color(0xFF111111),
  );

  @override
  void dispose() {
    disposed = true;
    _stateController.close();
    _positionController.close();
    _durationController.close();
    _errorController.close();
    _qualityController.close();
  }
}

void main() {
  setUp(LogService.instance.clear);
  tearDown(LogService.instance.clear);

  Future<void> emitAndPump(WidgetTester tester, VoidCallback emit) async {
    emit();
    await tester.pump();
    await tester.pump();
  }

  Future<void> pumpWebPlayer(
    WidgetTester tester, {
    required _FakeWebYoutubeBridge bridge,
    Size size = const Size(1280, 720),
    String? matchId = 'match_123',
    String? youtubeId = 'yt_abc',
    int offsetSeconds = 60,
    int? matchDurationSeconds = 600,
    bool isLive = false,
    bool autoPlay = true,
    bool isFullscreen = false,
    bool isBrowserFullscreen = false,
    VoidCallback? onDoubleTap,
    VoidCallback? onBack,
    void Function(Duration)? onSeek,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: WebVideoPlayerWidget(
              matchId: matchId,
              youtubeId: youtubeId,
              imageUrl: '',
              offsetSeconds: offsetSeconds,
              matchDurationSeconds: matchDurationSeconds,
              isLive: isLive,
              autoPlay: autoPlay,
              isFullscreen: isFullscreen,
              isBrowserFullscreen: isBrowserFullscreen,
              onDoubleTap: onDoubleTap ?? () {},
              onBack: onBack,
              onSeek: onSeek,
              createBridge: () => bridge,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('YoutubeValueFilter & quality helpers', () {
    test(
      'suppresses sticky error/state/duration/quality and handles pre-play empty videoId',
      () {
        final filter = YoutubeValueFilter();
        final matchA = yt.YoutubePlayerValue(
          playerState: yt.PlayerState.playing,
          error: yt.YoutubeError.notEmbeddable,
          playbackQuality: 'hd1080',
          metaData: const yt.YoutubeMetaData(
            videoId: 'yt_a',
            duration: Duration(seconds: 600),
          ),
        );
        filter.onLoadVideo('yt_b', currentValue: matchA);
        expect(filter.process(matchA).isEmpty, isTrue);

        final prePlay = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.buffering,
            error: yt.YoutubeError.notEmbeddable,
            playbackQuality: 'hd1080',
            metaData: const yt.YoutubeMetaData(videoId: ''),
          ),
        );
        expect(prePlay.error, isNull);
        expect(prePlay.playbackQuality, isNull);

        final matchB = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.playing,
            error: yt.YoutubeError.notEmbeddable,
            playbackQuality: 'hd1080',
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_b',
              duration: Duration(seconds: 900),
            ),
          ),
        );
        expect(matchB.state, equals(yt.PlayerState.playing));
        expect(matchB.duration, equals(const Duration(seconds: 900)));
        expect(matchB.playbackQuality, equals('hd1080'));
        expect(matchB.error, isNull);

        final repeatError = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.playing,
            error: yt.YoutubeError.notEmbeddable,
            playbackQuality: 'hd1080',
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_b',
              duration: Duration(seconds: 900),
            ),
          ),
        );
        expect(repeatError.error, equals(yt.YoutubeError.notEmbeddable));
      },
    );

    test(
      'surfaces new error with stale metaData.videoId and suppresses stale ended',
      () {
        final filter = YoutubeValueFilter();
        final matchA = yt.YoutubePlayerValue(
          playerState: yt.PlayerState.playing,
          error: yt.YoutubeError.none,
          metaData: const yt.YoutubeMetaData(
            videoId: 'yt_a',
            duration: Duration(seconds: 600),
          ),
        );
        filter.onLoadVideo('yt_b', currentValue: matchA);

        final staleEnded = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.ended,
            error: yt.YoutubeError.none,
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_a',
              duration: Duration(seconds: 600),
            ),
          ),
        );
        expect(staleEnded.state, isNull);

        final newError = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.playing,
            error: yt.YoutubeError.videoNotFound,
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_a',
              duration: Duration(seconds: 600),
            ),
          ),
        );
        expect(newError.error, equals(yt.YoutubeError.videoNotFound));
      },
    );

    test(
      'formatYoutubeQuality and isHighDefYoutubeQuality map codes accurately',
      () {
        expect(formatYoutubeQuality('highres'), equals('4K'));
        expect(formatYoutubeQuality('hd2160'), equals('2160p'));
        expect(formatYoutubeQuality('hd1440'), equals('1440p'));
        expect(formatYoutubeQuality('hd1080'), equals('1080p'));
        expect(formatYoutubeQuality('hd720'), equals('720p'));
        expect(formatYoutubeQuality('large'), equals('480p'));
        expect(formatYoutubeQuality('medium'), equals('360p'));
        expect(formatYoutubeQuality('small'), equals('240p'));
        expect(formatYoutubeQuality('tiny'), equals('144p'));
        expect(formatYoutubeQuality('auto'), equals('Auto'));
        expect(formatYoutubeQuality(null), equals('Auto'));
        expect(isHighDefYoutubeQuality('highres'), isTrue);
        expect(isHighDefYoutubeQuality('hd1440'), isTrue);
        expect(isHighDefYoutubeQuality('hd1080'), isTrue);
        expect(isHighDefYoutubeQuality('hd720'), isFalse);
        expect(isHighDefYoutubeQuality('large'), isFalse);
        expect(isHighDefYoutubeQuality(null), isFalse);
      },
    );
  });

  group('WebMatchProgressBar', () {
    testWidgets('handles zero and ultra-narrow widths without throwing', (
      tester,
    ) async {
      for (final width in <double>[0, 10]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: width,
                child: WebMatchProgressBar(
                  displayPosition: const Duration(seconds: 30),
                  totalDuration: const Duration(seconds: 600),
                  matchOffset: const Duration(seconds: 60),
                  showLiveBadge: false,
                  isCompact: true,
                  isDragging: false,
                  onSeekPreview: (_) {},
                  onSeekCommit: (_) {},
                  onSeekCancel: () {},
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('WebVideoPlayerWidget (Hybrid)', () {
    testWidgets(
      'shows match duration, clamps negative offset, seeks on tap, and cues when autoPlay is false',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        final seeks = <Duration>[];
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          offsetSeconds: 60,
          matchDurationSeconds: 600,
          onSeek: seeks.add,
        );
        expect(bridge.loadedStartSeconds, equals([60.0]));
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 180)),
        );
        expect(
          tester
              .widget<Text>(find.byKey(const Key('progress_elapsed_time_text')))
              .data,
          equals('02:00'),
        );

        final rect = tester.getRect(
          find.byKey(const Key('draggable_progress_bar')),
        );
        await tester.tapAt(rect.centerLeft + Offset(rect.width * 0.5, 0));
        await tester.pump();
        expect(bridge.seekCalls, equals([360.0]));
        expect(seeks, equals([const Duration(seconds: 360)]));

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'neg',
          offsetSeconds: -30,
        );
        expect(bridge.loadedStartSeconds.last, equals(0.0));

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'cue',
          youtubeId: 'yt_cue',
          autoPlay: false,
        );
        expect(bridge.cuedVideoIds, equals(['yt_cue']));
        expect(find.byKey(const Key('web_center_play_button')), findsOneWidget);
      },
    );

    testWidgets('commits a single drag seek and discards on drag cancel', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );
      final barFinder = find.byKey(const Key('draggable_progress_bar'));
      final rect = tester.getRect(barFinder);

      final gesture = await tester.startGesture(
        rect.centerLeft + Offset(rect.width * 0.2, 0),
      );
      await tester.pump();
      await gesture.moveTo(rect.centerLeft + Offset(rect.width * 0.7, 0));
      await tester.pump();
      expect(bridge.seekCalls, isEmpty);

      await gesture.cancel();
      await tester.pump();
      expect(bridge.seekCalls, isEmpty);

      await tester.drag(barFinder, Offset(rect.width * 0.5, 0));
      await tester.pump();
      expect(bridge.seekCalls.length, equals(1));
      expect(bridge.seekCalls.single, greaterThan(360.0));
    });

    testWidgets('keeps LIVE duration expanding monotonically', (tester) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchDurationSeconds: null,
        isLive: true,
        offsetSeconds: 0,
      );
      expect(find.byKey(const Key('player_live_badge')), findsOneWidget);
      await emitAndPump(
        tester,
        () => bridge.emitDuration(const Duration(seconds: 900)),
      );
      await emitAndPump(
        tester,
        () => bridge.emitDuration(const Duration(seconds: 600)),
      );
      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 700)),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('progress_elapsed_time_text')))
            .data,
        equals('11:40'),
      );
    });

    testWidgets(
      'handles 270ms vs 350ms double click, cancels single click on button tap, and auto-hides',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        var doubleTaps = 0;
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          onDoubleTap: () => doubleTaps++,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await tester.pump(const Duration(seconds: 4));
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );

        final center = tester.getCenter(
          find.byKey(const Key('fake_youtube_iframe')),
        );
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 270));
        await tester.tapAt(center);
        await tester.pump();
        expect(doubleTaps, equals(1));

        await tester.pump(const Duration(milliseconds: 350));
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 350));
        expect(doubleTaps, equals(1));

        final pauseBefore = bridge.pauseCalls;
        final playBefore = bridge.playCalls;
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump(const Duration(milliseconds: 350));
        expect(bridge.pauseCalls, equals(pauseBefore + 1));
        expect(bridge.playCalls, equals(playBefore));
      },
    );

    testWidgets(
      'enforces 2.5s pause grace, 8s timeout, and pre-state position guard',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          offsetSeconds: 0,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 5)),
        );
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );

        await tester.pump(const Duration(milliseconds: 1000));
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );

        await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.cued));
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );

        await tester.pump(const Duration(milliseconds: 1600));
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'timeout_match',
          youtubeId: 'yt_t',
        );
        await tester.pump(const Duration(milliseconds: 7900));
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
      },
    );

    testWidgets(
      'unlocks YouTube controls on pill tap, keeps unlocked on 720p, auto-locks on 1080p, and supports Done',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(find.text('Auto'), findsOneWidget);
        expect(find.text('HTML5'), findsOneWidget);

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(find.byKey(const Key('draggable_progress_bar')), findsNothing);
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsOneWidget,
        );
        expect(find.textContaining('Pick quality in YouTube'), findsOneWidget);

        final playerRect = tester.getRect(
          find.byKey(const Key('fake_youtube_iframe')),
        );
        final bannerRect = tester.getRect(
          find.byKey(const Key('web_youtube_unlock_banner')),
        );
        expect(playerRect.right - bannerRect.right, greaterThanOrEqualTo(160));

        // 720p stays unlocked so user can still select 1080p.
        await emitAndPump(tester, () => bridge.emitQuality('hd720'));
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsOneWidget,
        );
        expect(find.textContaining('720p'), findsOneWidget);

        // 1080p auto-locks back into custom match controls.
        await emitAndPump(tester, () => bridge.emitQuality('hd1080'));
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsNothing,
        );
        expect(find.text('1080p'), findsOneWidget);

        // Manual Done lock works too.
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
      },
    );

    testWidgets(
      'unlock banner clears Back button and YouTube icons on compact width and resets on match switch',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(360, 202),
          isFullscreen: true,
        );
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();

        final backRect = tester.getRect(
          find.byKey(const Key('web_back_button')),
        );
        final bannerRect = tester.getRect(
          find.byKey(const Key('web_youtube_unlock_banner')),
        );
        expect(backRect.overlaps(bannerRect), isFalse);
        expect(360 - bannerRect.right, greaterThanOrEqualTo(110));

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_b',
          youtubeId: 'yt_b',
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'unlock banner does not overflow or collide with Back at 600px or narrow split width',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(600, 338),
          isFullscreen: true,
        );
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        final backRect = tester.getRect(
          find.byKey(const Key('web_back_button')),
        );
        final bannerRect = tester.getRect(
          find.byKey(const Key('web_youtube_unlock_banner')),
        );
        expect(backRect.overlaps(bannerRect), isFalse);

        // Narrow 520px player inside a 900px desktop window (split sidebar).
        final splitBridge = _FakeWebYoutubeBridge();
        tester.view.physicalSize = const Size(900, 720);
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 520,
                child: WebVideoPlayerWidget(
                  matchId: 'split_match',
                  youtubeId: 'yt_split',
                  imageUrl: '',
                  offsetSeconds: 0,
                  matchDurationSeconds: 600,
                  isFullscreen: true,
                  onDoubleTap: () {},
                  createBridge: () => splitBridge,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('Pick quality in YouTube'), findsNothing);
        expect(
          tester
              .getRect(find.byKey(const Key('web_back_button')))
              .overlaps(
                tester.getRect(
                  find.byKey(const Key('web_youtube_unlock_banner')),
                ),
              ),
          isFalse,
        );
      },
    );

    testWidgets(
      'error banner Retry button stays clickable above bottom controls on compact 360x202',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(tester, bridge: bridge, size: const Size(360, 202));
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.notEmbeddable),
        );
        expect(
          find.byKey(const Key('web_player_error_banner')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('web_retry_button')));
        await tester.pump();
        expect(find.byKey(const Key('web_player_error_banner')), findsNothing);
        expect(bridge.loadedVideoIds.length, equals(2));
      },
    );

    testWidgets('keeps audio unmuted unless muted and handles arrow seek', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(tester, bridge: bridge, offsetSeconds: 60);
      await tester.tap(find.byKey(const Key('web_mute_button')));
      await tester.pump();
      final unMuteAfterMute = bridge.unMuteCalls;
      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      expect(bridge.unMuteCalls, equals(unMuteAfterMute));

      await tester.tap(find.byKey(const Key('web_mute_button')));
      await tester.pump();
      expect(bridge.unMuteCalls, equals(unMuteAfterMute + 1));

      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('fake_youtube_iframe'))),
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(bridge.seekCalls, equals([70.0]));
    });

    testWidgets(
      'resets dirty error/quality, shields empty-video thumbnail, and disposes bridge',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(tester, bridge: bridge, offsetSeconds: 60);
        await emitAndPump(tester, () => bridge.emitQuality('hd1080'));
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.notEmbeddable),
        );
        expect(find.textContaining('(notEmbeddable)'), findsOneWidget);

        final pauseBefore = bridge.pauseCalls;
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'none',
          youtubeId: null,
        );
        expect(find.byKey(const Key('fake_youtube_iframe')), findsOneWidget);
        expect(find.byKey(const Key('web_player_error_banner')), findsNothing);
        expect(find.byType(PointerInterceptor), findsOneWidget);
        expect(bridge.pauseCalls, equals(pauseBefore + 1));

        await tester.pumpWidget(const SizedBox.shrink());
        expect(bridge.disposed, isTrue);
      },
    );
  });
}
