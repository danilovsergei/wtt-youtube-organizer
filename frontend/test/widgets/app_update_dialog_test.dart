import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart';
import 'package:package_info_plus/package_info_plus.dart';

final Uint8List _transparentPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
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
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) {}
  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) {}
  @override
  set authenticate(
    Future<bool> Function(Uri url, String scheme, String? realm)? f,
  ) {}
  @override
  set authenticateProxy(
    Future<bool> Function(String host, int port, String scheme, String? realm)?
    f,
  ) {}
  @override
  set badCertificateCallback(
    bool Function(X509Certificate cert, String host, int port)? callback,
  ) {}
  @override
  set findProxy(String Function(Uri url)? f) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _MockHttpClientRequest();
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _MockHttpClientRequest();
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

class _MockHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _transparentPng.length;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  final HttpHeaders headers = _MockHttpHeaders();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable([_transparentPng]).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

bool _isFocusInside(Finder finder) {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return false;
  final targets = finder.evaluate().toSet();
  if (targets.contains(ctx)) return true;
  var inside = false;
  ctx.visitAncestorElements((ancestor) {
    if (targets.contains(ancestor)) {
      inside = true;
      return false;
    }
    return true;
  });
  return inside;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int maxAttempts = 20,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Timed out waiting for $finder');
}

Future<void> _openUpdatesDialog(
  WidgetTester tester, {
  required Finder waitFor,
}) async {
  filterController.customDataFetcher = () async => [
    {'id': 'tour_1', 'name': 'Test Tour', 'category': 'Senior', 'matches': []},
  ];
  await tester.pumpWidget(const WttApp());
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
  await tester.pump(const Duration(milliseconds: 300));
  final updatesBtn = find.byKey(const Key('quick_menu_updates_button'));
  await tester.ensureVisible(updatesBtn);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(updatesBtn);
  await tester.pump();
  await _pumpUntil(tester, waitFor);
  // Allow the Quick Menu bottom sheet pop transition to finish.
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  setUpAll(() {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
  });

  late String testSettingsPath;

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'WTT Organizer',
      packageName: 'io.github.danilovsergei.wtt',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    testSettingsPath =
        '/tmp/test_settings_${DateTime.now().microsecondsSinceEpoch}.json';
    SettingsService.instance.customSettingsPath = testSettingsPath;
  });

  tearDown(() {
    AppUpdateService.instance.isFlatpakOverride = null;
    AppUpdateService.instance.customHttpClient = null;
    ProxyDiscoveryService.instance.resetForTest();
    SettingsService.instance.customSettingsPath = null;
    final f = File(testSettingsPath);
    if (f.existsSync()) f.deleteSync();
  });

  testWidgets(
    'App Updates dialog checks GitHub + passive LAN proxy automatically with zero TextFields or track tabs',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final proxy = ProxyDiscoveryService.instance;
      proxy.resetForTest();
      proxy.setAutoDiscoveryEnabled(false);
      var discoverCalls = 0;
      proxy.lanUpdateFeedDiscoverOverride = () async {
        discoverCalls++;
        return 'http://192.168.31.49:8080';
      };

      final nowEpoch = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      AppUpdateService.instance.isFlatpakOverride = false;
      AppUpdateService.instance.customHttpClient = MockClient((request) async {
        if (request.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode({
              'tag_name': 'v1.0.0',
              'published_at': DateTime.fromMillisecondsSinceEpoch(
                (nowEpoch - 5000) * 1000,
                isUtc: true,
              ).toIso8601String(),
              'assets': [
                {
                  'name': 'wtt-organizer-release.apk',
                  'browser_download_url':
                      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.0.0/wtt-organizer-release.apk',
                },
                {
                  'name': 'wtt-server.apk',
                  'browser_download_url':
                      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.0.0/wtt-server.apk',
                },
              ],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'version_name': '1.0.0',
            'build_number': '${nowEpoch + 3600}',
            'git_commit': 'abc1234',
            'download_url':
                'http://192.168.31.49:8080/download/wtt-organizer-release.apk',
            'server_download_url':
                'http://192.168.31.49:8080/download/wtt-server.apk',
            'server_build_number': '${nowEpoch + 3600}',
          }),
          200,
        );
      });

      await _openUpdatesDialog(
        tester,
        waitFor: find.textContaining('Local Server'),
      );

      expect(find.text('App Updates & Releases'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Local Dev'), findsNothing);
      expect(find.text('Release Track:'), findsNothing);

      expect(discoverCalls, equals(1));
      expect(proxy.isAutoDiscoveryEnabled, isFalse);
      expect(proxy.isVerifiedOnLAN, isFalse);

      expect(find.text('WTT Player App'), findsOneWidget);
      expect(find.text('WTT Server Companion'), findsOneWidget);
      expect(find.textContaining('Local Server'), findsWidgets);
      expect(
        _isFocusInside(find.byKey(const Key('updater_primary_action_button'))),
        isTrue,
      );

      await tester.tap(find.text('Close'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('App Updates & Releases'), findsNothing);
    },
  );

  testWidgets(
    'Flatpak App Updates dialog shows copyable install command and recovers on Check Again',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      final copiedTexts = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>?;
              final text = args?['text']?.toString();
              if (text != null) copiedTexts.add(text);
            }
            return null;
          });
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      var requestCount = 0;
      AppUpdateService.instance.isFlatpakOverride = true;
      AppUpdateService.instance.customHttpClient = MockClient((request) async {
        requestCount++;
        if (requestCount == 1) {
          return http.Response('Internal Server Error', 500);
        }
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.1.0',
            'assets': [
              {
                'name': 'wtt.flatpak',
                'browser_download_url':
                    'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v2.1.0/wtt.flatpak',
              },
            ],
          }),
          200,
        );
      });

      await _openUpdatesDialog(
        tester,
        waitFor: find.textContaining('Could not check GitHub Releases:'),
      );

      expect(
        find.textContaining('Could not check GitHub Releases:'),
        findsOneWidget,
      );
      expect(find.textContaining('HTTP 500'), findsOneWidget);
      expect(find.text('WTT Server Companion'), findsNothing);
      expect(
        _isFocusInside(find.byKey(const Key('updater_check_button'))),
        isTrue,
      );

      await tester.tap(find.text('Check Again'));
      await tester.pump();
      await _pumpUntil(tester, find.text('Update Available'));

      expect(find.text('Update Available'), findsOneWidget);
      expect(find.text('Latest: v2.1.0'), findsOneWidget);
      await tester.tap(find.byKey(const Key('copy_flatpak_command_button')));
      await tester.pump();
      expect(find.text('Copied!'), findsOneWidget);
      expect(
        copiedTexts.single,
        contains('releases/download/v2.1.0/wtt.flatpak'),
      );
    },
  );

  testWidgets(
    'Streaming Server dialog shows Install Companion Server button when Phone preset tapped and not installed',
    (tester) async {
      filterController.customDataFetcher = () async => [
        {
          'id': 'tour_1',
          'name': 'Test Tour',
          'category': 'Senior',
          'matches': [],
        },
      ];
      await tester.pumpWidget(const WttApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pump(const Duration(milliseconds: 300));
      final proxyButtonFinder = find.byKey(
        const Key('quick_menu_proxy_button'),
      );
      expect(proxyButtonFinder, findsOneWidget);
      await tester.ensureVisible(proxyButtonFinder);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(proxyButtonFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.text('Streaming Server Connection'), findsOneWidget);
      expect(find.text('Phone (Local)'), findsOneWidget);
      await tester.tap(find.text('Phone (Local)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('WTT Server companion app is not installed on this phone.'),
        findsOneWidget,
      );
      expect(find.text('Install Companion Server (APK)'), findsOneWidget);
      expect(find.text('View Release & Guide on GitHub'), findsOneWidget);
    },
  );

  group('Streaming Server Connection dialog LAN discovery', () {
    Future<void> openProxyDialog(WidgetTester tester) async {
      final previousFetcher = filterController.customDataFetcher;
      addTearDown(() => filterController.customDataFetcher = previousFetcher);
      filterController.customDataFetcher = () async => [
        {
          'id': 'tour_1',
          'name': 'Test Tour',
          'category': 'Senior',
          'matches': [],
        },
      ];
      await tester.pumpWidget(const WttApp());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pump(const Duration(milliseconds: 300));
      final proxyButtonFinder = find.byKey(
        const Key('quick_menu_proxy_button'),
      );
      await tester.ensureVisible(proxyButtonFinder);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(proxyButtonFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Streaming Server Connection'), findsOneWidget);
    }

    testWidgets(
      'leaves host field empty when unconfigured and discovers server on Home PC tap',
      (tester) async {
        final proxy = ProxyDiscoveryService.instance;
        proxy.resetForTest();
        addTearDown(proxy.resetForTest);

        final prevSettingsPath = SettingsService.instance.customSettingsPath;
        final prevWebStorage = SettingsService.instance.webStorageOverride;
        SettingsService.instance.customSettingsPath = null;
        SettingsService.instance.webStorageOverride = <String, String>{};
        addTearDown(() {
          SettingsService.instance.customSettingsPath = prevSettingsPath;
          SettingsService.instance.webStorageOverride = prevWebStorage;
        });

        proxy.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1'};

        proxy.customHttpClient = MockClient((req) async {
          if (req.url.toString() == 'http://10.0.0.42:9090/health') {
            return http.Response(
              jsonEncode({
                'status': 'ok',
                'service': 'wtt-stream-proxy',
                'hostname': 'HomeDesktop',
                'platform': 'linux',
                'has_updates': true,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        });

        await openProxyDialog(tester);

        var discoverCalls = 0;
        proxy.lanDiscoverOverride = () async {
          discoverCalls++;
          proxy.setServerForTest(
            host: '10.0.0.42',
            port: 9090,
            verified: false,
          );
          return true;
        };

        final hostField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Server IP / Host'),
        );
        expect(hostField.controller?.text, isEmpty);

        await tester.tap(find.text('Home PC'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(discoverCalls, equals(1));
        expect(hostField.controller?.text, equals('10.0.0.42'));
        expect(proxy.availability, equals(StreamingServerAvailability.connectedLan));
        expect(proxy.isVerifiedOnLAN, isTrue);
        expect(proxy.hasActiveStreamingServer, isTrue);
        expect(find.textContaining('Connected successfully to HomeDesktop'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 700));
      },
    );

    testWidgets(
      'shows not-found message when Home PC LAN discovery finds no server',
      (tester) async {
        final proxy = ProxyDiscoveryService.instance;
        proxy.resetForTest();
        addTearDown(proxy.resetForTest);

        final prevSettingsPath = SettingsService.instance.customSettingsPath;
        final prevWebStorage = SettingsService.instance.webStorageOverride;
        SettingsService.instance.customSettingsPath = null;
        SettingsService.instance.webStorageOverride = <String, String>{};
        addTearDown(() {
          SettingsService.instance.customSettingsPath = prevSettingsPath;
          SettingsService.instance.webStorageOverride = prevWebStorage;
        });

        proxy.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1'};

        await openProxyDialog(tester);

        var discoverCalls = 0;
        proxy.lanDiscoverOverride = () async {
          discoverCalls++;
          return false;
        };

        await tester.tap(find.text('Home PC'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(discoverCalls, equals(1));
        expect(
          find.textContaining('No WTT Streaming Server found on your local network'),
          findsOneWidget,
        );
      },
    );
  });
}
