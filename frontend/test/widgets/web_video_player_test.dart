import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/services/log_service.dart';
import 'package:flutter_app/services/playback_progress_service.dart';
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
  final _videoIdController = StreamController<String>.broadcast();
  final _errorController = StreamController<yt.YoutubeError>.broadcast();
  final _qualityController = StreamController<String?>.broadcast();
  final _rawMessageController = StreamController<String>.broadcast();

  final List<String> loadedVideoIds = [];
  final List<double> loadedStartSeconds = [];
  final List<String> cuedVideoIds = [];
  final List<bool> showControlsAtLoad = [];
  final List<double> seekCalls = [];
  final List<int> volumeCalls = [];
  int playCalls = 0;
  int pauseCalls = 0;
  int muteCalls = 0;
  int unMuteCalls = 0;
  bool disposed = false;
  bool _showYoutubeControls = false;
  final List<bool> showControlsCalls = [];
  int _playerGeneration = 0;

  @override
  bool get showYoutubeControls => _showYoutubeControls;

  @override
  void setShowYoutubeControls(bool show) {
    if (show == _showYoutubeControls) return;
    _showYoutubeControls = show;
    _playerGeneration++;
    showControlsCalls.add(show);
  }

  @override
  String? get playerId => 'YoutubeTest1';
  @override
  Stream<yt.PlayerState> get playerStateStream => _stateController.stream;
  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get durationStream => _durationController.stream;
  @override
  Stream<String> get videoIdStream => _videoIdController.stream;
  @override
  Stream<yt.YoutubeError> get errorStream => _errorController.stream;
  @override
  Stream<String?> get playbackQualityStream => _qualityController.stream;
  @override
  Stream<String> get rawIframeMessageStream => _rawMessageController.stream;

  void emitState(yt.PlayerState s) => _stateController.add(s);
  void emitPosition(Duration p) => _positionController.add(p);
  void emitDuration(Duration d) => _durationController.add(d);
  void emitVideoId(String id) => _videoIdController.add(id);
  void emitError(yt.YoutubeError e) => _errorController.add(e);
  void emitQuality(String? q) => _qualityController.add(q);
  void emitRawMessage(String raw) => _rawMessageController.add(raw);

  @override
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {
    loadedVideoIds.add(videoId);
    loadedStartSeconds.add(startSeconds);
    showControlsAtLoad.add(_showYoutubeControls);
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {
    cuedVideoIds.add(videoId);
    loadedStartSeconds.add(startSeconds);
    showControlsAtLoad.add(_showYoutubeControls);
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
  Widget buildPlayer(BuildContext context) => KeyedSubtree(
    key: ValueKey('fake_iframe_gen_$_playerGeneration'),
    child: const ColoredBox(
      key: Key('fake_youtube_iframe'),
      color: Color(0xFF111111),
    ),
  );

  @override
  void dispose() {
    disposed = true;
    _stateController.close();
    _positionController.close();
    _durationController.close();
    _videoIdController.close();
    _errorController.close();
    _qualityController.close();
    _rawMessageController.close();
  }
}

void main() {
  late Map<String, String> fakeWebStorage;

  setUp(() {
    LogService.instance.clear();
    fakeWebStorage = {};
    PlaybackProgressService.instance.resetForTesting();
    PlaybackProgressService.instance.webStorageOverride = fakeWebStorage;
  });

  tearDown(() {
    LogService.instance.clear();
    PlaybackProgressService.instance.webStorageOverride = null;
    PlaybackProgressService.instance.resetForTesting();
  });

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

    test('formatYoutubeQuality maps codes accurately', () {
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
    });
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
        await tester.tapAt(Offset(center.dx + 140, center.dy));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump(const Duration(milliseconds: 350));
        expect(bridge.pauseCalls, equals(pauseBefore + 1));
        expect(bridge.playCalls, equals(playBefore));
      },
    );

    testWidgets(
      'enforces 2.5s pause grace, 15s timeout, and pre-state position guard',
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
        await tester.pump(const Duration(milliseconds: 14900));
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
      },
    );

    testWidgets(
      'unlocks YouTube controls on pill tap, stays unlocked on 720p and 1080p, and resets stale quality on Done',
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

        // 1080p also stays unlocked so the iframe is never destroyed mid-selection.
        await emitAndPump(tester, () => bridge.emitQuality('hd1080'));
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsOneWidget,
        );
        expect(find.textContaining('1080p'), findsOneWidget);

        // Clicking Done locks back into custom controls and clears stale quality label.
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(find.text('Auto'), findsOneWidget);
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
        expect(find.textContaining('Error 101'), findsOneWidget);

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

  group('Web player error diagnostics and recovery UX', () {
    test(
      'parseWebIframeMessage filters playerId, rejects invalid codes, and parses PlayerError/AutoplayBlocked',
      () {
        final err5 = parseWebIframeMessage(
          '{"PlayerError":5,"playerId":"YoutubeTest1"}',
          expectedPlayerId: 'YoutubeTest1',
        );
        expect(err5?.rawErrorCode, 5);
        expect(err5?.autoplayBlocked, isFalse);

        final err153 = parseWebIframeMessage(
          '{"PlayerError":"153","playerId":"YoutubeTest1"}',
          expectedPlayerId: 'YoutubeTest1',
        );
        expect(err153?.rawErrorCode, 153);
        expect(err153?.autoplayBlocked, isFalse);

        final autoplay = parseWebIframeMessage(
          '{"AutoplayBlocked":"","playerId":"YoutubeTest1"}',
          expectedPlayerId: 'YoutubeTest1',
        );
        expect(autoplay?.rawErrorCode, isNull);
        expect(autoplay?.autoplayBlocked, isTrue);

        expect(
          parseWebIframeMessage(
            '{"PlayerError":153,"playerId":"OtherPlayer"}',
            expectedPlayerId: 'YoutubeTest1',
          ),
          isNull,
        );
        expect(
          parseWebIframeMessage('{"PlayerError":"abc","playerId":"Y1"}'),
          isNull,
        );
        expect(
          parseWebIframeMessage('{"PlayerError":0,"playerId":"Y1"}'),
          isNull,
        );
        expect(
          parseWebIframeMessage('{"PlayerError":-1,"playerId":"Y1"}'),
          isNull,
        );
        expect(
          parseWebIframeMessage('{"PlayerError":5,"playerId":""}'),
          isNull,
        );
        expect(
          parseWebIframeMessage('{"PlayerError":5,"playerId":123}'),
          isNull,
        );
        expect(parseWebIframeMessage('not-json'), isNull);
        expect(parseWebIframeMessage('{"PlayerError":5}'), isNull);
        expect(
          parseWebIframeMessage('{"StateChange":1,"playerId":"YoutubeTest1"}'),
          isNull,
        );
      },
    );

    test(
      'describeWebYoutubeError returns clean titles, prefers authoritative codes, and builds watch URI',
      () {
        final html5 = describeWebYoutubeError(
          yt.YoutubeError.html5Error,
          rawCode: 153,
        );
        expect(html5.code, 5);
        expect(html5.title, contains('Error 5'));
        expect(html5.title, isNot(contains('(html5Error)')));
        expect(html5.hint, contains('Show YouTube'));

        final err153 = describeWebYoutubeError(
          yt.YoutubeError.unknown,
          rawCode: 153,
        );
        expect(err153.code, 153);
        expect(err153.title, contains('Error 153'));
        expect(err153.title, isNot(contains('(unknown)')));
        expect(err153.hint, contains('Referer'));

        final unknown = describeWebYoutubeError(yt.YoutubeError.unknown);
        expect(unknown.hint, contains('Open on YouTube'));

        final notEmbed = describeWebYoutubeError(yt.YoutubeError.notEmbeddable);
        expect(notEmbed.code, 101);
        expect(notEmbed.title, contains('Error 101'));

        final notFound = describeWebYoutubeError(yt.YoutubeError.videoNotFound);
        expect(notFound.code, 100);
        expect(notFound.title, contains('Error 100'));

        expect(
          buildYoutubeWatchUri('KsEpi_OfBfo', 828).toString(),
          'https://www.youtube.com/watch?v=KsEpi_OfBfo&t=828s',
        );
        expect(
          buildYoutubeWatchUri('KsEpi_OfBfo', -5).toString(),
          'https://www.youtube.com/watch?v=KsEpi_OfBfo',
        );
      },
    );

    testWidgets(
      'error banner hides raw enum suffix, hides inert controls, supports Show YouTube -> Done, and logs rich diagnostics',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          matchId: 'match_123',
          youtubeId: 'yt_abc',
          offsetSeconds: 60,
        );

        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );

        expect(
          find.byKey(const Key('web_player_error_banner')),
          findsOneWidget,
        );
        expect(find.textContaining('Error 5'), findsOneWidget);
        expect(find.textContaining('(html5Error)'), findsNothing);
        expect(find.textContaining('Show YouTube to inspect'), findsOneWidget);
        expect(find.byKey(const Key('web_retry_button')), findsOneWidget);
        expect(
          find.byKey(const Key('web_error_show_youtube_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('web_error_open_youtube_button')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsNothing);
        expect(find.byKey(const Key('player_diagnostics_badge')), findsNothing);
        expect(
          LogService.instance.logs.any(
            (l) => l.message.contains(
              '[WTT_WEB_PLAYER] error=html5Error code=5 yt=yt_abc match=match_123 offset=60s',
            ),
          ),
          isTrue,
        );

        // Show YouTube hides our error banner so the iframe message is visible.
        await tester.tap(
          find.byKey(const Key('web_error_show_youtube_button')),
        );
        await tester.pump();
        expect(find.byKey(const Key('web_player_error_banner')), findsNothing);
        expect(
          find.byKey(const Key('web_youtube_controls_done_button')),
          findsOneWidget,
        );
        expect(find.textContaining('Inspect YouTube player'), findsOneWidget);

        // Clicking Done brings the error banner back cleanly.
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('web_player_error_banner')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'raw PlayerError 153 updates banner in either arrival order and ignores foreign playerId',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          matchId: 'match_a',
          youtubeId: 'yt_a',
        );

        // Foreign playerId must be ignored.
        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"PlayerError":153,"playerId":"ForeignPlayer"}',
          ),
        );
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.unknown),
        );
        expect(find.textContaining('Error 153'), findsNothing);

        // Arriving AFTER errorStream(unknown) refines the banner to Error 153.
        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"PlayerError":153,"playerId":"YoutubeTest1"}',
          ),
        );
        expect(find.textContaining('Error 153'), findsOneWidget);

        // Match switch clears stale rawErrorCode; arriving BEFORE errorStream works too.
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          matchId: 'match_b',
          youtubeId: 'yt_b',
        );
        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"PlayerError":153,"playerId":"YoutubeTest1"}',
          ),
        );
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.unknown),
        );
        expect(find.textContaining('Error 153'), findsOneWidget);
      },
    );

    testWidgets(
      'AutoplayBlocked shows compact hint, ignores active playback, and clears on position advance',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(360, 202),
          matchId: 'match_auto',
          youtubeId: 'yt_auto',
          offsetSeconds: 60,
        );

        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"AutoplayBlocked":"","playerId":"YoutubeTest1"}',
          ),
        );
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(find.byKey(const Key('web_player_status_hint')), findsOneWidget);
        expect(
          LogService.instance.logs.any(
            (l) => l.message.contains('autoplay_blocked'),
          ),
          isTrue,
        );

        // Playing state clears hint and ignores late AutoplayBlocked.
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);

        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"AutoplayBlocked":"","playerId":"YoutubeTest1"}',
          ),
        );
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);

        // Position advance during loading clears stale rawErrorCode.
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          matchId: 'match_pos',
          youtubeId: 'yt_pos',
          offsetSeconds: 60,
        );
        await emitAndPump(
          tester,
          () => bridge.emitRawMessage(
            '{"PlayerError":153,"playerId":"YoutubeTest1"}',
          ),
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 62)),
        );
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.unknown),
        );
        expect(find.textContaining('Error 153'), findsNothing);
      },
    );

    testWidgets(
      'Open on YouTube button launches watch URL and logs when launch returns false',
      (tester) async {
        const channel = MethodChannel('plugins.flutter.io/url_launcher');
        final launchedUrls = <String>[];
        var nextResult = true;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'launch' || call.method == 'launchUrl') {
                final args = call.arguments;
                if (args is Map && args['url'] is String) {
                  launchedUrls.add(args['url'] as String);
                }
                return nextResult;
              }
              return false;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          youtubeId: 'yt_abc',
          offsetSeconds: 60,
        );

        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.notEmbeddable),
        );
        await tester.tap(
          find.byKey(const Key('web_error_open_youtube_button')),
        );
        await tester.pump();

        expect(launchedUrls, ['https://www.youtube.com/watch?v=yt_abc&t=60s']);
        expect(
          LogService.instance.logs.any(
            (l) => l.message.contains('open_external_youtube'),
          ),
          isTrue,
        );

        nextResult = false;
        await tester.tap(
          find.byKey(const Key('web_error_open_youtube_button')),
        );
        await tester.pump();
        expect(
          LogService.instance.logs.any(
            (l) => l.message.contains('returned false'),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'compact 360x202 fullscreen error banner fits cleanly without overlapping Back and retries',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(360, 202),
          isFullscreen: true,
        );

        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('web_retry_button')), findsOneWidget);
        expect(
          find.byKey(const Key('web_error_show_youtube_button')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('web_error_open_youtube_button')),
          findsOneWidget,
        );
        expect(find.textContaining('Often caused by'), findsNothing);
        expect(
          tester
              .getRect(find.byKey(const Key('web_back_button')))
              .overlaps(
                tester.getRect(
                  find.byKey(const Key('web_player_error_banner')),
                ),
              ),
          isFalse,
        );

        await tester.tap(find.byKey(const Key('web_retry_button')));
        await tester.pump();
        expect(find.byKey(const Key('web_player_error_banner')), findsNothing);
        expect(bridge.loadedVideoIds.length, 2);
      },
    );

    testWidgets(
      'loading timeout logs video context and shows status hint with current quality',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(1280, 720),
          matchId: 'match_123',
          youtubeId: 'yt_abc',
        );

        await emitAndPump(tester, () => bridge.emitQuality('hd720'));
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.unStarted),
        );
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);

        await tester.pump(const Duration(milliseconds: 5100));

        expect(find.byKey(const Key('web_player_status_hint')), findsOneWidget);
        expect(find.textContaining('720p • HTML5'), findsOneWidget);
        expect(
          LogService.instance.logs.any(
            (l) => l.message.contains(
              'loading_timeout (15s) yt=yt_abc match=match_123 lastState=unStarted',
            ),
          ),
          isTrue,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);
      },
    );
  });

  group('Playback progress persistence & resume', () {
    testWidgets(
      'resumes from saved position on load and accepts ticks near resumed position while loading',
      (tester) async {
        await PlaybackProgressService.instance.saveProgress(
          matchId: 'match_resume',
          positionSeconds: 240,
          defaultOffsetSeconds: 60,
          matchDurationSeconds: 600,
          youtubeId: 'yt_resume',
        );

        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_resume',
          youtubeId: 'yt_resume',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        expect(bridge.loadedStartSeconds, equals([240.0]));
        expect(find.text('03:00'), findsOneWidget);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 242)),
        );

        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(find.text('03:02'), findsOneWidget);
      },
    );

    testWidgets('restarts completed match (>= 95%) from default offset', (
      tester,
    ) async {
      await PlaybackProgressService.instance.saveProgress(
        matchId: 'match_done',
        positionSeconds: 650,
        defaultOffsetSeconds: 60,
        matchDurationSeconds: 600,
        youtubeId: 'yt_done',
      );

      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_done',
        youtubeId: 'yt_done',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      expect(bridge.loadedStartSeconds, equals([60.0]));
    });

    testWidgets('saves periodically every 5s during playback', (tester) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_periodic',
        youtubeId: 'yt_periodic',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 125)),
      );
      await tester.pump(const Duration(seconds: 5));

      expect(
        PlaybackProgressService.instance
            .getMetadata('match_periodic')
            ?.positionSeconds,
        equals(125),
      );
      expect(
        PlaybackProgressService.instance.getProgressRatio(
          matchId: 'match_periodic',
          defaultOffsetSeconds: 60,
          matchDurationSeconds: 600,
          youtubeId: 'yt_periodic',
        ),
        closeTo(65 / 600, 0.001),
      );
    });

    testWidgets('deduplicates unchanged save on UI pause', (tester) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_dedup',
        youtubeId: 'yt_dedup',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 125)),
      );
      await tester.pump(const Duration(seconds: 5));

      // Controls auto-hide after 3s during the 5s timer pump; tap body to reveal them first.
      await tester.tap(find.byType(WebVideoPlayerWidget));
      await tester.pump(const Duration(milliseconds: 350));

      final savesBeforePause = LogService.instance.logs
          .where((l) => l.message.contains('[PROGRESS] saveProgress:'))
          .length;
      await tester.tap(find.byKey(const Key('web_play_pause_button')));
      await tester.pump();
      expect(
        LogService.instance.logs.any((l) => l.message.contains('user_pause')),
        isTrue,
      );
      final savesAfterPause = LogService.instance.logs
          .where((l) => l.message.contains('[PROGRESS] saveProgress:'))
          .length;
      expect(savesAfterPause, equals(savesBeforePause));
    });

    testWidgets('saves immediately on external PlayerState.paused', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_ext_pause',
        youtubeId: 'yt_ext_pause',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 190)),
      );
      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.paused));

      expect(
        PlaybackProgressService.instance
            .getMetadata('match_ext_pause')
            ?.positionSeconds,
        equals(190),
      );
    });

    testWidgets('saves immediately on keyboard seek', (tester) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_seek',
        youtubeId: 'yt_seek',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 190)),
      );
      await tester.tapAt(
        tester.getCenter(find.byKey(const Key('fake_youtube_iframe'))),
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();

      expect(
        PlaybackProgressService.instance
            .getMetadata('match_seek')
            ?.positionSeconds,
        equals(200),
      );
    });

    testWidgets('saves on PlayerState.ended and clears in-progress ratio', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_ended',
        youtubeId: 'yt_ended',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 655)),
      );
      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.ended));

      expect(
        PlaybackProgressService.instance
            .getMetadata('match_ended')
            ?.positionSeconds,
        equals(655),
      );
      expect(
        PlaybackProgressService.instance.getProgressRatio(
          matchId: 'match_ended',
          defaultOffsetSeconds: 60,
          matchDurationSeconds: 600,
          youtubeId: 'yt_ended',
        ),
        isNull,
      );
    });

    testWidgets(
      'ignores uncommitted drag preview on 5s timer and AppLifecycleState.hidden',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_drag',
          youtubeId: 'yt_drag',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 120)),
        );

        final barRect = tester.getRect(
          find.byKey(const Key('draggable_progress_bar')),
        );
        final gesture = await tester.startGesture(
          Offset(barRect.left + barRect.width * 0.1, barRect.center.dy),
        );
        await gesture.moveTo(
          Offset(barRect.left + barRect.width * 0.9, barRect.center.dy),
        );
        await tester.pump();

        await tester.pump(const Duration(seconds: 5));
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_drag')
              ?.positionSeconds,
          equals(120),
        );

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_drag')
              ?.positionSeconds,
          equals(120),
        );

        await gesture.cancel();
        await tester.pump();
      },
    );

    testWidgets(
      'saves outgoing match and resumes incoming match on switch while updating sibling listener safely',
      (tester) async {
        await PlaybackProgressService.instance.saveProgress(
          matchId: 'match_b',
          positionSeconds: 420,
          defaultOffsetSeconds: 60,
          matchDurationSeconds: 600,
          youtubeId: 'yt_b',
        );

        final bridge = _FakeWebYoutubeBridge();
        Widget buildHost({required String matchId, required String youtubeId}) {
          return MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ListenableBuilder(
                    listenable: PlaybackProgressService.instance,
                    builder: (context, _) {
                      final ratio = PlaybackProgressService.instance
                          .getProgressRatio(
                            matchId: 'match_a',
                            defaultOffsetSeconds: 60,
                            matchDurationSeconds: 600,
                            youtubeId: 'yt_a',
                          );
                      return Text(
                        'ratio:${ratio?.toStringAsFixed(2) ?? 'none'}',
                      );
                    },
                  ),
                  Expanded(
                    child: WebVideoPlayerWidget(
                      matchId: matchId,
                      youtubeId: youtubeId,
                      imageUrl: '',
                      offsetSeconds: 60,
                      matchDurationSeconds: 600,
                      onDoubleTap: () {},
                      createBridge: () => bridge,
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        await tester.pumpWidget(
          buildHost(matchId: 'match_a', youtubeId: 'yt_a'),
        );
        await tester.pump();
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 180)),
        );

        await tester.pumpWidget(
          buildHost(matchId: 'match_b', youtubeId: 'yt_b'),
        );
        await tester.pump();
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_a')
              ?.positionSeconds,
          equals(180),
        );
        expect(find.text('ratio:0.20'), findsOneWidget);
        expect(bridge.loadedStartSeconds.last, equals(420.0));
      },
    );

    testWidgets(
      'saves progress on dispose without triggering build-phase errors on sibling listener',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        Widget buildHost({required bool showPlayer}) {
          return MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ListenableBuilder(
                    listenable: PlaybackProgressService.instance,
                    builder: (context, _) {
                      final ratio = PlaybackProgressService.instance
                          .getProgressRatio(
                            matchId: 'match_disp',
                            defaultOffsetSeconds: 60,
                            matchDurationSeconds: 600,
                            youtubeId: 'yt_disp',
                          );
                      return Text(
                        'ratio:${ratio?.toStringAsFixed(2) ?? 'none'}',
                      );
                    },
                  ),
                  if (showPlayer)
                    Expanded(
                      child: WebVideoPlayerWidget(
                        matchId: 'match_disp',
                        youtubeId: 'yt_disp',
                        imageUrl: '',
                        offsetSeconds: 60,
                        matchDurationSeconds: 600,
                        onDoubleTap: () {},
                        createBridge: () => bridge,
                      ),
                    ),
                ],
              ),
            ),
          );
        }

        await tester.pumpWidget(buildHost(showPlayer: true));
        await tester.pump();
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 450)),
        );

        await tester.pumpWidget(buildHost(showPlayer: false));
        await tester.pump();
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_disp')
              ?.positionSeconds,
          equals(450),
        );
        expect(find.text('ratio:0.65'), findsOneWidget);
      },
    );

    testWidgets('saves outgoing offset when offsetSeconds changes', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_offset',
        youtubeId: 'yt_offset',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );
      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 150)),
      );

      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_offset',
        youtubeId: 'yt_offset',
        offsetSeconds: 200,
        matchDurationSeconds: 600,
      );
      await tester.pump();

      expect(
        PlaybackProgressService.instance
            .getMetadata('match_offset')
            ?.positionSeconds,
        equals(150),
      );
      expect(bridge.loadedStartSeconds.last, equals(200.0));
    });

    testWidgets(
      'preserves watched position immediately when offsetSeconds shifts below current position',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_offset_keep',
          youtubeId: 'yt_offset_keep',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 150)),
        );

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_offset_keep',
          youtubeId: 'yt_offset_keep',
          offsetSeconds: 100,
          matchDurationSeconds: 600,
        );
        await tester.pump();

        expect(
          PlaybackProgressService.instance
              .getMetadata('match_offset_keep')
              ?.positionSeconds,
          equals(150),
        );
        expect(bridge.loadedStartSeconds.last, equals(150.0));
      },
    );

    testWidgets('saves immediately on AppLifecycleState.hidden', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_lifecycle',
        youtubeId: 'yt_life',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 210)),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();

      final raw = fakeWebStorage['wtt_playback_progress_v1'];
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      final entry = decoded['match_lifecycle'] as Map<String, dynamic>;
      expect(entry['position_seconds'], equals(210));
    });

    testWidgets(
      'never clobbers saved progress for unstarted or immediately errored match',
      (tester) async {
        await PlaybackProgressService.instance.saveProgress(
          matchId: 'match_keep',
          positionSeconds: 300,
          defaultOffsetSeconds: 60,
          matchDurationSeconds: 600,
          youtubeId: 'yt_keep',
        );

        final cueBridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: cueBridge,
          matchId: 'match_keep',
          youtubeId: 'yt_keep',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
          autoPlay: false,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_keep')
              ?.positionSeconds,
          equals(300),
        );

        final errBridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: errBridge,
          matchId: 'match_keep',
          youtubeId: 'yt_keep',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
          autoPlay: true,
        );
        await emitAndPump(
          tester,
          () => errBridge.emitError(yt.YoutubeError.html5Error),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_keep')
              ?.positionSeconds,
          equals(300),
        );
      },
    );

    testWidgets('retry after mid-match error resumes from watched position', (
      tester,
    ) async {
      final bridge = _FakeWebYoutubeBridge();
      await pumpWebPlayer(
        tester,
        bridge: bridge,
        matchId: 'match_retry',
        youtubeId: 'yt_retry',
        offsetSeconds: 60,
        matchDurationSeconds: 600,
      );

      await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.playing));
      await emitAndPump(
        tester,
        () => bridge.emitPosition(const Duration(seconds: 180)),
      );
      await emitAndPump(
        tester,
        () => bridge.emitError(yt.YoutubeError.html5Error),
      );

      await tester.tap(find.byKey(const Key('web_retry_button')));
      await tester.pump();

      expect(bridge.loadedStartSeconds.last, equals(180.0));
    });
  });

  group('Unified controls styling & YouTube controls=0 toggle', () {
    testWidgets(
      'starts with controls=0, toggles to controls=1 on pill tap, and back on Done at same timestamp',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_toggle',
          youtubeId: 'yt_toggle',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.showControlsCalls, isEmpty);
        expect(find.byKey(const ValueKey('fake_iframe_gen_0')), findsOneWidget);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 185)),
        );

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();

        expect(bridge.showYoutubeControls, isTrue);
        expect(bridge.showControlsCalls, equals([true]));
        expect(find.byKey(const ValueKey('fake_iframe_gen_1')), findsOneWidget);
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
        expect(bridge.loadedStartSeconds.last, equals(185.0));
        expect(
          PlaybackProgressService.instance
              .getMetadata('match_toggle')
              ?.positionSeconds,
          equals(185),
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);

        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.showControlsCalls, equals([true, false]));
        expect(find.byKey(const ValueKey('fake_iframe_gen_2')), findsOneWidget);
        expect(bridge.loadedStartSeconds.last, equals(185.0));
      },
    );

    testWidgets(
      'loads (not cues) when unlocking while paused so YouTube gear shows, and preserves mute across toggles',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_paused',
          youtubeId: 'yt_paused',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 140)),
        );

        await tester.tap(find.byKey(const Key('web_mute_button')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();

        final muteBeforeUnlock = bridge.muteCalls;
        final unMuteBeforeUnlock = bridge.unMuteCalls;
        final loadsBeforeUnlock = bridge.loadedVideoIds.length;
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();

        expect(bridge.showYoutubeControls, isTrue);
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeUnlock + 1));
        expect(bridge.loadedVideoIds.last, equals('yt_paused'));
        expect(bridge.loadedStartSeconds.last, equals(140.0));
        expect(bridge.muteCalls, greaterThan(muteBeforeUnlock));
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));

        // Simulate unlocked player finishing load while muted and paused.
        final pauseBeforePlaying = bridge.pauseCalls;
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(bridge.pauseCalls, equals(pauseBeforePlaying + 1));
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));

        final muteBeforeLock = bridge.muteCalls;
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.cuedVideoIds.last, equals('yt_paused'));
        expect(bridge.loadedStartSeconds.last, equals(140.0));
        expect(bridge.muteCalls, greaterThan(muteBeforeLock));
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));
      },
    );

    testWidgets(
      'keeps match paused and restores audio when unlocking unmuted paused player',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_paused_unmuted',
          youtubeId: 'yt_paused_unmuted',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 140)),
        );

        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();

        final muteBeforeUnlock = bridge.muteCalls;
        final unMuteBeforeUnlock = bridge.unMuteCalls;
        final loadsBeforeUnlock = bridge.loadedVideoIds.length;
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();

        expect(bridge.showYoutubeControls, isTrue);
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeUnlock + 1));
        expect(bridge.loadedVideoIds.last, equals('yt_paused_unmuted'));
        expect(bridge.loadedStartSeconds.last, equals(140.0));
        expect(bridge.muteCalls, greaterThan(muteBeforeUnlock));
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));

        final pauseBeforePlaying = bridge.pauseCalls;
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(bridge.pauseCalls, equals(pauseBeforePlaying + 1));
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(bridge.unMuteCalls, equals(unMuteBeforeUnlock));

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(bridge.unMuteCalls, greaterThan(unMuteBeforeUnlock));

        final cuedBeforeLock = bridge.cuedVideoIds.length;
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.cuedVideoIds.length, equals(cuedBeforeLock + 1));
        expect(bridge.cuedVideoIds.last, equals('yt_paused_unmuted'));
        expect(bridge.loadedStartSeconds.last, equals(140.0));
      },
    );

    testWidgets(
      'stays paused when Done is clicked before paused unlock finishes loading',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_done_mid_reload',
          youtubeId: 'yt_done_mid_reload',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 120)),
        );
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(bridge.showYoutubeControls, isTrue);

        final cuedBeforeLock = bridge.cuedVideoIds.length;
        final loadsBeforeLock = bridge.loadedVideoIds.length;
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.cuedVideoIds.length, equals(cuedBeforeLock + 1));
        expect(bridge.cuedVideoIds.last, equals('yt_done_mid_reload'));
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeLock));
      },
    );

    testWidgets(
      'shows status hint if unlocked iframe reload times out after 15s',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_unlock_timeout',
          youtubeId: 'yt_unlock_timeout',
        );

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 10));
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);

        await tester.pump(const Duration(milliseconds: 5100));
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(find.byKey(const Key('web_player_status_hint')), findsOneWidget);
        expect(
          find.textContaining('press Play in YouTube or click Done'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'stays unlocked on hd1080 until Done and clears stale quality on reload',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_hd',
          youtubeId: 'yt_hd',
        );

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(bridge.showYoutubeControls, isTrue);

        await emitAndPump(tester, () => bridge.emitQuality('hd1080'));

        expect(bridge.showYoutubeControls, isTrue);
        expect(bridge.showControlsCalls, equals([true]));
        expect(find.textContaining('1080p'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.showControlsCalls, equals([true, false]));
        expect(find.text('Auto'), findsOneWidget);
      },
    );

    testWidgets(
      'match switch while unlocked resets controls back to controls=0 before loading new match',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_a',
          youtubeId: 'yt_a',
        );

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(bridge.showYoutubeControls, isTrue);

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_b',
          youtubeId: 'yt_b',
        );

        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.loadedVideoIds.last, equals('yt_b'));
        expect(bridge.showControlsAtLoad.last, isFalse);
      },
    );

    testWidgets(
      'error banner Show YouTube and Done do not recreate the iframe',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_err',
          youtubeId: 'yt_err',
        );

        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );
        await tester.tap(
          find.byKey(const Key('web_error_show_youtube_button')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showControlsCalls, isEmpty);
        expect(bridge.loadedVideoIds.length, equals(1));
      },
    );

    testWidgets(
      'centers native-sized blue #0D7FF2 Play/Pause button on desktop and switches icon on playback',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_style',
          youtubeId: 'yt_style',
          autoPlay: false,
        );

        final playerCenter = tester.getCenter(
          find.byKey(const Key('fake_youtube_iframe')),
        );
        final buttonCenter = tester.getCenter(
          find.byKey(const Key('web_play_pause_button')),
        );
        expect(buttonCenter.dx, closeTo(playerCenter.dx, 1.0));
        expect(buttonCenter.dy, closeTo(playerCenter.dy, 1.0));
        expect(find.byKey(const Key('web_center_play_button')), findsOneWidget);
        expect(find.byKey(const Key('web_play_pause_button')), findsOneWidget);

        final centerIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('web_center_play_button')),
            matching: find.byType(Icon),
          ),
        );
        expect(centerIcon.icon, equals(Icons.play_arrow));
        expect(centerIcon.color, equals(Colors.white));
        expect(centerIcon.size, equals(44));

        final centerMaterial = tester.widget<Material>(
          find
              .ancestor(
                of: find.byKey(const Key('web_play_pause_button')),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(centerMaterial.color, equals(const Color(0xFF0D7FF2)));
        final centerShape = centerMaterial.shape! as CircleBorder;
        expect(centerShape.side.color, equals(Colors.white));
        expect(centerShape.side.width, equals(3.5));

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );

        final playingIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('web_center_play_button')),
            matching: find.byType(Icon),
          ),
        );
        expect(playingIcon.icon, equals(Icons.pause));
        expect(playingIcon.size, equals(44));
      },
    );

    testWidgets(
      'places progress bar flush-left with Mute and Fullscreen controls on the right',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_bottom_bar',
          youtubeId: 'yt_bottom_bar',
          autoPlay: false,
        );

        final playerRect = tester.getRect(
          find.byKey(const Key('fake_youtube_iframe')),
        );
        final barRect = tester.getRect(find.byType(WebMatchProgressBar));
        final muteRect = tester.getRect(
          find.byKey(const Key('web_mute_button')),
        );
        final fullscreenRect = tester.getRect(
          find.byKey(const Key('web_fullscreen_button')),
        );

        expect(barRect.left - playerRect.left, lessThanOrEqualTo(32));
        expect(barRect.right, lessThan(muteRect.left));
        expect(muteRect.right, lessThan(fullscreenRect.left));
      },
    );

    testWidgets(
      'shows centered 32px Play/Pause button on compact 360x202 without overlapping top or bottom bars',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(360, 202),
          matchId: 'match_compact_center',
          youtubeId: 'yt_compact_center',
          autoPlay: false,
        );

        final icon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('web_center_play_button')),
            matching: find.byType(Icon),
          ),
        );
        expect(icon.size, equals(32));

        final buttonRect = tester.getRect(
          find.byKey(const Key('web_play_pause_button')),
        );
        final pillRect = tester.getRect(
          find.byKey(const Key('player_diagnostics_badge')),
        );
        final barCardRect = tester.getRect(find.byType(WebMatchProgressBar));
        expect(buttonRect.overlaps(pillRect), isFalse);
        expect(buttonRect.overlaps(barCardRect), isFalse);
      },
    );

    testWidgets(
      'preserves mute when switching matches or retrying while YouTube controls are unlocked',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_mute_a',
          youtubeId: 'yt_mute_a',
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await tester.tap(find.byKey(const Key('web_mute_button')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        expect(bridge.showYoutubeControls, isTrue);

        final muteBeforeSwitch = bridge.muteCalls;
        final unMuteBeforeSwitch = bridge.unMuteCalls;
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_mute_b',
          youtubeId: 'yt_mute_b',
        );
        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.muteCalls, greaterThan(muteBeforeSwitch));
        expect(bridge.unMuteCalls, equals(unMuteBeforeSwitch));

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();
        final muteBeforeRetry = bridge.muteCalls;
        final unMuteBeforeRetry = bridge.unMuteCalls;
        await tester.tap(find.byKey(const Key('web_retry_button')));
        await tester.pump();
        expect(bridge.showYoutubeControls, isFalse);
        expect(bridge.muteCalls, greaterThan(muteBeforeRetry));
        expect(bridge.unMuteCalls, equals(unMuteBeforeRetry));
      },
    );

    testWidgets(
      'Done after error recovery from Show YouTube does not reload an already controls=0 iframe',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_err_rec',
          youtubeId: 'yt_err_rec',
        );
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );
        await tester.tap(
          find.byKey(const Key('web_error_show_youtube_button')),
        );
        await tester.pump();
        expect(bridge.showYoutubeControls, isFalse);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        final loadsBeforeDone = bridge.loadedVideoIds.length;
        final cuesBeforeDone = bridge.cuedVideoIds.length;
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(bridge.showControlsCalls, isEmpty);
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeDone));
        expect(bridge.cuedVideoIds.length, equals(cuesBeforeDone));
      },
    );
  });

  group('Ad detection & zero-reload overlay pass-through', () {
    test(
      'YoutubeValueFilter surfaces pre-roll ad videoId and duration after match switch without leaking stale previous video',
      () {
        final filter = YoutubeValueFilter();
        final matchA = yt.YoutubePlayerValue(
          playerState: yt.PlayerState.playing,
          error: yt.YoutubeError.none,
          metaData: const yt.YoutubeMetaData(
            videoId: 'yt_a',
            duration: Duration(seconds: 1200),
          ),
        );
        filter.onLoadVideo('yt_b', currentValue: matchA);
        expect(filter.process(matchA).isEmpty, isTrue);

        final ad = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.playing,
            error: yt.YoutubeError.none,
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_ad_99',
              duration: Duration(seconds: 15),
            ),
          ),
        );
        expect(ad.videoId, equals('yt_ad_99'));
        expect(ad.duration, equals(const Duration(seconds: 15)));
        expect(ad.state, equals(yt.PlayerState.playing));

        final matchB = filter.process(
          yt.YoutubePlayerValue(
            playerState: yt.PlayerState.playing,
            error: yt.YoutubeError.none,
            metaData: const yt.YoutubeMetaData(
              videoId: 'yt_b',
              duration: Duration(seconds: 3600),
            ),
          ),
        );
        expect(matchB.videoId, equals('yt_b'));
        expect(matchB.duration, equals(const Duration(seconds: 3600)));
      },
    );

    test(
      'isLikelyYoutubeAd detects videoId mismatch, short duration, and below-offset position without false positives',
      () {
        expect(
          isLikelyYoutubeAd(
            expectedVideoId: 'yt_match',
            activeVideoId: 'yt_ad',
            streamDuration: const Duration(seconds: 600),
            position: const Duration(seconds: 120),
            matchOffsetSeconds: 0,
            matchDurationSeconds: 600,
            isPlaying: false,
          ),
          isTrue,
        );
        expect(
          isLikelyYoutubeAd(
            expectedVideoId: 'yt_match',
            activeVideoId: 'yt_match',
            streamDuration: const Duration(seconds: 30),
            position: const Duration(seconds: 5),
            matchOffsetSeconds: 0,
            matchDurationSeconds: 600,
            isPlaying: true,
          ),
          isTrue,
        );
        expect(
          isLikelyYoutubeAd(
            expectedVideoId: 'yt_match',
            activeVideoId: 'yt_match',
            streamDuration: const Duration(seconds: 3600),
            position: const Duration(seconds: 8),
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
          ),
          isTrue,
        );
        expect(
          isLikelyYoutubeAd(
            expectedVideoId: 'yt_match',
            activeVideoId: 'yt_match',
            streamDuration: const Duration(seconds: 3600),
            position: const Duration(seconds: 820),
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
          ),
          isFalse,
        );
        expect(
          isLikelyYoutubeAd(
            expectedVideoId: 'yt_match',
            activeVideoId: 'yt_match',
            streamDuration: const Duration(seconds: 120),
            position: const Duration(seconds: 20),
            matchOffsetSeconds: 0,
            matchDurationSeconds: 120,
            isPlaying: true,
          ),
          isFalse,
        );
      },
    );

    test(
      'WebAdPlaybackTracker suppresses pass-through after manual dismiss until match resumes or a new ad starts',
      () {
        final tracker = WebAdPlaybackTracker();
        expect(
          tracker.update(
            expectedVideoId: 'yt_match',
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
            activeVideoId: 'yt_ad_1',
            reportedDuration: const Duration(seconds: 15),
            reportedPosition: const Duration(seconds: 3),
          ),
          isTrue,
        );
        expect(tracker.isPassThroughActive, isTrue);

        tracker.dismissPassThrough();
        expect(tracker.isAdDetected, isTrue);
        expect(tracker.isPassThroughActive, isFalse);

        // Same ad ticks stay suppressed.
        expect(
          tracker.update(
            expectedVideoId: 'yt_match',
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
            reportedPosition: const Duration(seconds: 6),
          ),
          isFalse,
        );
        expect(tracker.isPassThroughActive, isFalse);

        // A new ad videoId clears suppression and activates pass-through again.
        expect(
          tracker.update(
            expectedVideoId: 'yt_match',
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
            activeVideoId: 'yt_ad_2',
          ),
          isTrue,
        );
        expect(tracker.isPassThroughActive, isTrue);

        // Returning to the match clears stale ad position so pass-through closes.
        expect(
          tracker.update(
            expectedVideoId: 'yt_match',
            matchOffsetSeconds: 828,
            matchDurationSeconds: 1800,
            isPlaying: true,
            activeVideoId: 'yt_match',
            reportedDuration: const Duration(seconds: 3600),
          ),
          isTrue,
        );
        expect(tracker.isAdDetected, isFalse);
        expect(tracker.isPassThroughActive, isFalse);
      },
    );

    test(
      'WebAdPlaybackTracker keeps Signal 2/3 ads active across pause and preserves Signal 3 across initial 0->long duration',
      () {
        final tracker = WebAdPlaybackTracker();
        tracker.update(
          expectedVideoId: 'yt_match',
          matchOffsetSeconds: 828,
          matchDurationSeconds: 1800,
          isPlaying: true,
          reportedPosition: const Duration(seconds: 5),
        );
        expect(tracker.isPassThroughActive, isTrue);

        // Initial 0 -> 3600s duration report must not wipe an active ad position.
        tracker.update(
          expectedVideoId: 'yt_match',
          matchOffsetSeconds: 828,
          matchDurationSeconds: 1800,
          isPlaying: true,
          reportedDuration: const Duration(seconds: 3600),
        );
        expect(tracker.isPassThroughActive, isTrue);

        // Pausing the ad keeps pass-through active so Skip/Play stays clickable.
        tracker.update(
          expectedVideoId: 'yt_match',
          matchOffsetSeconds: 828,
          matchDurationSeconds: 1800,
          isPlaying: false,
        );
        expect(tracker.isPassThroughActive, isTrue);

        // Returning to the match position clears pass-through.
        tracker.update(
          expectedVideoId: 'yt_match',
          matchOffsetSeconds: 828,
          matchDurationSeconds: 1800,
          isPlaying: true,
          reportedPosition: const Duration(seconds: 830),
        );
        expect(tracker.isPassThroughActive, isFalse);
      },
    );

    testWidgets(
      'hides overlay without reloading iframe during videoId-detected ad and auto-restores on match return',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_vid',
          youtubeId: 'yt_match',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        final loadsBeforeAd = bridge.loadedVideoIds.length;
        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_vid'));

        expect(bridge.showControlsCalls, isEmpty);
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeAd));
        expect(find.byKey(const Key('draggable_progress_bar')), findsNothing);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Ad playing — click Skip in YouTube'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('web_buffering_indicator')), findsNothing);
        expect(find.byKey(const Key('web_player_status_hint')), findsNothing);

        await emitAndPump(tester, () => bridge.emitVideoId('yt_match'));
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
        expect(bridge.showControlsCalls, isEmpty);
      },
    );

    testWidgets(
      'shields match progress, duration, and ended state during ad playback',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_shield',
          youtubeId: 'yt_match',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_vid'));
        await emitAndPump(
          tester,
          () => bridge.emitDuration(const Duration(seconds: 15)),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 5)),
        );
        await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.ended));

        expect(
          PlaybackProgressService.instance.getResumePositionSync(
            matchId: 'match_ad_shield',
            defaultOffsetSeconds: 60,
            matchDurationSeconds: 600,
            youtubeId: 'yt_match',
          ),
          equals(60),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        // Returning to the match videoId clears stale short ad duration immediately.
        await emitAndPump(tester, () => bridge.emitVideoId('yt_match'));
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'keeps ad pass-through active when a position- or duration-detected ad is paused',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_pause',
          youtubeId: 'yt_match',
          offsetSeconds: 828,
          matchDurationSeconds: 1800,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitDuration(const Duration(seconds: 30)),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsNothing);

        await emitAndPump(
          tester,
          () => bridge.emitDuration(const Duration(seconds: 3600)),
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
      },
    );

    testWidgets(
      'pressing Space during paused unlock reload plays instead of re-pausing',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_space_reload',
          youtubeId: 'yt_space_reload',
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pump();

        final playBefore = bridge.playCalls;
        final pauseBefore = bridge.pauseCalls;
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );

        expect(bridge.playCalls, equals(playBefore + 1));
        expect(bridge.pauseCalls, equals(pauseBefore));
      },
    );

    testWidgets(
      'triggers ad pass-through on below-offset position or short duration and auto-restores when match resumes',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_pos',
          youtubeId: 'yt_match',
          offsetSeconds: 828,
          matchDurationSeconds: 1800,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 5)),
        );

        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsNothing);
        expect(bridge.showControlsCalls, isEmpty);

        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 830)),
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );

        // Short duration triggers pass-through even when videoId stays the same.
        await emitAndPump(
          tester,
          () => bridge.emitDuration(const Duration(seconds: 30)),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
        await emitAndPump(
          tester,
          () => bridge.emitDuration(const Duration(seconds: 3600)),
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
      },
    );

    testWidgets(
      'Done button dismisses ad pass-through without reloading iframe and stays dismissed across ticks of the same ad',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_done',
          youtubeId: 'yt_match',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_1'));
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        final loadsBeforeDone = bridge.loadedVideoIds.length;
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();

        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
        expect(bridge.showControlsCalls, isEmpty);
        expect(bridge.loadedVideoIds.length, equals(loadsBeforeDone));

        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 8)),
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
      },
    );

    testWidgets(
      'compact 360x202 fullscreen ad banner clears Back button without overflow',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          size: const Size(360, 202),
          isFullscreen: true,
          matchId: 'match_ad_compact',
          youtubeId: 'yt_match',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_compact'));

        expect(tester.takeException(), isNull);
        expect(find.text('Skip ad'), findsOneWidget);
        final backRect = tester.getRect(
          find.byKey(const Key('web_back_button')),
        );
        final bannerRect = tester.getRect(
          find.byKey(const Key('web_youtube_unlock_banner')),
        );
        expect(backRect.overlaps(bannerRect), isFalse);
      },
    );

    testWidgets(
      'surfaces error banner if YouTube errors during active ad pass-through',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_err',
          youtubeId: 'yt_match',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_err'));
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );
        expect(
          find.byKey(const Key('web_player_error_banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'ignores pre-seek loading position ticks and resets ad pass-through on match switch',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_ad_seek',
          youtubeId: 'yt_match',
          offsetSeconds: 828,
          matchDurationSeconds: 1800,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 2)),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );

        await emitAndPump(tester, () => bridge.emitVideoId('yt_ad_switch'));
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_next',
          youtubeId: 'yt_next',
          offsetSeconds: 60,
          matchDurationSeconds: 600,
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
        expect(find.byKey(const Key('draggable_progress_bar')), findsOneWidget);
      },
    );
  });

  group('Android IFrame experimental mode', () {
    Future<void> pumpExperimentalPlayer(
      WidgetTester tester, {
      required _FakeWebYoutubeBridge bridge,
      required ValueChanged<bool> onPlaybackActiveChanged,
    }) async {
      tester.view.physicalSize = const Size(1280, 720);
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
                matchId: 'match_android_exp',
                youtubeId: 'yt_android_exp',
                imageUrl: '',
                offsetSeconds: 60,
                matchDurationSeconds: 600,
                onDoubleTap: () {},
                createBridge: () => bridge,
                onPlaybackActiveChanged: onPlaybackActiveChanged,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
      'onPlaybackActiveChanged deduplicates playing and clears on pause, end, error, and dispose',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        final events = <bool>[];
        await pumpExperimentalPlayer(
          tester,
          bridge: bridge,
          onPlaybackActiveChanged: events.add,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(events, [true]);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.paused),
        );
        expect(events, [true, false]);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.ended));
        expect(events, [true, false, true, false]);

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await emitAndPump(
          tester,
          () => bridge.emitError(yt.YoutubeError.html5Error),
        );
        expect(events, [true, false, true, false, true, false]);

        await emitAndPump(tester, () => bridge.emitError(yt.YoutubeError.none));
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(events, [true, false, true, false, true, false, true, false]);
      },
    );

    testWidgets(
      'backgrounding on non-web while playing pauses iframe and clears playback active',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        final events = <bool>[];
        await pumpExperimentalPlayer(
          tester,
          bridge: bridge,
          onPlaybackActiveChanged: events.add,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(events, [true]);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        expect(bridge.pauseCalls, 1);
        expect(events, [true, false]);
      },
    );

    testWidgets(
      'TV remote select, enter, and mediaPlayPause keys toggle play and pause',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        final events = <bool>[];
        await pumpExperimentalPlayer(
          tester,
          bridge: bridge,
          onPlaybackActiveChanged: events.add,
        );

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        // Move focus into the player Focus node.
        await tester.tap(find.byType(WebVideoPlayerWidget));
        await tester.pump(const Duration(milliseconds: 350));
        expect(bridge.pauseCalls, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(bridge.playCalls, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(bridge.pauseCalls, 2);

        await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
        await tester.pump();
        expect(bridge.playCalls, 2);
        expect(events, [true, false, true, false, true]);
      },
    );

    testWidgets(
      'backgrounding during loading suppresses late playing until resumed and handles hidden',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        final events = <bool>[];
        final matchIdNotifier = ValueNotifier<String>('match_android_exp');
        final youtubeIdNotifier = ValueNotifier<String>('yt_android_exp');
        addTearDown(matchIdNotifier.dispose);
        addTearDown(youtubeIdNotifier.dispose);
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    matchIdNotifier,
                    youtubeIdNotifier,
                  ]),
                  builder: (context, _) => WebVideoPlayerWidget(
                    matchId: matchIdNotifier.value,
                    youtubeId: youtubeIdNotifier.value,
                    imageUrl: '',
                    offsetSeconds: 60,
                    matchDurationSeconds: 600,
                    onDoubleTap: () {},
                    createBridge: () => bridge,
                    onPlaybackActiveChanged: events.add,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Background while still in loadingInitial.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        expect(bridge.pauseCalls, 1);
        expect(events, isEmpty);

        // Late playing signal while backgrounded must re-pause and keep wake lock off.
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(bridge.pauseCalls, 2);
        expect(events, isEmpty);

        // Switching to a new match while still backgrounded must cue instead
        // of autoplaying until resumed.
        matchIdNotifier.value = 'match_android_exp_2';
        youtubeIdNotifier.value = 'yt_android_exp_2';
        tester.binding.scheduleForcedFrame();
        await tester.pump();
        expect(bridge.cuedVideoIds, ['yt_android_exp_2']);
        expect(bridge.loadedVideoIds, ['yt_android_exp']);
        await emitAndPump(
          tester,
          () => bridge.emitPosition(const Duration(seconds: 65)),
        );
        expect(events, isEmpty);

        // After resuming, playing activates normally.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(events, [true]);
      },
    );

    testWidgets(
      'fullscreen non-web player receives remote keys immediately without tapping',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WebVideoPlayerWidget(
                matchId: 'match_tv_fs',
                youtubeId: 'yt_tv_fs',
                imageUrl: '',
                offsetSeconds: 60,
                matchDurationSeconds: 600,
                isFullscreen: true,
                onDoubleTap: () {},
                createBridge: () => bridge,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonSelect);
        await tester.pump();
        expect(bridge.pauseCalls, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
        await tester.pump();
        expect(bridge.playCalls, 1);
      },
    );

    test('describeWebYoutubeError surfaces raw Error 152 cleanly', () {
      final info = describeWebYoutubeError(
        yt.YoutubeError.unknown,
        rawCode: 152,
      );
      expect(info.code, 152);
      expect(info.title, contains('Error 152'));
      expect(info.hint, contains('Open on YouTube'));
    });

    testWidgets(
      'hides controls immediately on Play and stays hidden after brief buffering',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_play_hide',
          youtubeId: 'yt_play_hide',
          autoPlay: false,
        );
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(1.0),
        );

        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        expect(bridge.playCalls, equals(1));
        final afterPlay = tester.widget<AnimatedOpacity>(
          find.byType(AnimatedOpacity),
        );
        expect(afterPlay.opacity, equals(0.0));
        expect(afterPlay.duration, equals(Duration.zero));

        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.playing),
        );
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );

        await tester.tap(find.byType(WebVideoPlayerWidget));
        await tester.pump(const Duration(milliseconds: 350));
        final afterReveal = tester.widget<AnimatedOpacity>(
          find.byType(AnimatedOpacity),
        );
        expect(afterReveal.opacity, equals(1.0));
        expect(afterReveal.duration, equals(const Duration(milliseconds: 180)));

        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        expect(bridge.pauseCalls, equals(1));
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(1.0),
        );

        // Stalled post-Play buffering (>700ms) reveals the spinner instead of staying hidden.
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );
        await emitAndPump(
          tester,
          () => bridge.emitState(yt.PlayerState.buffering),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(1.0),
        );
        expect(
          find.byKey(const Key('web_buffering_indicator')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'hides controls immediately on Replay and enforces double-tap slop on center button',
      (tester) async {
        final bridge = _FakeWebYoutubeBridge();
        var doubleTaps = 0;
        await pumpWebPlayer(
          tester,
          bridge: bridge,
          matchId: 'match_replay_slop',
          youtubeId: 'yt_replay_slop',
          onDoubleTap: () => doubleTaps++,
        );

        await emitAndPump(tester, () => bridge.emitState(yt.PlayerState.ended));
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        expect(bridge.playCalls, equals(1));
        expect(
          tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
          equals(0.0),
        );

        final center = tester.getCenter(
          find.byKey(const Key('fake_youtube_iframe')),
        );
        // Far reveal tap (140px) + quick center tap pauses instead of fullscreen.
        await tester.tapAt(Offset(center.dx + 140, center.dy));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump(const Duration(milliseconds: 350));
        expect(doubleTaps, equals(0));
        expect(bridge.pauseCalls, equals(1));

        // Play again (hides immediately), then close reveal tap + center tap toggles fullscreen.
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('web_play_pause_button')));
        await tester.pump();
        expect(doubleTaps, equals(1));
      },
    );
  });
}
