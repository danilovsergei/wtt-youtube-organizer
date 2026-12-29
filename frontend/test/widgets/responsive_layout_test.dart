import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/supabase_management_service.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:flutter_app/video/ytdlp/test_ytdlp.dart';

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

void main() {
  setUpAll(() {
    YtDlpService.instance = TestYtDlpService();
    HttpOverrides.global = _TestHttpOverrides();
    MediaKit.ensureInitialized();
  });

  final mockTournaments = [
    const Tournament(
      id: 't1',
      name: 'WTT Champions Incheon 2026',
      year: 2026,
      type: TournamentType.champions,
      location: 'Incheon, South Korea',
    ),
  ];

  final mockMatches = [
    const Match(
      id: 'm1',
      title: 'Lin Yun-Ju vs Ma Long',
      tournamentId: 't1',
      date: '2026-04-01',
      time: '19:00',
      imageUrl: 'https://example.com/thumb.jpg',
      tag: 'Singles',
      day: 'Day 1',
    ),
  ];

  setUp(() {
    filterController.reset();
    isFullscreenNotifier.value = false;
    filterController.setDebugData(mockTournaments, mockMatches);
  });

  group('Multi-Platform Responsive Viewport Tests', () {
    testWidgets('Mobile Android Viewport (392x850): starts directly on tournament browser with no drawer or bottom nav', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      final err = tester.takeException(); if (err != null) { for (final d in (err as FlutterError).diagnostics) { print(d.toStringDeep()); } } expect(err, isNull);

      expect(find.byType(MobileHeader), findsOneWidget);
      expect(find.byKey(const Key('mobile_header_menu_button')), findsOneWidget);
      expect(find.text('TT Organizer Hosted'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('mobile_header_menu_button'))).height,
        greaterThanOrEqualTo(48.0),
      );
      expect(find.byKey(const Key('cold_start_banner')), findsNothing);
      expect(find.byType(Drawer), findsNothing);
      expect(find.text('Saved'), findsNothing);
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.text('WTT Champions Incheon 2026'), findsWidgets);
    });

    testWidgets('Desktop Viewport (1920x1080): shows sidebar side-by-side with resize handle', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      // Verify no overflow exception occurred
      final err = tester.takeException(); if (err != null) { for (final d in (err as FlutterError).diagnostics) { print(d.toStringDeep()); } } expect(err, isNull);

      // MobileHeader should NOT be visible on desktop
      expect(find.byType(MobileHeader), findsNothing);

      // Sidebar should be directly mounted in the row
      expect(
        find.descendant(of: find.byType(Row), matching: find.byType(Sidebar)),
        findsOneWidget,
      );

      // MouseRegion for resize column should exist
      expect(
        find.byWidgetPredicate((w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn),
        findsOneWidget,
      );
    });

    testWidgets('Tablet Viewport (800x1280): activates desktop layout without overflow', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1280);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      final err = tester.takeException(); if (err != null) { for (final d in (err as FlutterError).diagnostics) { print(d.toStringDeep()); } } expect(err, isNull);
      // 800 >= 768 -> desktop side-by-side layout
      expect(
        find.descendant(of: find.byType(Row), matching: find.byType(Sidebar)),
        findsOneWidget,
      );
    });
    testWidgets('Mobile Android Viewport: verifies SafeArea wraps header and option B back-to-tournaments navigation', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      expect(
        find.descendant(of: find.byType(MobileHeader), matching: find.byType(SafeArea)),
        findsOneWidget,
      );

      filterController.selectMatch(mockMatches.first);
      isFullscreenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      final backBtn = find.byKey(const Key('mobile_back_to_tournaments_button'));
      expect(backBtn, findsOneWidget);
      await tester.tap(backBtn);
      await tester.pump();

      expect(find.byKey(const Key('sidebar_return_fullscreen_banner')), findsOneWidget);
    });

    testWidgets('Wide/TV Viewport (1920x1080): focuses first tournament automatically on startup', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final focusNode = FocusManager.instance.primaryFocus;
      expect(focusNode, isNotNull);
      expect(focusNode!.debugLabel, equals('first_tournament_item'));
    });
    testWidgets('Mobile Android Viewport: verifies RefreshIndicator and MobileHeader refresh button', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      int refreshCalls = 0;
      filterController.customDataFetcher = () async {
        refreshCalls++;
        return [];
      };

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      // 1. RefreshIndicator should wrap the scroll view
      expect(find.byType(RefreshIndicator), findsOneWidget);

      // 2. Refresh IconButton should exist in MobileHeader
      final refreshButtonFinder = find.descendant(
        of: find.byType(MobileHeader),
        matching: find.byIcon(Icons.refresh),
      );
      expect(refreshButtonFinder, findsOneWidget);

      // 3. Tap refresh button -> triggers modal Refreshing... dialog
      await tester.tap(refreshButtonFinder);
      await tester.pump();

      expect(find.text('Refreshing...'), findsOneWidget);

      // Settle dialog with finite duration pumps
      for (int i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }

      expect(find.text('Refreshing...'), findsNothing);
      expect(refreshCalls, 1);
    });

    testWidgets('Mobile Android Back (PopScope) returns from player to browser and label reflects context', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();

      filterController.selectMatch(mockMatches.first);
      isFullscreenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(find.text('Matches'), findsOneWidget);
      final popHandled = await tester.binding.handlePopRoute();
      await tester.pump();
      expect(popHandled, isTrue);
      expect(find.byKey(const Key('sidebar_return_fullscreen_banner')), findsOneWidget);
    });

    testWidgets('Flavor titles match Play Store and Web builds', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        isPlayStoreBuildRuntime = () => false;
      });

      isPlayStoreBuildRuntime = () => true;
      await tester.pumpWidget(const WttApp());
      await tester.pump();
      expect(find.text('TT Match Organizer'), findsOneWidget);
    });

    testWidgets(
      'Portrait phone tapping a match opens inline player with header and match details (non-fullscreen)',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(const WttApp());
        await tester.pump();

        await tester.tap(find.text('WTT Champions Incheon 2026'));
        await tester.pump();
        await tester.tap(find.text('Day 1'));
        await tester.pump();
        await tester.tap(find.text('Lin Yun-Ju vs Ma Long'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(isFullscreenNotifier.value, isFalse);
        expect(
          find.byKey(const Key('mobile_back_to_tournaments_button')),
          findsOneWidget,
        );
        expect(find.text('Matches'), findsOneWidget);
        expect(find.byType(VideoHero), findsOneWidget);
        expect(find.byType(MatchDetails), findsOneWidget);
      },
    );

    testWidgets(
      'Rotating phone to horizontal enters true fullscreen and rotating back to portrait restores inline player',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(const WttApp());
        await tester.pump();

        filterController.selectMatch(mockMatches.first, autoFullscreen: false);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(isFullscreenNotifier.value, isFalse);
        expect(find.byType(MobileHeader), findsOneWidget);
        expect(find.byType(MatchDetails), findsOneWidget);

        // Rotate phone to horizontal (850x392, shortestSide = 392 < 500)
        tester.view.physicalSize = const Size(850, 392);
        await tester.pump();
        await tester.pump();

        expect(isFullscreenNotifier.value, isTrue);
        expect(find.byType(MobileHeader), findsNothing);
        expect(find.byType(MatchDetails), findsNothing);
        expect(find.byType(Sidebar), findsNothing);

        // Rotate back to portrait (392x850)
        tester.view.physicalSize = const Size(392, 850);
        await tester.pump();
        await tester.pump();

        expect(isFullscreenNotifier.value, isFalse);
        expect(find.byType(MobileHeader), findsOneWidget);
        expect(find.byType(MatchDetails), findsOneWidget);

        // Google TV viewport (960x540, shortestSide = 540 >= 500) keeps side-by-side Sidebar
        tester.view.physicalSize = const Size(960, 540);
        await tester.pump();
        await tester.pump();
        expect(
          find.descendant(of: find.byType(Row), matching: find.byType(Sidebar)),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Phone landscape (915x412): no TV focus/label, tapping match enters fullscreen, exiting returns to browser, rotating to portrait shows inline player',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(915, 412);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          isNot(equals('first_tournament_item')),
        );

        MainScreen.openQuickMenu(tester.element(find.byType(MainScreen)));
        await tester.pumpAndSettle();
        expect(find.text('TV Remote Menu'), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        await tester.tap(find.text('WTT Champions Incheon 2026'));
        await tester.pump();
        await tester.tap(find.text('Day 1'));
        await tester.pump();
        await tester.tap(find.text('Lin Yun-Ju vs Ma Long'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(isFullscreenNotifier.value, isTrue);

        isFullscreenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byKey(const Key('sidebar_return_fullscreen_banner')),
          findsOneWidget,
        );
        expect(find.byType(VideoHero), findsNothing);

        await tester.tap(
          find.byKey(const Key('sidebar_return_fullscreen_banner')),
        );
        await tester.pump();
        expect(isFullscreenNotifier.value, isTrue);

        tester.view.physicalSize = const Size(412, 915);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        expect(isFullscreenNotifier.value, isFalse);
        expect(find.byType(MobileHeader), findsOneWidget);
        expect(find.byType(VideoHero), findsOneWidget);
        expect(find.byType(MatchDetails), findsOneWidget);
      },
    );

    testWidgets('Web flavor displays WTT Organizer title', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        SupabaseManagementService.resetWebOAuthTestingHooks();
      });

      SupabaseManagementService.isWebRuntime = () => true;
      await tester.pumpWidget(const WttApp());
      await tester.pump();
      expect(find.text('WTT Organizer'), findsOneWidget);
    });

    testWidgets(
      'Rotating phone to landscape while a pushed route covers MainScreen does not trigger fullscreen',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();

        filterController.selectMatch(mockMatches.first, autoFullscreen: false);
        await tester.pump();
        expect(isFullscreenNotifier.value, isFalse);

        Navigator.of(tester.element(find.byType(MainScreen))).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Overlay Screen')),
          ),
        );
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(850, 392);
        await tester.pump();
        await tester.pump();

        expect(isFullscreenNotifier.value, isFalse);
        expect(find.text('Overlay Screen'), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(isFullscreenNotifier.value, isFalse);
      },
    );

    testWidgets(
      'MatchDetails YouTube link launches external watch URL with timestamp on tap',
      (WidgetTester tester) async {
        const channel = MethodChannel('plugins.flutter.io/url_launcher');
        final launchedUrls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'launch' || call.method == 'launchUrl') {
                final args = call.arguments;
                if (args is Map && args['url'] is String) {
                  launchedUrls.add(args['url'] as String);
                }
                return true;
              }
              return false;
            });
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();

        const offsetMatch = Match(
          id: 'm_yt_offset',
          title: 'Player A vs Player B',
          tournamentId: 't1',
          date: 'Jan 1',
          time: '12:00',
          imageUrl: '',
          tag: 'MS',
          day: 'Day 1',
          youtubeId: 'abc123XYZ',
          offsetSeconds: 95,
        );
        filterController.selectMatch(offsetMatch, autoFullscreen: false);
        await tester.pump();
        expect(tester.takeException(), isNull);

        final linkFinder = find.byKey(const Key('match_details_youtube_link'));
        expect(linkFinder, findsOneWidget);
        expect(find.text('https://youtu.be/abc123XYZ?t=95'), findsOneWidget);

        await tester.ensureVisible(linkFinder);
        await tester.tap(linkFinder);
        await tester.pump();
        expect(launchedUrls, [
          'https://www.youtube.com/watch?v=abc123XYZ&t=95s',
        ]);

        const bareMatch = Match(
          id: 'm_yt_bare',
          title: 'Player C vs Player D',
          tournamentId: 't1',
          date: 'Jan 1',
          time: '13:00',
          imageUrl: '',
          tag: 'MS',
          day: 'Day 1',
          youtubeId: 'bareVideoId',
          offsetSeconds: 0,
        );
        filterController.selectMatch(bareMatch, autoFullscreen: false);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('https://youtu.be/bareVideoId'), findsOneWidget);

        await tester.ensureVisible(linkFinder);
        await tester.tap(linkFinder);
        await tester.pump();
        expect(launchedUrls, [
          'https://www.youtube.com/watch?v=abc123XYZ&t=95s',
          'https://www.youtube.com/watch?v=bareVideoId',
        ]);
      },
    );

    testWidgets(
      'MatchDetails hides YouTube link row when youtubeId is null or empty',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(const WttApp());
        await tester.pump();

        const noYoutubeMatch = Match(
          id: 'm_no_yt',
          title: 'Player E vs Player F',
          tournamentId: 't1',
          date: 'Jan 1',
          time: '14:00',
          imageUrl: '',
          tag: 'MS',
          day: 'Day 1',
          youtubeId: null,
        );
        filterController.selectMatch(noYoutubeMatch, autoFullscreen: false);
        await tester.pump();

        expect(
          find.byKey(const Key('match_details_youtube_link')),
          findsNothing,
        );
        expect(find.textContaining('YouTube Video:'), findsNothing);

        const emptyYoutubeMatch = Match(
          id: 'm_empty_yt',
          title: 'Player G vs Player H',
          tournamentId: 't1',
          date: 'Jan 1',
          time: '15:00',
          imageUrl: '',
          tag: 'MS',
          day: 'Day 1',
          youtubeId: '',
        );
        filterController.selectMatch(emptyYoutubeMatch, autoFullscreen: false);
        await tester.pump();

        expect(
          find.byKey(const Key('match_details_youtube_link')),
          findsNothing,
        );
        expect(find.textContaining('YouTube Video:'), findsNothing);
      },
    );
  });
}
