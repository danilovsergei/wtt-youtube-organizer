import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:flutter_app/services/playback_progress_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/services/supabase_management_service.dart';
import 'package:flutter_app/services/user_database_sync_service.dart';
import 'package:flutter_app/video/video_player_service.dart';
import 'package:flutter_app/video/video_player_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

class _StubStatusHttpClient extends http.BaseClient {
  final int statusCode;
  final String body;
  final Object? throwError;

  _StubStatusHttpClient(this.statusCode, this.body, {this.throwError});

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (throwError != null) {
      throw throwError!;
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(body.codeUnits),
      statusCode,
      request: request,
      headers: const {'content-type': 'application/json'},
    );
  }
}

bool Function() _wireEnsureBestServerProbe() {
  var probeCalled = false;
  ProxyDiscoveryService.instance.localIpsProvider = () async =>
      const <String>{};
  ProxyDiscoveryService.instance.networkTypeProvider = () async {
    probeCalled = true;
    return 'none';
  };
  ProxyDiscoveryService.instance.localhostHealthChecker = () async {
    probeCalled = true;
    return false;
  };
  ProxyDiscoveryService.instance.serverInstalledChecker = () async => false;
  return () => probeCalled;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Web Menu Visibility & Naming Parity', () {
    setUp(() {
      filterController.customDataFetcher = null;
      SettingsService.instance.customSettingsPath = null;
      SettingsService.instance.webStorageOverride = {};
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
    });

    tearDown(() {
      filterController.customDataFetcher = null;
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.webStorageOverride = null;
      SettingsService.instance.customSettingsPath = null;
    });

    testWidgets(
      'Web sidebar hides Menu buttons, shows Refresh button and Link Device',
      (tester) async {
        SupabaseManagementService.isWebRuntime = () => true;
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Sidebar())),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('sidebar_logo_menu_button')), findsNothing);
        expect(find.text('Menu'), findsNothing);
        expect(
          find.byKey(const Key('sidebar_web_refresh_button')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(Sidebar),
            matching: find.ancestor(
              of: find.byKey(const Key('sidebar_web_refresh_button')),
              matching: find.byWidgetPredicate(
                (w) => w is Material && w.type != MaterialType.transparency,
              ),
            ),
          ),
          findsOneWidget,
        );
        expect(find.text('Link Device'), findsOneWidget);
        expect(find.text('Logs'), findsOneWidget);
        expect(find.text('Link TV'), findsNothing);
      },
    );

    testWidgets('Web sidebar Refresh button closes open mobile drawer', (
      tester,
    ) async {
      SupabaseManagementService.isWebRuntime = () => true;
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final scaffoldKey = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            key: scaffoldKey,
            drawer: const Drawer(child: Sidebar()),
            body: const SizedBox.shrink(),
          ),
        ),
      );
      scaffoldKey.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(scaffoldKey.currentState!.isDrawerOpen, isTrue);

      await tester.tap(find.byKey(const Key('sidebar_web_refresh_button')));
      await tester.pumpAndSettle();
      expect(scaffoldKey.currentState!.isDrawerOpen, isFalse);
    });

    testWidgets('Web sidebar Refresh button triggers MainScreen refresh', (
      tester,
    ) async {
      SupabaseManagementService.isWebRuntime = () => true;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      filterController.setDebugData(const [], const []);
      var fetchCalls = 0;
      filterController.customDataFetcher = () async {
        fetchCalls++;
        return [];
      };

      await tester.pumpWidget(const MaterialApp(home: MainScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('sidebar_web_refresh_button')));
      await tester.pumpAndSettle();

      expect(fetchCalls, 1);
    });

    testWidgets(
      'Native sidebar keeps single Menu button without duplicate quick action bar or footer rows',
      (tester) async {
        SupabaseManagementService.isWebRuntime = () => false;
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Sidebar())),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('sidebar_logo_menu_button')),
          findsOneWidget,
        );
        expect(find.text('Menu'), findsOneWidget);
        expect(
          find.byKey(const Key('sidebar_web_refresh_button')),
          findsNothing,
        );
        expect(find.text('Link Device'), findsNothing);
        expect(find.text('Cloud Sync'), findsNothing);
        expect(find.text('Diagnostics'), findsNothing);
      },
    );

    testWidgets(
      'Quick Menu on Web hides Proxy, Timeout, Updates, version footer, and TV subtitle',
      (tester) async {
        SupabaseManagementService.isWebRuntime = () => true;
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final wasProbeCalled = _wireEnsureBestServerProbe();

        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  capturedContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        MainScreen.openQuickMenu(capturedContext);
        await tester.pumpAndSettle();

        expect(wasProbeCalled(), isFalse);
        expect(find.text('Cloud Sync'), findsOneWidget);
        expect(find.text('Linked Devices'), findsOneWidget);
        expect(find.text('Diagnostics & Logs'), findsOneWidget);
        expect(find.text('Refresh Matches'), findsOneWidget);

        expect(find.text('TV Remote Menu'), findsNothing);
        expect(find.byKey(const Key('quick_menu_proxy_button')), findsNothing);
        expect(
          find.byKey(const Key('quick_menu_timeout_button')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('quick_menu_updates_button')),
          findsNothing,
        );
        expect(find.byKey(const Key('quick_menu_version_label')), findsNothing);
      },
    );

    testWidgets(
      'Web MainScreen ignores TV menu keys while native opens Quick Menu',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        filterController.setDebugData(const [], const []);
        final wasProbeCalled = _wireEnsureBestServerProbe();

        SupabaseManagementService.isWebRuntime = () => true;
        await tester.pumpWidget(const MaterialApp(home: MainScreen()));
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(
          LogicalKeyboardKey.settings,
          physicalKey: PhysicalKeyboardKey.contextMenu,
        );
        await tester.pumpAndSettle();

        expect(find.text('Quick Menu'), findsNothing);
        expect(wasProbeCalled(), isFalse);

        SupabaseManagementService.isWebRuntime = () => false;
        await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await tester.pumpAndSettle();

        expect(find.text('Quick Menu'), findsOneWidget);
        expect(wasProbeCalled(), isTrue);
      },
    );

    testWidgets(
      'VideoHero on Web never shows Streaming Proxy Disabled blocker banner',
      (tester) async {
        SupabaseManagementService.isWebRuntime = () => true;
        ProxyDiscoveryService.instance.setAutoDiscoveryEnabled(false);

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: VideoHero())),
        );
        await tester.pump();

        expect(find.byKey(const Key('cold_start_banner')), findsOneWidget);
        expect(find.text('Streaming Proxy Disabled'), findsNothing);
        expect(find.text('Streaming Server Required'), findsNothing);
        expect(find.text('Enable Home Streaming Proxy'), findsNothing);
      },
    );

    testWidgets(
      'Native Menu button shows live sync alert dot for paused/error states and hides when disconnected',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('menu_sync_dot_');
        final prevSettingsPath = SettingsService.instance.customSettingsPath;
        final prevProgressPath =
            PlaybackProgressService.instance.customStoragePath;
        SettingsService.instance.customSettingsPath =
            '${tempDir.path}/settings.json';
        PlaybackProgressService.instance.customStoragePath =
            '${tempDir.path}/progress.json';
        SupabaseManagementService.isWebRuntime = () => false;
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;

        addTearDown(() {
          SettingsService.instance.customSettingsPath = prevSettingsPath;
          PlaybackProgressService.instance.customStoragePath = prevProgressPath;
          SupabaseManagementService.resetWebOAuthTestingHooks();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });

        await tester.runAsync(
          () => UserDatabaseSyncService.instance.disconnect(),
        );
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: MobileHeader(onRefresh: () {}))),
        );
        await tester.pump();
        expect(find.byKey(const Key('menu_sync_alert_dot')), findsNothing);

        final pausedClient = await tester.runAsync(() async {
          final client = SupabaseClient(
            'http://127.0.0.1:1',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: _StubStatusHttpClient(
              0,
              '',
              throwError: const SocketException(
                'Failed host lookup: "paused.supabase.co"',
              ),
            ),
          );
          UserDatabaseSyncService.instance.setClientForTesting(
            client,
            projectUrl: 'http://127.0.0.1:1',
          );
          await UserDatabaseSyncService.instance.syncAll();
          return client;
        });
        await tester.pump();

        expect(UserDatabaseSyncService.instance.status, SyncStatus.paused);
        final pausedDot = find.byKey(const Key('menu_sync_alert_dot'));
        expect(pausedDot, findsOneWidget);
        expect(
          (tester.widget<Container>(pausedDot).decoration as BoxDecoration)
              .color,
          const Color(0xFFF59E0B),
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == 'Cloud sync paused',
          ),
          findsOneWidget,
        );

        final errorClient = await tester.runAsync(() async {
          final client = SupabaseClient(
            'http://127.0.0.1:1',
            'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
            httpClient: _StubStatusHttpClient(401, '{"message":"Invalid JWT"}'),
          );
          UserDatabaseSyncService.instance.setClientForTesting(
            client,
            projectUrl: 'http://127.0.0.1:1',
          );
          await UserDatabaseSyncService.instance.syncAll();
          return client;
        });
        await tester.pump();

        expect(UserDatabaseSyncService.instance.status, SyncStatus.error);
        final errorDot = find.byKey(const Key('menu_sync_alert_dot'));
        expect(errorDot, findsOneWidget);
        expect(
          (tester.widget<Container>(errorDot).decoration as BoxDecoration)
              .color,
          const Color(0xFFF87171),
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == 'Cloud sync error',
          ),
          findsOneWidget,
        );

        await tester.runAsync(() async {
          await UserDatabaseSyncService.instance.disconnect();
          await pausedClient!.dispose();
          await errorClient!.dispose();
        });
        await tester.pump();
        expect(find.byKey(const Key('menu_sync_alert_dot')), findsNothing);
      },
    );
  });

  group('Android WebView Default & Play Store Flavor', () {
    setUp(() {
      filterController.customDataFetcher = null;
      SettingsService.instance.customSettingsPath = null;
      SettingsService.instance.webStorageOverride = {};
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
      isPlayStoreBuildRuntime = () => false;
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      isPlayStoreBuildRuntime = () => AppUpdateService.isPlayStoreBuild;
      filterController.customDataFetcher = null;
      SupabaseManagementService.resetWebOAuthTestingHooks();
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.webStorageOverride = null;
      SettingsService.instance.customSettingsPath = null;
    });

    test(
      'VideoPlayerWidget.create switches between MPV and WebVideoPlayerWidget',
      () {
        final iframePlayer = VideoPlayerWidget.create(
          matchId: 'm1',
          youtubeId: 'yt1',
          imageUrl: '',
          offsetSeconds: 0,
          onDoubleTap: () {},
          useIframePlayer: true,
        );
        final nativePlayer = VideoPlayerWidget.create(
          matchId: 'm1',
          youtubeId: 'yt1',
          imageUrl: '',
          offsetSeconds: 0,
          onDoubleTap: () {},
          useIframePlayer: false,
        );

        expect(iframePlayer, isA<WebVideoPlayerWidget>());
        expect(nativePlayer, isNot(isA<WebVideoPlayerWidget>()));
      },
    );

    test(
      'ProxyDiscoveryService defaults proxy auto-discovery OFF on Android and ON on desktop',
      () async {
        final proxy = ProxyDiscoveryService.instance;
        proxy.localIpsProvider = () async => const <String>{};
        proxy.networkTypeProvider = () async => 'none';
        proxy.localhostHealthChecker = () async => false;
        proxy.serverInstalledChecker = () async => false;

        proxy.isAndroidOverride = true;
        await proxy.initialize();
        expect(proxy.isAutoDiscoveryEnabled, isFalse);

        proxy.resetForTest();
        proxy.localIpsProvider = () async => const <String>{};
        proxy.networkTypeProvider = () async => 'none';
        proxy.localhostHealthChecker = () async => false;
        proxy.serverInstalledChecker = () async => false;
        proxy.isAndroidOverride = false;
        await proxy.initialize();
        expect(proxy.isAutoDiscoveryEnabled, isTrue);
      },
    );

    testWidgets(
      'Android GitHub build uses WebView by default with single Home Streaming Proxy toggle',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SupabaseManagementService.isWebRuntime = () => false;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        isPlayStoreBuildRuntime = () => false;
        ProxyDiscoveryService.instance.isAndroidOverride = true;
        ProxyDiscoveryService.instance.localIpsProvider = () async =>
            const <String>{};
        ProxyDiscoveryService.instance.networkTypeProvider = () async => 'none';
        ProxyDiscoveryService.instance.localhostHealthChecker = () async =>
            false;
        ProxyDiscoveryService.instance.serverInstalledChecker = () async =>
            false;
        await ProxyDiscoveryService.instance.initialize();
        expect(ProxyDiscoveryService.instance.isAutoDiscoveryEnabled, isFalse);

        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  Builder(
                    builder: (context) {
                      capturedContext = context;
                      return const SizedBox.shrink();
                    },
                  ),
                  const Expanded(child: VideoHero()),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Streaming Proxy Disabled'), findsNothing);
        expect(find.text('Streaming Server Required'), findsNothing);

        MainScreen.openQuickMenu(capturedContext);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('quick_menu_android_iframe_toggle')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('quick_menu_proxy_button')),
          findsOneWidget,
        );
        expect(
          find.text('Off • Built-in YouTube WebView player'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('quick_menu_timeout_button')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('quick_menu_updates_button')),
          findsOneWidget,
        );

        final proxySwitch = find.descendant(
          of: find.byKey(const Key('quick_menu_proxy_button')),
          matching: find.byType(Switch),
        );
        await tester.tap(proxySwitch);
        await tester.pumpAndSettle();
        expect(ProxyDiscoveryService.instance.isAutoDiscoveryEnabled, isTrue);
        expect(
          find.byKey(const Key('quick_menu_timeout_button')),
          findsOneWidget,
        );

        Navigator.of(capturedContext).pop();
        await tester.pumpAndSettle();
        expect(find.text('Streaming Server Required'), findsOneWidget);
      },
    );

    testWidgets(
      'Android Play Store build hides Proxy, Timeout, and Updates and never probes proxy',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SupabaseManagementService.isWebRuntime = () => false;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        isPlayStoreBuildRuntime = () => true;
        ProxyDiscoveryService.instance.isAndroidOverride = true;

        final readProbeCalled = _wireEnsureBestServerProbe();

        late BuildContext capturedContext;
        await tester.pumpWidget(const WttApp());
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pump();
        expect(readProbeCalled(), isFalse);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  Builder(
                    builder: (context) {
                      capturedContext = context;
                      return const SizedBox.shrink();
                    },
                  ),
                  const Expanded(child: VideoHero()),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Streaming Proxy Disabled'), findsNothing);
        expect(find.text('Streaming Server Required'), findsNothing);

        MainScreen.openQuickMenu(capturedContext);
        await tester.pumpAndSettle();

        expect(readProbeCalled(), isFalse);
        expect(find.text('Cloud Sync'), findsOneWidget);
        expect(find.text('Linked Devices'), findsOneWidget);
        expect(find.text('Diagnostics & Logs'), findsOneWidget);
        expect(find.text('Refresh Matches'), findsOneWidget);

        expect(
          find.byKey(const Key('quick_menu_android_iframe_toggle')),
          findsNothing,
        );
        expect(find.byKey(const Key('quick_menu_proxy_button')), findsNothing);
        expect(
          find.byKey(const Key('quick_menu_timeout_button')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('quick_menu_updates_button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Quick Menu hides TV Remote Menu label on narrow phone width and omits v1.0.0 placeholder flash',
      (tester) async {
        tester.view.physicalSize = const Size(392, 850);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SupabaseManagementService.isWebRuntime = () => false;
        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  capturedContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        MainScreen.openQuickMenu(capturedContext);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('TV Remote Menu'), findsNothing);
        expect(find.byKey(const Key('quick_menu_version_label')), findsNothing);
      },
    );

    testWidgets(
      'non-Play Android build probes on AppLifecycleState.resumed (positive control for Play guard)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        isPlayStoreBuildRuntime = () => false;
        ProxyDiscoveryService.instance.isAndroidOverride = true;
        await SettingsService.instance.saveStreamProxyEnabled(true);
        final readInitProbeCalled = _wireEnsureBestServerProbe();
        await ProxyDiscoveryService.instance.initialize();
        expect(ProxyDiscoveryService.instance.isAutoDiscoveryEnabled, isTrue);
        expect(readInitProbeCalled(), isTrue);

        final readResumeProbeCalled = _wireEnsureBestServerProbe();
        await tester.pumpWidget(const WttApp());
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pump();
        expect(readResumeProbeCalled(), isTrue);
      },
    );

    testWidgets(
      'ProxyDiscoveryService.initialize() notifies VideoHero when Android defaults OFF on cold start',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        isPlayStoreBuildRuntime = () => false;
        ProxyDiscoveryService.instance.isAndroidOverride = true;
        _wireEnsureBestServerProbe();

        // Mount VideoHero BEFORE initialize() finishes, matching main() cold start.
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: VideoHero())),
        );
        await tester.pump();
        expect(find.text('Streaming Server Required'), findsOneWidget);

        await ProxyDiscoveryService.instance.initialize();
        await tester.pump();
        expect(ProxyDiscoveryService.instance.isAutoDiscoveryEnabled, isFalse);
        expect(find.text('Streaming Server Required'), findsNothing);
        expect(find.text('Streaming Proxy Disabled'), findsNothing);
      },
    );
  });
}
