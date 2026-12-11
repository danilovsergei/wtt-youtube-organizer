import "dart:async";
import "dart:io";
import "dart:typed_data";
import 'package:flutter/services.dart';
import "package:flutter/material.dart";
import "package:flutter_test/flutter_test.dart";
import "package:flutter_app/main.dart";
import "package:flutter_app/services/app_update_service.dart";
import "package:media_kit/media_kit.dart";
import 'package:flutter_app/services/settings_service.dart';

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

  setUp(() {
    SettingsService.instance.customSettingsPath = '/tmp/test_settings_${DateTime.now().millisecondsSinceEpoch}.json';
  });

  testWidgets('App Updates & Releases dialog opens from Quick Menu with configurable feed URL', (
    WidgetTester tester,
  ) async {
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
          'name': 'Test Tour',
          'category': 'Senior',
          'matches': [],
        }
      ];
    };

    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // Open Quick Menu via remote menu key
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pump(const Duration(milliseconds: 300));

    // Verify App Updates button exists in Quick Menu
    final updatesButtonFinder = find.byKey(const Key('quick_menu_updates_button'));
    expect(updatesButtonFinder, findsOneWidget, reason: 'App Updates button must be present in Quick Menu');

    // Tap to open App Updates dialog
    await tester.ensureVisible(updatesButtonFinder);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(updatesButtonFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));

    // Verify dialog elements
    expect(find.text('App Updates & Releases'), findsOneWidget);
    expect(find.text('Update Source Feed:'), findsOneWidget);

    final textFieldFinder = find.byType(TextField);
    expect(textFieldFinder, findsOneWidget);
    final textField = tester.widget<TextField>(textFieldFinder);
    expect(textField.controller?.text, equals(AppUpdateService.defaultReleaseUrl));

    expect(find.text('Check for Updates'), findsOneWidget);
    expect(find.text('Close'), findsOneWidget);

    // Close dialog
    await tester.tap(find.text('Close'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Update Source Feed:'), findsNothing);
  });

  testWidgets('Streaming Server dialog shows Install Companion Server button when Phone preset tapped and not installed', (tester) async {
    filterController.customDataFetcher = () async {
      return [
        {
          'id': 'tour_1',
          'name': 'Test Tour',
          'category': 'Senior',
          'matches': [],
        }
      ];
    };
    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Open Quick Menu
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pump(const Duration(milliseconds: 300));

    // Tap Home Streaming Proxy menu item
    final proxyButtonFinder = find.byKey(const Key('quick_menu_proxy_button'));
    expect(proxyButtonFinder, findsOneWidget);
    await tester.ensureVisible(proxyButtonFinder);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(proxyButtonFinder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // Verify dialog opened
    expect(find.text('Streaming Server Connection'), findsOneWidget);
    expect(find.text('Phone (Local)'), findsOneWidget);

    // Tap Phone (Local) preset
    await tester.tap(find.text('Phone (Local)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Verify status message AND the install button appear!
    expect(find.text('WTT Server companion app is not installed on this phone.'), findsOneWidget);
    expect(find.text('Install Companion Server (APK)'), findsOneWidget);
    expect(find.text('View Release & Guide on GitHub'), findsOneWidget);
  });
}