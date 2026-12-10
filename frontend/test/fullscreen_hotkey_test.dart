import "dart:async";
import "dart:io";
import "dart:typed_data";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:flutter_app/main.dart";
import "package:media_kit/media_kit.dart";
import "package:flutter_app/video/ytdlp/ytdlp_service.dart";
import "package:flutter_app/video/ytdlp/test_ytdlp.dart";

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
    YtDlpService.instance = TestYtDlpService();
    HttpOverrides.global = _TestHttpOverrides();
    MediaKit.ensureInitialized();
  });

  setUp(() {
    filterController.customDataFetcher = null;
    isFullscreenNotifier.value = false;
  });

  testWidgets("F key hotkey toggles full screen and back", (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    filterController.customDataFetcher = () async {
      return [
        {
          'id': 'tour_1',
          'name': 'Test Championship',
          'category': 'Senior',
          'matches': [
            {
              'id': 'm1',
              'player1': 'Player A',
              'player2': 'Player B',
              'youtube_id': 'vid1',
              'time': '10:00',
              'stage': 'Final',
              'stage_order': 7,
              'tournament_name': 'Test Championship',
              'tournament_id': 'tour_1',
              'video_offset_seconds': 0,
            }
          ]
        }
      ];
    };

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(isFullscreenNotifier.value, isFalse, reason: "Initially should not be in fullscreen");

    // 1. Press 'F' key: should toggle TO fullscreen
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump(const Duration(milliseconds: 100));

    expect(isFullscreenNotifier.value, isTrue, reason: "Pressing F should toggle to fullscreen");

    // 2. Press 'F' key again: should toggle BACK from fullscreen
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump(const Duration(milliseconds: 100));

    expect(isFullscreenNotifier.value, isFalse, reason: "Pressing F again should toggle back from fullscreen");
  });

  testWidgets("F key does not toggle fullscreen while typing in a text field", (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    filterController.customDataFetcher = () async {
      return [
        {
          'id': 'tour_1',
          'name': 'Test Championship',
          'category': 'Senior',
          'matches': []
        }
      ];
    };

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(isFullscreenNotifier.value, isFalse);

    // Focus the search text field
    final searchFinder = find.byType(TextField);
    if (searchFinder.evaluate().isNotEmpty) {
      await tester.tap(searchFinder.first);
      await tester.pump();

      // Press 'F' while search text field is focused
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pump();

      expect(isFullscreenNotifier.value, isFalse, reason: "Typing F into search field must NOT trigger fullscreen");
    }
  });
}
