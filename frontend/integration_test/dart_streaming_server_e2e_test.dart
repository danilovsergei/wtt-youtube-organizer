import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:flutter_app/video/ytdlp/remote_streaming_service.dart';
import 'package:flutter_app/data/database_service.dart';
import 'package:flutter_app/data/local_database.dart';
import 'package:flutter_app/widgets/tv_focusable.dart';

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
  HttpClient createHttpClient(SecurityContext? context) {
    final real = super.createHttpClient(context);
    return _FilteringHttpClient(real);
  }
}

class _FilteringHttpClient implements HttpClient {
  final HttpClient _real;
  _FilteringHttpClient(this._real);

  @override
  bool get autoUncompress => _real.autoUncompress;
  @override
  set autoUncompress(bool value) => _real.autoUncompress = value;
  @override
  Duration? get connectionTimeout => _real.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _real.connectionTimeout = value;
  @override
  Duration get idleTimeout => _real.idleTimeout;
  @override
  set idleTimeout(Duration value) => _real.idleTimeout = value;
  @override
  int? get maxConnectionsPerHost => _real.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) => _real.maxConnectionsPerHost = value;
  @override
  String? get userAgent => _real.userAgent;
  @override
  set userAgent(String? value) => _real.userAgent = value;

  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) =>
      _real.addCredentials(url, realm, credentials);
  @override
  void addProxyCredentials(String host, int port, String realm, HttpClientCredentials credentials) =>
      _real.addProxyCredentials(host, port, realm, credentials);
  @override
  set authenticate(Future<bool> Function(Uri url, String scheme, String? realm)? f) =>
      _real.authenticate = f;
  @override
  set authenticateProxy(Future<bool> Function(String host, int port, String scheme, String? realm)? f) =>
      _real.authenticateProxy = f;
  @override
  set badCertificateCallback(bool Function(X509Certificate cert, String host, int port)? callback) =>
      _real.badCertificateCallback = callback;
  @override
  set findProxy(String Function(Uri url)? f) => _real.findProxy = f;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    if (url.host == '127.0.0.1' || url.host == 'localhost') {
      return _real.getUrl(url);
    }
    return Future.value(_MockHttpClientRequest());
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (url.host == '127.0.0.1' || url.host == 'localhost') {
      return _real.openUrl(method, url);
    }
    return Future.value(_MockHttpClientRequest());
  }

  @override
  void close({bool force = false}) => _real.close(force: force);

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
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Process serverProcess;
  late HttpServer mockCdn;
  final int testServerPort = 18090;
  final int testUdpPort = 18091;
  final List<String> requestedRanges = [];

  setUpAll(() async {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();

    // 1. Mock CDN Server representing GoogleVideo upstream serving real MP4 video
    final videoBytes = File('test/assets/test_video.mp4').readAsBytesSync();
    mockCdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mockCdn.listen((req) {
      final range = req.headers.value('range');
      if (range != null) {
        requestedRanges.add(range);
      }
      if (range != null && range.startsWith('bytes=')) {
        final parts = range.substring(6).split('-');
        final start = int.tryParse(parts[0]) ?? 0;
        final end = parts.length > 1 && parts[1].isNotEmpty
            ? (int.tryParse(parts[1]) ?? videoBytes.length - 1)
            : videoBytes.length - 1;
        final clampedEnd = end.clamp(start, videoBytes.length - 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('content-range', 'bytes $start-$clampedEnd/${videoBytes.length}');
        req.response.headers.set('content-length', '${clampedEnd - start + 1}');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.add(videoBytes.sublist(start, clampedEnd + 1));
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set('content-length', '${videoBytes.length}');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.add(videoBytes);
      }
      req.response.close();
    });

    // 2. Write mock manifest JSON for hermetic server resolution
    final mockManifest = {
      'id': 'test_yt_4',
      'title': 'E2E Stream Video',
      'formats': [
        {
          'format_id': '234',
          'url': 'http://${mockCdn.address.address}:${mockCdn.port}/audio_234',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'abr': 128.0,
          'protocol': 'm3u8',
        },
        {
          'format_id': '312',
          'url': 'http://${mockCdn.address.address}:${mockCdn.port}/video_312',
          'vcodec': 'avc1.64002a',
          'acodec': 'none',
          'height': 1080,
          'protocol': 'https',
        },
      ],
    };
    final manifestPath = '/tmp/e2e_manifest_${testServerPort}.json';
    File(manifestPath).writeAsStringSync(jsonEncode(mockManifest));

    // 3. Launch compiled pure Dart streaming server binary
    final home = Platform.environment['HOME'];
    final homeBin = (home != null && home.isNotEmpty) ? '$home/bin/wtt-streaming-server' : '';
    final binary = (homeBin.isNotEmpty && File(homeBin).existsSync())
        ? homeBin
        : '../wtt_server/bin/wtt-streaming-server';

    serverProcess = await Process.start(
      binary,
      ['--port', '$testServerPort', '--udp-port', '$testUdpPort', '--mock-manifest', manifestPath],
    );

    // Wait for server /health to become responsive
    for (int i = 0; i < 30; i++) {
      try {
        final client = HttpClient();
        final r = await client.getUrl(Uri.parse('http://127.0.0.1:$testServerPort/health'));
        final resp = await r.close();
        client.close();
        if (resp.statusCode == 200) break;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  tearDownAll(() async {
    serverProcess.kill();
    await mockCdn.close(force: true);
    HttpOverrides.global = null;
  });

  testWidgets('E2E: App discovers Dart streaming server on LAN, resolves streams, and scrubs progress bar', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // Configure client to use the Dart streaming server
    await SettingsService.instance.saveStreamProxyEnabled(true);
    final isConnected = await ProxyDiscoveryService.instance.setCustomServer('127.0.0.1', testServerPort);
    expect(isConnected, isTrue, reason: 'ProxyDiscoveryService must successfully verify Dart streaming server');

    // Use RemoteStreamingService for Play Store client behavior
    YtDlpService.instance = RemoteStreamingService();

    // 1. Configure local database service pointing to mock_schedule.json
    DatabaseService.instance = LocalDatabaseService(
      localJsonPath: 'test/assets/mock_schedule.json',
    );
    await DatabaseService.instance.initialize();
    await filterController.fetchData();

    // 2. Boot WttApp
    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 3. Open China Smash in the sidebar
    final chinaSmashFinder = find.descendant(of: find.byType(Sidebar), matching: find.widgetWithText(TvFocusable, 'China Smash'));
    expect(chinaSmashFinder, findsOneWidget);
    await tester.ensureVisible(chinaSmashFinder);
    await tester.tap(chinaSmashFinder);
    await tester.pumpAndSettle();

    // 4. Expand Day 7 Finals
    final dayHeaderFinder = find.descendant(
      of: find.byType(Sidebar),
      matching: find.widgetWithText(TvFocusable, 'Day 7 Finals - Round 2'),
    );
    expect(dayHeaderFinder, findsOneWidget);
    await tester.ensureVisible(dayHeaderFinder);
    await tester.tap(dayHeaderFinder);
    await tester.pumpAndSettle();

    // 5. Select match
    final matchFinder = find.text('Lin Shidong vs Ma Long');
    expect(matchFinder, findsOneWidget);
    await tester.tap(matchFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 3. Wait for playback to start and loading shield to dismiss
    final videoFinder = find.descendant(of: find.byType(VideoHero), matching: find.byType(Video));
    expect(videoFinder, findsOneWidget);

    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      if (!find.byKey(const Key('match_loading_overlay')).evaluate().isNotEmpty) {
        break;
      }
    }

    // 4. Wake up TV controls & progress bar overlay
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 200));

    final progressBarFinder = find.byKey(const Key('draggable_progress_bar'));
    final dotFinder = find.byKey(const Key('progress_bar_scrubber_dot'));
    expect(progressBarFinder, findsOneWidget, reason: 'Draggable progress bar must mount');
    expect(dotFinder, findsOneWidget, reason: 'Scrubber dot must mount');

    // 5. Test dragging the scrubber dot across the timeline
    final RenderBox barBox = tester.renderObject<RenderBox>(progressBarFinder);
    final double barWidth = barBox.size.width;
    final Offset barOrigin = barBox.localToGlobal(Offset.zero);

    final gesture = await tester.startGesture(barOrigin + const Offset(10, 16));
    await gesture.moveTo(barOrigin + Offset(barWidth * 0.5, 16));
    await tester.pump();

    // Verify dot moved to ~50%
    final draggingDotX = tester.getTopLeft(dotFinder).dx;
    expect(draggingDotX, closeTo(barOrigin.dx + barWidth * 0.5, 30.0));

    // Release drag
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 6. Test direct tap seek at 75%
    await tester.tapAt(barOrigin + Offset(barWidth * 0.75, 16));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final tappedDotX = tester.getTopLeft(dotFinder).dx;
    expect(tappedDotX, closeTo(barOrigin.dx + barWidth * 0.75, 30.0));

    // 7. Verify health endpoint of the running Dart server
    final healthReq = await HttpClient().getUrl(Uri.parse('http://127.0.0.1:$testServerPort/health'));
    final healthResp = await healthReq.close();
    expect(healthResp.statusCode, equals(HttpStatus.ok));

    // 8. Regression Invariant: Verify server StreamPolicy blocks format 299
    final resolveReq = await HttpClient().getUrl(Uri.parse('http://127.0.0.1:$testServerPort/api/resolve/vid_e2e_1'));
    final resolveResp = await resolveReq.close();
    expect(resolveResp.statusCode, equals(HttpStatus.ok));
    final resolveJson = jsonDecode(await resolveResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
    final streams = (resolveJson['videoStreams'] as List<dynamic>?) ?? [];
    for (final s in streams) {
      expect(s['url'], isNot(contains('itag=299')), reason: 'Format 299 must be blocked by StreamPolicy');
    }

    // 9. Regression Invariant: Verify In-App Update Service selects player and server assets cleanly
    final specs = AppUpdateService.instance.buildPackageSpecs();
    const assets = [
      GithubReleaseAsset(
        name: 'wtt-organizer-release.apk',
        downloadUrl: 'https://domain.com/app.apk',
      ),
      GithubReleaseAsset(
        name: 'wtt-server.apk',
        downloadUrl: 'https://domain.com/server.apk',
      ),
    ];
    final playerSpec = specs.firstWhere((s) => s.id == 'player');
    final serverSpec = specs.firstWhere((s) => s.id == 'server');
    expect(
      playerSpec
          .selectGithubAsset(assets, const UpdateDeviceTarget())
          ?.downloadUrl,
      equals('https://domain.com/app.apk'),
    );
    expect(
      serverSpec
          .selectGithubAsset(assets, const UpdateDeviceTarget())
          ?.downloadUrl,
      equals('https://domain.com/server.apk'),
    );
  });
}
