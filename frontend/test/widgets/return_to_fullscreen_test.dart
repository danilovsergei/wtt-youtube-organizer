import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:flutter_app/video/ytdlp/test_ytdlp.dart';
import 'package:media_kit/media_kit.dart';

final Uint8List _transparentPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _TestHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _MockHttpClient();
}

class _MockHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;
  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) {}
  @override
  void addProxyCredentials(String host, int port, String realm, HttpClientCredentials credentials) {}
  @override
  set authenticate(Future<bool> Function(Uri url, String scheme, String? realm)? f) {}
  @override
  set authenticateProxy(Future<bool> Function(String host, int port, String scheme, String? realm)? f) {}
  @override
  set badCertificateCallback(bool Function(X509Certificate cert, String host, int port)? callback) {}
  @override
  set findProxy(String Function(Uri url)? f) {}
  @override
  void close({bool force = false}) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _MockHttpClientRequest();
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _MockHttpClientRequest();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientRequest implements HttpClientRequest {
  @override
  final HttpHeaders headers = _MockHttpHeaders();
  @override
  Future<HttpClientResponse> close() async => _MockHttpClientResponse();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _transparentPng.length;
  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;
  @override
  final HttpHeaders headers = _MockHttpHeaders();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable([_transparentPng]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final List<Tournament> _mockTournaments = [
  const Tournament(
    id: 'tour_1',
    name: 'WTT Champions Incheon',
    year: 2026,
    type: TournamentType.champions,
    location: 'Incheon',
  ),
];

final List<Match> _mockMatches = [
  const Match(
    id: 'm1',
    title: 'Player A vs Player B',
    tournamentId: 'tour_1',
    date: '2026-04-01',
    time: '19:00',
    imageUrl: 'https://example.com/1.jpg',
    tag: 'Singles',
    day: 'Day 1',
    stage: 'Final',
    stageOrder: 7,
    youtubeId: 'yt_1',
    offsetSeconds: 0,
  ),
  const Match(
    id: 'm2',
    title: 'Player C vs Player D',
    tournamentId: 'tour_1',
    date: '2026-04-01',
    time: '17:00',
    imageUrl: 'https://example.com/2.jpg',
    tag: 'Singles',
    day: 'Day 1',
    stage: 'Semi-Final',
    stageOrder: 6,
    youtubeId: 'yt_2',
    offsetSeconds: 120,
  ),
];

void main() {
  setUpAll(() {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
    YtDlpService.instance = TestYtDlpService();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    filterController.reset();
    filterController.setDebugData(_mockTournaments, _mockMatches);
    isFullscreenNotifier.value = false;
  });

  tearDown(() {
    isFullscreenNotifier.value = false;
  });

  Future<void> pumpDesktopApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  group('Return-to-Fullscreen UX Tests', () {
    testWidgets(
      'Pinned Now Playing banner is hidden before match selection, visible after exiting fullscreen even on Tournaments list, and restores fullscreen without reloading',
      (WidgetTester tester) async {
        await pumpDesktopApp(tester);

        expect(find.byKey(const Key('sidebar_return_fullscreen_banner')), findsNothing);

        final m1 = _mockMatches[0];
        filterController.selectMatch(m1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(isFullscreenNotifier.value, isTrue);

        // Exit fullscreen back to matches tree
        isFullscreenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        final bannerFinder = find.byKey(const Key('sidebar_return_fullscreen_banner'));
        expect(bannerFinder, findsOneWidget);
        expect(
          find.descendant(of: bannerFinder, matching: find.textContaining(m1.title)),
          findsOneWidget,
        );

        // Navigate back to Tournaments list
        await filterController.selectTournament('');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(bannerFinder, findsOneWidget);

        final nonceBefore = filterController.selectionNonce;
        await tester.tap(bannerFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(isFullscreenNotifier.value, isTrue);
        expect(filterController.selectionNonce, equals(nonceBefore));
      },
    );

    testWidgets('Active match row shows Playing badge only for currently playing match', (
      WidgetTester tester,
    ) async {
      await pumpDesktopApp(tester);

      final m1 = _mockMatches[0];
      final m2 = _mockMatches[1];
      filterController.selectMatch(m1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      isFullscreenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      // Expand Semi-Final day header too so m2 row is visible
      filterController.toggleDay('tour_1', m2.stage);
      await tester.pump();

      expect(find.byKey(const Key('match_playing_badge_m1')), findsOneWidget);
      expect(find.byKey(const Key('match_playing_badge_m2')), findsNothing);
    });

    testWidgets(
      'TV Fullscreen button appears when not fullscreen, supports Play/Pause <-> Fullscreen D-pad traversal, and re-enters fullscreen',
      (WidgetTester tester) async {
        await pumpDesktopApp(tester);

        final m1 = _mockMatches[0];
        filterController.selectMatch(m1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        isFullscreenNotifier.value = false;
        filterController.showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(find.byKey(const Key('tv_fullscreen_button')), findsOneWidget);

        filterController.playButtonFocusNode.requestFocus();
        await tester.pump();
        expect(filterController.playButtonFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.playButtonFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(isFullscreenNotifier.value, isTrue);
        expect(find.byKey(const Key('tv_fullscreen_button')), findsNothing);
      },
    );

    testWidgets(
      'D-pad Right from non-selected match or tournament row focuses Fullscreen button, and Left from Play/Pause on Tournaments list falls back to Now Playing banner',
      (WidgetTester tester) async {
        await pumpDesktopApp(tester);

        final m1 = _mockMatches[0];
        final m2 = _mockMatches[1];
        filterController.selectMatch(m1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        isFullscreenNotifier.value = false;
        filterController.toggleDay('tour_1', m2.stage);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Focus non-selected match row (m2) -> press Right -> should focus Fullscreen button
        final m2Finder = find.text(m2.title);
        expect(m2Finder, findsOneWidget);
        Focus.of(tester.element(m2Finder)).requestFocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        // Navigate back to Tournaments list -> focus tournament row -> press Right
        await filterController.selectTournament('');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final tourFinder = find.text('WTT Champions Incheon');
        expect(tourFinder, findsOneWidget);
        Focus.of(tester.element(tourFinder)).requestFocus();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        // Press Left -> moves to Play/Pause, then Left again -> falls back to Now Playing banner
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.playButtonFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.returnFullscreenFocusNode.hasFocus, isTrue);
      },
    );

    testWidgets(
      'Pinned Now Playing banner stays visible when sidebar scrolls and supports Select and Right navigation',
      (WidgetTester tester) async {
        final manyTournaments = List<Tournament>.generate(
          25,
          (i) => Tournament(
            id: i == 0 ? 'tour_1' : 'tour_${i + 1}',
            name: i == 0 ? 'WTT Champions Incheon' : 'WTT Contender Event ${i + 1}',
            year: 2026,
            type: TournamentType.champions,
            location: 'City $i',
          ),
        );
        filterController.setDebugData(manyTournaments, _mockMatches);
        await pumpDesktopApp(tester);

        filterController.selectMatch(_mockMatches[0]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        await filterController.selectTournament('');
        isFullscreenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // Scroll sidebar down so lower tournaments appear while banner stays pinned at top
        await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -600));
        await tester.pump();

        final bannerFinder = find.byKey(const Key('sidebar_return_fullscreen_banner'));
        expect(bannerFinder, findsOneWidget);

        // Focus banner -> press Right jumps to Fullscreen button
        filterController.returnFullscreenFocusNode.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        // Focus banner -> press Select enters fullscreen
        filterController.returnFullscreenFocusNode.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(isFullscreenNotifier.value, isTrue);
      },
    );

    testWidgets(
      'Back to Tournaments, stage header Right, and TV Fullscreen button Down/tap work and restore player focus',
      (WidgetTester tester) async {
        await pumpDesktopApp(tester);

        filterController.selectMatch(_mockMatches[0]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        isFullscreenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // Stage header Right -> Fullscreen button
        final stageFinder = find.text('Final');
        expect(stageFinder, findsOneWidget);
        Focus.of(tester.element(stageFinder)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        // Fullscreen button Down -> Progress bar
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.progressBarFocusNode.hasFocus, isTrue);

        // Back to Tournaments button Right -> Fullscreen button
        final backFinder = find.text('Back to Tournaments');
        expect(backFinder, findsOneWidget);
        Focus.of(tester.element(backFinder)).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(filterController.fullscreenButtonFocusNode.hasFocus, isTrue);

        // Tap TV Fullscreen button -> enters fullscreen and focuses player subtree
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('tv_fullscreen_button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(isFullscreenNotifier.value, isTrue);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          equals('tv_video_root'),
        );
      },
    );

    testWidgets(
      'Mobile portrait Now Playing banner returns to inline player without forcing fullscreen',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(500, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        filterController.selectMatch(_mockMatches[0]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        isFullscreenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        // Return to mobile tournament browser via header button
        final backBtn = find.byKey(const Key('mobile_back_to_tournaments_button'));
        expect(backBtn, findsOneWidget);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();

        final bannerFinder = find.byKey(const Key('sidebar_return_fullscreen_banner'));
        expect(bannerFinder, findsOneWidget);
        expect(find.text('NOW PLAYING • RESUME'), findsOneWidget);

        await tester.tap(bannerFinder);
        await tester.pumpAndSettle();

        expect(isFullscreenNotifier.value, isFalse);
        expect(
          find.byKey(const Key('mobile_back_to_tournaments_button')),
          findsOneWidget,
        );
        expect(find.byType(MatchDetails), findsOneWidget);
      },
    );

    testWidgets(
      'Play/Pause stays dead-center, Fullscreen sits non-overlapping in bottom-right, and diagnostics badge fits on portrait phone',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        filterController.selectMatch(_mockMatches[0]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        isFullscreenNotifier.value = false;
        filterController.showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        final playerRect = tester.getRect(find.byKey(const Key('main_video_player')));
        final playRect = tester.getRect(find.byKey(const Key('tv_play_pause_button')));
        final fsRect = tester.getRect(find.byKey(const Key('tv_fullscreen_button')));
        final badgeRect = tester.getRect(find.byKey(const Key('player_diagnostics_badge')));

        expect((playRect.center.dx - playerRect.center.dx).abs(), lessThan(2.0));
        expect(fsRect.center.dx, greaterThan(playRect.center.dx));
        expect(fsRect.center.dy, greaterThan(playRect.center.dy));
        expect(playRect.overlaps(fsRect), isFalse);
        expect(badgeRect.left, greaterThanOrEqualTo(playerRect.left - 1.0));
        expect(badgeRect.right, lessThanOrEqualTo(playerRect.right + 1.0));
      },
    );

    testWidgets(
      'single F key press toggles fullscreen exactly once instead of double-toggling',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        isFullscreenNotifier.value = false;
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.pump();
        expect(isFullscreenNotifier.value, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.pump();
        expect(isFullscreenNotifier.value, isFalse);
      },
    );
  });
}
