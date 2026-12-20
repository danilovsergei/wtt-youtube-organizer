import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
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
  late String settingsPath;

  setUpAll(() {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
    YtDlpService.instance = TestYtDlpService();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    settingsPath = '/tmp/seamless_ui_${DateTime.now().microsecondsSinceEpoch}.json';
    SettingsService.instance.customSettingsPath = settingsPath;
    ProxyDiscoveryService.instance.resetForTest();
    ProxyDiscoveryService.instance.isAndroidOverride = true;
    filterController.reset();
    filterController.setDebugData(
      [
        const Tournament(
          id: 't1',
          name: 'WTT Champions',
          year: 2026,
          type: TournamentType.champions,
          location: 'Macao',
        ),
      ],
      [
        const Match(
          id: 'm1',
          title: 'Fan vs Ma',
          tournamentId: 't1',
          date: '2026-04-01',
          time: '19:00',
          imageUrl: 'https://example.com/1.jpg',
          tag: 'Singles',
          day: 'Day 1',
          stage: 'Final',
          stageOrder: 7,
          youtubeId: 'yt1',
          offsetSeconds: 0,
        ),
      ],
    );
  });

  tearDown(() {
    ProxyDiscoveryService.instance.resetForTest();
    SettingsService.instance.customSettingsPath = null;
    final f = File(settingsPath);
    if (f.existsSync()) f.deleteSync();
  });

  testWidgets('Cold-start play frame reacts cleanly to startingLocalhost, connectedLocalhost, installedNotRunning, and notInstalled', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final discovery = ProxyDiscoveryService.instance;
    discovery.setAvailabilityForTest(StreamingServerAvailability.notInstalled);

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    // 1. notInstalled -> shows Streaming Server Required + GitHub Releases install button + Retry Home Wi-Fi Detection
    expect(find.text('Streaming Server Required'), findsOneWidget);
    expect(find.textContaining('GitHub Releases'), findsOneWidget);
    expect(find.text('Retry Home Wi-Fi Detection'), findsOneWidget);

    // 1b. checking -> shows neutral Checking state (not Streaming Server Required)
    discovery.setAvailabilityForTest(StreamingServerAvailability.checking);
    await tester.pump();
    expect(find.text('Checking Streaming Server...'), findsOneWidget);
    expect(find.text('Streaming Server Required'), findsNothing);

    // 2. startingLocalhost -> shows Starting Local Streaming Server progress state (no error/required block)
    discovery.setAvailabilityForTest(StreamingServerAvailability.startingLocalhost);
    await tester.pump();
    expect(find.text('Starting Local Streaming Server...'), findsOneWidget);
    expect(find.text('Streaming Server Required'), findsNothing);

    // 3. installedNotRunning -> shows Start Local Server action
    discovery.setAvailabilityForTest(StreamingServerAvailability.installedNotRunning);
    await tester.pump();
    expect(find.text('Start Local Server'), findsOneWidget);
    expect(find.text('Retry Home Wi-Fi Detection'), findsOneWidget);

    // 4. connectedLocalhost -> clears unavailable banner and shows ready-to-play state
    discovery.setAvailabilityForTest(StreamingServerAvailability.connectedLocalhost);
    await tester.pump();
    expect(find.text('Streaming Server Required'), findsNothing);
    expect(find.text('Starting Local Streaming Server...'), findsNothing);
    expect(find.text('Start Local Server'), findsNothing);

    // 5. Turning auto-discovery OFF while connectedLocalhost keeps playback enabled
    discovery.setAutoDiscoveryEnabled(false);
    await tester.pump();
    expect(find.text('Streaming Proxy Disabled'), findsNothing);
  });

  testWidgets('Quick Menu reflects connectedLocalhost, checking, startingLocalhost, and notInstalled without misleading local player label', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final discovery = ProxyDiscoveryService.instance;
    discovery.setAvailabilityForTest(StreamingServerAvailability.connectedLocalhost);

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('On-Device Server (127.0.0.1:8080)'), findsOneWidget);
    expect(find.textContaining('using local player'), findsNothing);

    discovery.setAvailabilityForTest(StreamingServerAvailability.checking);
    await tester.pump();
    expect(find.text('Checking streaming server...'), findsOneWidget);

    discovery.setAvailabilityForTest(StreamingServerAvailability.startingLocalhost);
    await tester.pump();
    expect(find.text('Starting local streaming server...'), findsOneWidget);

    discovery.setAvailabilityForTest(StreamingServerAvailability.notInstalled);
    await tester.pump();
    expect(find.text('Away from home LAN • Local server not installed'), findsOneWidget);
    expect(find.textContaining('using local player'), findsNothing);
  });
}
