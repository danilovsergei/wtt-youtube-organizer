import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/playback_progress_service.dart';
import 'package:flutter_app/video/video_player_service.dart';
import 'package:flutter_app/video/ytdlp/test_ytdlp.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:media_kit/media_kit.dart';

final Uint8List _transparentPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _LiveTestHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _LiveMockHttpClient();
}

class _LiveMockHttpClient implements HttpClient {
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
  Future<HttpClientRequest> getUrl(Uri url) async => _LiveMockHttpClientRequest();
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _LiveMockHttpClientRequest();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LiveMockHttpClientRequest implements HttpClientRequest {
  @override
  final HttpHeaders headers = _LiveMockHttpHeaders();
  @override
  Future<HttpClientResponse> close() async => _LiveMockHttpClientResponse();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LiveMockHttpHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LiveMockHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _transparentPng.length;
  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;
  @override
  final HttpHeaders headers = _LiveMockHttpHeaders();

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
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = _LiveTestHttpOverrides();
    MediaKit.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/wakelock'),
      (_) async => true,
    );
  });

  group('Live Stream UI Badges & Player', () {
    setUp(() {
      YtDlpService.instance = TestYtDlpService();
    });

    tearDown(() {
      filterController.customDataFetcher = null;
      isFullscreenNotifier.value = false;
    });

    testWidgets('Sidebar shows LIVE badge on live tournaments and live matches without mobile drawer overflow', (tester) async {
      filterController.customDataFetcher = () async => [
            {
              'id': 'live_m1',
              'tournament': 'WTT Finals Hong Kong',
              'year': 2026,
              'team_a': 'WEN Ruibo',
              'team_b': 'Truls MOREGARD',
              'is_doubles': false,
              'day': 'Day 5',
              'stage': 'Semifinals',
              'stage_order': 8,
              'youtube_id': 'P6YRH5tB9Dg',
              'video_offset_seconds': 2500,
              'duration_seconds': null,
              'upload_date': '2026-12-13T05:00:00Z',
              'is_live': true,
              'has_live': true,
              'start_sq': 500,
            },
          ];

      await filterController.fetchData();

      final t = filterController.allTournaments.firstWhere((e) => e.name == 'WTT Finals Hong Kong');
      expect(t.hasLive, isTrue);
      final m = filterController.allMatches.firstWhere((e) => e.id == 'live_m1');
      expect(m.isLive, isTrue);
      expect(m.startSq, equals(500));

      // Constrain to narrow mobile width (390px) where Drawer is ~304px wide
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(const WttApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final menuBtn = find.byIcon(Icons.menu);
      if (menuBtn.evaluate().isNotEmpty) {
        await tester.tap(menuBtn.first);
        await tester.pumpAndSettle();
      }
      expect(find.byKey(Key('tournament_live_badge_${t.id}')), findsOneWidget);

      await filterController.selectTournament(t.id);
      await tester.pumpAndSettle();

      // Expand stage header to view the live match item
      await tester.tap(find.text('Semifinals'));
      await tester.pumpAndSettle();

      expect(find.byKey(Key('match_live_badge_${m.id}')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('VideoPlayerWidget displays LIVE badge in controls when isLive is true and matchDurationSeconds is null', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 900,
              height: 500,
              child: VideoPlayerWidget.create(
                key: const Key('live_player_test_box'),
                matchId: 'live_m_now',
                youtubeId: 'P6YRH5tB9Dg',
                imageUrl: 'https://example.com/1.jpg',
                offsetSeconds: 2500,
                matchDurationSeconds: null,
                isLive: true,
                startSq: 500,
                onDoubleTap: () {},
                autoPlay: true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const Key('live_player_test_box')));
      await tester.pump();

      expect(find.byKey(const Key('player_live_badge')), findsOneWidget);
    });

    testWidgets('didUpdateWidget saves progress using oldWidget.youtubeId and durationSeconds when switching matches', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_prog_switch_');
      PlaybackProgressService.instance.resetForTesting();
      PlaybackProgressService.instance.customStoragePath = '${tempDir.path}/progress.json';

      Widget buildPlayer(String matchId, String youtubeId, int offsetSeconds, int? durationSeconds) {
        return MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 900,
              height: 500,
              child: VideoPlayerWidget.create(
                key: const Key('switch_player_box'),
                matchId: matchId,
                youtubeId: youtubeId,
                imageUrl: 'https://example.com/1.jpg',
                offsetSeconds: offsetSeconds,
                matchDurationSeconds: durationSeconds,
                onDoubleTap: () {},
                autoPlay: true,
              ),
            ),
          ),
        );
      }

      try {
        await tester.pumpWidget(buildPlayer('match_a', 'vidA', 0, null));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.pumpWidget(buildPlayer('match_b', 'vidB', 0, 600));
        await tester.pump(const Duration(milliseconds: 100));

        // Check saved entry preserves old youtubeId ('vidA') and null durationSeconds
        final savedMeta = PlaybackProgressService.instance.getMetadata('match_a');
        expect(savedMeta?.youtubeId, equals('vidA'));
        expect(savedMeta?.durationSeconds, isNull);
        expect(PlaybackProgressService.instance.getMetadata('vidA_0'), isNotNull);
        expect(PlaybackProgressService.instance.getMetadata('vidB_0'), isNull);

        // Switching away from a match that is still loading (match_c -> match_d) AND disposing
        // must both leave match_c's pre-existing resume progress intact at 500.
        PlaybackProgressService.instance.saveProgress(
          matchId: 'match_c',
          positionSeconds: 500,
          defaultOffsetSeconds: 0,
          matchDurationSeconds: 600,
          youtubeId: 'vidC',
        );
        YtDlpService.instance = TestYtDlpService()..responseDelay = const Duration(milliseconds: 500);
        await tester.pumpWidget(buildPlayer('match_c', 'vidC', 0, 600));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpWidget(buildPlayer('match_d', 'vidD', 0, 600));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpWidget(const SizedBox.shrink());
        expect(PlaybackProgressService.instance.getMetadata('match_c')?.positionSeconds, equals(500));
        await tester.pump(const Duration(milliseconds: 550));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 50)));
        PlaybackProgressService.instance.resetForTesting();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });
  });
}
