import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/video/screen_inhibitor.dart';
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

class _RecordingScreenLockInhibitor implements ScreenLockInhibitor {
  int enableCalls = 0;
  int disableCalls = 0;

  @override
  Future<void> enable() async {
    enableCalls++;
  }

  @override
  Future<void> disable() async {
    disableCalls++;
  }
}

class _DelayedYtDlpService extends TestYtDlpService {
  int callCount = 0;
  Completer<void>? firstCallGate;

  @override
  Future<VideoStreamMetadata> getVideoStreamMetadata(String youtubeId) async {
    callCount++;
    if (callCount == 1 && firstCallGate != null) {
      await firstCallGate!.future;
    }
    return super.getVideoStreamMetadata(youtubeId);
  }
}

void main() {
  setUpAll(() {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
    YtDlpService.instance = TestYtDlpService();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets('Video player pauses timers and disables screen lock on AppLifecycleState.paused and recovers cleanly on resumed', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;

    final originalInhibitor = ScreenLockService.instance;
    final recorder = _RecordingScreenLockInhibitor();
    ScreenLockService.instance = recorder;

    addTearDown(() {
      ScreenLockService.instance = originalInhibitor;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      isFullscreenNotifier.value = false;
    });

    filterController.reset();
    filterController.setDebugData(
      [
        const Tournament(
          id: 'tour_1',
          name: 'WTT Champions',
          year: 2026,
          type: TournamentType.champions,
          location: 'Macao',
        ),
      ],
      [
        const Match(
          id: 'm_life_1',
          title: 'Player A vs Player B',
          tournamentId: 'tour_1',
          date: '2026-04-01',
          time: '19:00',
          imageUrl: 'https://example.com/1.jpg',
          tag: 'Singles',
          day: 'Day 1',
          stage: 'Final',
          stageOrder: 7,
          youtubeId: 'yt_life_1',
          offsetSeconds: 0,
        ),
      ],
    );

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    filterController.selectMatch(filterController.allMatches.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final disablesBeforePause = recorder.disableCalls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(milliseconds: 100));

    expect(recorder.disableCalls, greaterThan(disablesBeforePause));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Video player handles hidden/detached and mid-load backgrounding without showing false load errors', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;

    final originalInhibitor = ScreenLockService.instance;
    final recorder = _RecordingScreenLockInhibitor();
    ScreenLockService.instance = recorder;

    addTearDown(() {
      ScreenLockService.instance = originalInhibitor;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      isFullscreenNotifier.value = false;
    });

    filterController.reset();
    filterController.setDebugData(
      [
        const Tournament(
          id: 'tour_1',
          name: 'WTT Champions',
          year: 2026,
          type: TournamentType.champions,
          location: 'Macao',
        ),
      ],
      [
        const Match(
          id: 'm_life_2',
          title: 'Player C vs Player D',
          tournamentId: 'tour_1',
          date: '2026-04-01',
          time: '20:00',
          imageUrl: 'https://example.com/2.jpg',
          tag: 'Singles',
          day: 'Day 1',
          stage: 'Final',
          stageOrder: 7,
          youtubeId: 'yt_life_2',
          offsetSeconds: 0,
        ),
      ],
    );

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    filterController.selectMatch(filterController.allMatches.first);
    await tester.pump();

    // Background immediately during load: must not produce "Playback failed to start"
    final disablesBeforeHidden = recorder.disableCalls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(milliseconds: 100));
    expect(recorder.disableCalls, greaterThan(disablesBeforeHidden));

    final disablesBeforeDetached = recorder.disableCalls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pump(const Duration(milliseconds: 100));
    expect(recorder.disableCalls, greaterThan(disablesBeforeDetached));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('Playback failed to start'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Backgrounding during metadata fetch resets started state and allows re-triggering Play on resume', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;

    final delayedService = _DelayedYtDlpService()..firstCallGate = Completer<void>();
    YtDlpService.instance = delayedService;

    addTearDown(() {
      YtDlpService.instance = TestYtDlpService();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      isFullscreenNotifier.value = false;
    });

    filterController.reset();
    filterController.setDebugData(
      [
        const Tournament(
          id: 'tour_1',
          name: 'WTT Champions',
          year: 2026,
          type: TournamentType.champions,
          location: 'Macao',
        ),
      ],
      [
        const Match(
          id: 'm_life_meta',
          title: 'Player E vs Player F',
          tournamentId: 'tour_1',
          date: '2026-04-01',
          time: '21:00',
          imageUrl: 'https://example.com/3.jpg',
          tag: 'Singles',
          day: 'Day 1',
          stage: 'Final',
          stageOrder: 7,
          youtubeId: 'yt_life_meta',
          offsetSeconds: 0,
        ),
      ],
    );

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    filterController.selectMatch(filterController.allMatches.first);
    await tester.pump();
    expect(delayedService.callCount, 1);

    // Enter background before metadata resolves
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    delayedService.firstCallGate!.complete();
    await tester.pump(const Duration(milliseconds: 50));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.textContaining('Playback failed to start'), findsNothing);
    expect(find.byIcon(Icons.play_arrow), findsWidgets);

    // Tapping Play after resume must re-run metadata extraction instead of no-op playOrPause()
    await tester.tap(find.byIcon(Icons.play_arrow).last);
    await tester.pump(const Duration(milliseconds: 100));

    expect(delayedService.callCount, 2);
    expect(tester.takeException(), isNull);
  });

  test('Android Kotlin contract: PowerVR Impeller opt-out + safe SurfaceView global ref release + transparent overlay mode', () {
    final mainActivityPath = File('android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt').existsSync()
        ? 'android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt'
        : 'frontend/android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt';
    final nativeSurfacePath = File('packages/native_surface_view/android/src/main/kotlin/com/example/native_surface_view/NativeSurfaceView.kt').existsSync()
        ? 'packages/native_surface_view/android/src/main/kotlin/com/example/native_surface_view/NativeSurfaceView.kt'
        : 'frontend/packages/native_surface_view/android/src/main/kotlin/com/example/native_surface_view/NativeSurfaceView.kt';

    final mainKt = File(mainActivityPath).readAsStringSync();
    expect(mainKt, contains('getFlutterShellArgs'));
    expect(mainKt, contains('shouldDisableImpeller'));
    expect(mainKt, contains('ARG_DISABLE_IMPELLER'));
    expect(mainKt, contains('BackgroundMode.transparent'));

    final surfaceKt = File(nativeSurfacePath).readAsStringSync();
    expect(surfaceKt, contains('MethodChannel.Result'));
    expect(surfaceKt, contains('AtomicBoolean'));
    expect(surfaceKt, contains('deleteGlobalObjectRef'));
    expect(surfaceKt, contains('pendingReleases'));
    expect(surfaceKt, contains('cleanupRef()'));
  });
}
