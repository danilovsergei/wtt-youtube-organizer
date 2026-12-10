import "dart:async";
import "dart:io";
import "dart:typed_data";
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:flutter_app/video/video_player_service.dart";
import "package:flutter_app/video/ytdlp/ytdlp_service.dart";
import "package:flutter_app/video/ytdlp/test_ytdlp.dart";
import "package:media_kit/media_kit.dart";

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
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  testWidgets('UI Test: Progress bar moves and playback switches together with drag and tap seek gestures', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final testService = TestYtDlpService();
    YtDlpService.instance = testService;

    final List<Duration> seekedPositions = [];

    // Mount VideoPlayerWidget:
    // Match duration: 600s (10 minutes)
    // Stream offset: 60s (match starts 1 minute into the YouTube video)
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoPlayerWidget.create(
            key: const Key('main_video_player'),
            matchId: 'match_123',
            youtubeId: 'yt_abc',
            imageUrl: 'https://example.com/thumb.jpg',
            offsetSeconds: 60,
            matchDurationSeconds: 600,
            onDoubleTap: () {},
            autoPlay: false,
            onSeek: (position) {
              seekedPositions.add(position);
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final progressBarFinder = find.byKey(const Key('draggable_progress_bar'));
    final dotFinder = find.byKey(const Key('progress_bar_scrubber_dot'));
    final elapsedTextFinder = find.byKey(const Key('progress_elapsed_time_text'));

    expect(progressBarFinder, findsOneWidget);
    expect(dotFinder, findsOneWidget);
    expect(elapsedTextFinder, findsOneWidget);

    // Initial state: time is 0:00, dot is at origin
    final initialElapsed = tester.widget<Text>(elapsedTextFinder).data;
    expect(initialElapsed, equals('00:00'));
    final initialDotX = tester.getTopLeft(dotFinder).dx;

    final RenderBox barBox = tester.renderObject<RenderBox>(progressBarFinder);
    final double barWidth = barBox.size.width;
    final Offset barOrigin = barBox.localToGlobal(Offset.zero);

    // 1. Drag the scrubber dot to the middle (50% across the progress bar)
    final gesture = await tester.startGesture(barOrigin + const Offset(10, 16));
    await gesture.moveTo(barOrigin + Offset(barWidth * 0.5, 16));
    await tester.pump();

    // Verify while dragging: dot has moved to ~50% and elapsed text shows 5:00
    final draggingDotX = tester.getTopLeft(dotFinder).dx;
    expect(draggingDotX, greaterThan(initialDotX));
    expect(draggingDotX, closeTo(barOrigin.dx + barWidth * 0.5, 25.0));

    final draggingElapsed = tester.widget<Text>(elapsedTextFinder).data;
    expect(draggingElapsed, equals('05:00'));

    // 2. Release drag: verify seek was committed to playback
    await gesture.up();
    await tester.pump();

    expect(seekedPositions, isNotEmpty, reason: 'Playback must receive seek command when drag completes');
    // Offset (60s) + 5 minutes (300s) = 360s
    expect(seekedPositions.last.inSeconds, equals(360),
      reason: 'Playback position must switch to match offset + 5 minutes');

    final afterDragElapsed = tester.widget<Text>(elapsedTextFinder).data;
    expect(afterDragElapsed, equals('05:00'));

    // 3. Tap directly at 80% across the progress bar
    await tester.tapAt(barOrigin + Offset(barWidth * 0.8, 16));
    await tester.pump();

    // Offset (60s) + 8 minutes (480s) = 540s
    expect(seekedPositions.last.inSeconds, equals(540),
      reason: 'Playback position must switch to match offset + 8 minutes on direct tap seek');

    final tapElapsed = tester.widget<Text>(elapsedTextFinder).data;
    expect(tapElapsed, equals('08:00'));

    final tappedDotX = tester.getTopLeft(dotFinder).dx;
    expect(tappedDotX, closeTo(barOrigin.dx + barWidth * 0.8, 25.0),
      reason: 'Scrubber dot must move to the tapped position');
  });
}
