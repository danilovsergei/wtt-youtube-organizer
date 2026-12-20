import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:flutter_app/services/log_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/video/ytdlp/remote_streaming_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Seamless Home LAN <-> Local Phone Server Switching', () {
    late String tempSettingsPath;

    setUp(() {
      tempSettingsPath =
          '/tmp/wtt_seamless_test_${DateTime.now().microsecondsSinceEpoch}.json';
      SettingsService.instance.customSettingsPath = tempSettingsPath;
      ProxyDiscoveryService.instance.resetForTest();
      ProxyDiscoveryService.instance.localIpsProvider =
          () async => {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};
      LogService.instance.resetForTesting();
    });

    tearDown(() {
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.customSettingsPath = null;
      final f = File(tempSettingsPath);
      if (f.existsSync()) f.deleteSync();
      LogService.instance.resetForTesting();
    });

    test('Mobile network + companion installed skips mDNS/UDP and auto-starts local server via binding', () async {
      final discovery = ProxyDiscoveryService.instance;
      var discoverCalled = false;
      var bindStartCalls = 0;
      var healthChecks = 0;
      final seenStatuses = <StreamingServerAvailability>[];

      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.lanDiscoverOverride = () async {
        discoverCalled = true;
        return false;
      };
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async {
        bindStartCalls++;
        return 'BOUND';
      };
      discovery.localhostHealthChecker = () async {
        healthChecks++;
        // First initial probe false (stopped), then poll after binding succeeds on 2nd check
        return healthChecks >= 3;
      };
      discovery.localStartPollInterval = const Duration(milliseconds: 10);
      discovery.localStartTimeout = const Duration(seconds: 2);

      discovery.addListener(() {
        seenStatuses.add(discovery.availability);
      });

      final status = await discovery.ensureBestServer();

      expect(discoverCalled, isFalse);
      expect(bindStartCalls, equals(1));
      expect(status, equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.isLocalhostActive, isTrue);
      expect(discovery.hasActiveStreamingServer, isTrue);
      expect(discovery.isLocalServerBound, isTrue);
      expect(seenStatuses, contains(StreamingServerAvailability.startingLocalhost));
      expect(seenStatuses.last, equals(StreamingServerAvailability.connectedLocalhost));
    });

    test('Returning to Home Wi-Fi switches to connectedLan and stops bound local server', () async {
      final discovery = ProxyDiscoveryService.instance;
      var stopCalls = 0;
      var localRunning = true;

      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.lanDiscoverOverride = () async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      discovery.bindLocalServerStopper = () async {
        stopCalls++;
        localRunning = false;
      };
      var booted = false;
      discovery.localhostHealthChecker = () async {
        if (!booted) {
          booted = true;
          return false;
        }
        return localRunning;
      };
      discovery.localStartPollInterval = const Duration(milliseconds: 10);

      expect(await discovery.ensureBestServer(), equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.isLocalServerBound, isTrue);

      // User returns home -> Wi-Fi connected and LAN proxy responds
      discovery.networkTypeProvider = () async => 'wifi';
      discovery.lanDiscoverOverride = () async {
        discovery.setServerForTest(host: '192.168.31.49', port: 8080, verified: true);
        return true;
      };
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async {
        return discovery.serverHost == '192.168.31.49';
      };

      final switched = await discovery.ensureBestServer();

      expect(switched, equals(StreamingServerAvailability.connectedLan));
      expect(stopCalls, equals(1));
      expect(discovery.isLocalServerBound, isFalse);
      expect(discovery.isVerifiedOnLAN, isTrue);
      expect(discovery.isLocalhostActive, isFalse);
    });

    test('App lifecycle detached stops bound server immediately; paused stops after grace unless resumed', () async {
      final discovery = ProxyDiscoveryService.instance;
      var stopCalls = 0;

      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      discovery.bindLocalServerStopper = () async {
        stopCalls++;
      };
      var calls = 0;
      discovery.localhostHealthChecker = () async => (++calls >= 2);
      discovery.localStartPollInterval = const Duration(milliseconds: 10);
      discovery.backgroundStopGraceDuration = const Duration(milliseconds: 50);

      await discovery.ensureBestServer();
      expect(discovery.isLocalServerBound, isTrue);

      // Detached stops bound server right away
      discovery.onAppLifecycleStateChanged(AppLifecycleState.detached);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stopCalls, equals(1));
      expect(discovery.isLocalServerBound, isFalse);

      // Resuming re-starts bound server; test pause -> resume cancels grace stop, then pause -> expiry stops
      calls = 0;
      discovery.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(discovery.isLocalServerBound, isTrue);

      discovery.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      discovery.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(stopCalls, equals(1)); // cancelled by resume

      discovery.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(stopCalls, equals(2));
      expect(discovery.isLocalServerBound, isFalse);
    });

    test('Away from Home LAN + companion NOT installed exposes GitHub Releases URL and no dead LAN APK URL', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.localhostHealthChecker = () async => false;
      discovery.serverInstalledChecker = () async => false;

      final status = await discovery.ensureBestServer();

      expect(status, equals(StreamingServerAvailability.notInstalled));
      expect(discovery.hasActiveStreamingServer, isFalse);
      expect(discovery.getProxyServerApkDownloadUrl(), isNull);
      expect(discovery.getServerInstallGuideUrl(), equals(AppUpdateService.releasesPageUrl));
      expect(discovery.getServerDownloadUrl(), equals(AppUpdateService.releasesPageUrl));

      // When back on Home LAN (non-Play Store build), direct proxy wtt-server.apk URL is available
      discovery.setServerForTest(host: '192.168.31.49', port: 8080, verified: true);
      discovery.setAvailabilityForTest(StreamingServerAvailability.connectedLan);
      if (!AppUpdateService.isPlayStoreBuild) {
        expect(
          discovery.getProxyServerApkDownloadUrl(),
          equals('http://192.168.31.49:8080/download/wtt-server.apk'),
        );
      }
    });

    test('RemoteStreamingService auto-starts local server on cellular and resolves via 127.0.0.1:8080', () async {
      Uri? requestedUri;
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      var probes = 0;
      discovery.localhostHealthChecker = () async => (++probes >= 2);
      discovery.localStartPollInterval = const Duration(milliseconds: 10);
      discovery.customHttpClient = MockClient((req) async {
        requestedUri = req.url;
        return http.Response(
          jsonEncode({
            'videoStreams': [
              {'height': 1080, 'url': 'http://127.0.0.1:8080/stream/abc?itag=312'},
            ],
            'audioUrl': 'http://127.0.0.1:8080/stream/abc?itag=234',
            'httpHeaders': {'User-Agent': 'WTT-Test'},
            'isLive': false,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final remoteService = RemoteStreamingService(discoveryService: discovery);
      final meta = await remoteService.getVideoStreamMetadataForMatch('vid123', startSq: 42);

      expect(requestedUri?.toString(), equals('http://127.0.0.1:8080/api/resolve/vid123?start_sq=42'));
      expect(meta.videoStreams, hasLength(1));
      expect(meta.videoStreams.first.height, equals(1080));
    });

    test('RemoteStreamingService throws StreamingServerUnavailableException when companion not installed', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride = ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.localhostHealthChecker = () async => false;
      discovery.serverInstalledChecker = () async => false;

      final remoteService = RemoteStreamingService(discoveryService: discovery);

      await expectLater(
        () => remoteService.getVideoStreamMetadataForMatch('vid_missing'),
        throwsA(isA<StreamingServerUnavailableException>()),
      );
    });

    test('verifyOnHomeNetwork preserves connectedLocalhost/installedNotRunning and clears stale connectedLan when dropping off LAN', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;

      // Active localhost must never be overwritten to notInstalled on failed LAN probe
      discovery.setAvailabilityForTest(StreamingServerAvailability.connectedLocalhost);
      expect(await discovery.verifyOnHomeNetwork(), isFalse);
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.isLocalhostActive, isTrue);

      // installedNotRunning must also remain intact
      discovery.setAvailabilityForTest(StreamingServerAvailability.installedNotRunning);
      expect(await discovery.verifyOnHomeNetwork(), isFalse);
      expect(discovery.availability, equals(StreamingServerAvailability.installedNotRunning));

      // Dropping off LAN clears stale connectedLan and hasActiveStreamingServer
      discovery.setServerForTest(host: '192.168.31.49', port: 8080, verified: true);
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLan));
      expect(await discovery.verifyOnHomeNetwork(), isFalse);
      expect(discovery.isVerifiedOnLAN, isFalse);
      expect(discovery.hasActiveStreamingServer, isFalse);
    });

    test('ensureBestServer upgrades passive allowAutoStartLocal=false caller when concurrent auto-start caller arrives', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        return true;
      };
      var bindCalls = 0;
      discovery.bindLocalServerStarter = () async {
        bindCalls++;
        return 'BOUND';
      };
      var running = false;
      discovery.localhostHealthChecker = () async {
        if (bindCalls > 0) {
          running = true;
        }
        return running;
      };
      discovery.localStartPollInterval = const Duration(milliseconds: 10);

      final passiveFuture = discovery.ensureBestServer(allowAutoStartLocal: false);
      final activeFuture = discovery.ensureBestServer(allowAutoStartLocal: true);

      final results = await Future.wait([passiveFuture, activeFuture]);
      expect(results[0], equals(StreamingServerAvailability.installedNotRunning));
      expect(results[1], equals(StreamingServerAvailability.connectedLocalhost));
      expect(bindCalls, equals(1));
    });

    test('onNetworkChanged skips background auto-start while paused and starts on resumed', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async => true;
      var bindCalls = 0;
      discovery.bindLocalServerStarter = () async {
        bindCalls++;
        return 'BOUND';
      };
      discovery.localhostHealthChecker = () async => bindCalls > 0;
      discovery.localStartPollInterval = const Duration(milliseconds: 10);

      discovery.onAppLifecycleStateChanged(AppLifecycleState.paused);
      discovery.onNetworkChanged('cellular');
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(bindCalls, equals(0));

      discovery.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(bindCalls, equals(1));
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLocalhost));
    });

    test('SECURITY_ERROR and start timeout reset bound state cleanly to installedNotRunning', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.localhostHealthChecker = () async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'SECURITY_ERROR';

      expect(
        await discovery.ensureBestServer(),
        equals(StreamingServerAvailability.installedNotRunning),
      );
      expect(discovery.isLocalServerBound, isFalse);

      var stopCalls = 0;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      discovery.bindLocalServerStopper = () async {
        stopCalls++;
      };
      discovery.localStartPollInterval = const Duration(milliseconds: 10);
      discovery.localStartTimeout = const Duration(milliseconds: 35);

      expect(
        await discovery.ensureBestServer(),
        equals(StreamingServerAvailability.installedNotRunning),
      );
      expect(stopCalls, equals(1));
      expect(discovery.isLocalServerBound, isFalse);
    });

    test('setCustomServer connecting to remote LAN proxy sets connectedLan and stops bound local server', () async {
      final discovery = ProxyDiscoveryService.instance;
      var stopCalls = 0;
      discovery.isAndroidOverride = true;
      discovery.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};
      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      discovery.bindLocalServerStopper = () async {
        stopCalls++;
      };
      var probes = 0;
      discovery.localhostHealthChecker = () async => (++probes >= 2);
      discovery.localStartPollInterval = const Duration(milliseconds: 10);

      expect(await discovery.ensureBestServer(), equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.isLocalServerBound, isTrue);

      discovery.customHttpClient = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'service': 'wtt-stream-proxy',
            'instance_id': 'lan-1',
            'hostname': 'gentoo',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final ok = await discovery.setCustomServer('192.168.31.49', 8080);
      expect(ok, isTrue);
      expect(stopCalls, equals(1));
      expect(discovery.isLocalServerBound, isFalse);
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLan));
      expect(discovery.isVerifiedOnLAN, isTrue);
    });

    test('setCustomServer(127.0.0.1) does not overwrite cached LAN host or cause ensureBestServer to kill bound local server', () async {
      final discovery = ProxyDiscoveryService.instance;
      var stopCalls = 0;
      discovery.isAndroidOverride = true;
      discovery.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};
      discovery.setServerForTest(host: '192.168.31.49', port: 8080, verified: true);
      discovery.customHttpClient = MockClient((req) async {
        return http.Response(
          jsonEncode({'service': 'wtt-stream-proxy', 'instance_id': 'phone-1', 'hostname': 'pixel9'}),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final localOk = await discovery.setCustomServer('127.0.0.1', 8080);
      expect(localOk, isTrue);
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLocalhost));
      expect(discovery.serverHost, equals('192.168.31.49'));

      discovery.networkTypeProvider = () async => 'cellular';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async => 'BOUND';
      discovery.bindLocalServerStopper = () async {
        stopCalls++;
      };
      var probes = 0;
      discovery.localhostHealthChecker = () async => (++probes >= 2);
      discovery.localStartPollInterval = const Duration(milliseconds: 10);

      // Ensure subsequent cellular ensureBestServer keeps localhost cleanly instead of treating 127.0.0.1 as LAN
      final status = await discovery.ensureBestServer();
      expect(status, equals(StreamingServerAvailability.connectedLocalhost));
      expect(stopCalls, equals(0));
    });

    test('ensureBestServer aborts binding when app pauses mid-discovery before local server starts', () async {
      final discovery = ProxyDiscoveryService.instance;
      var bindCalls = 0;
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'wifi';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.lanDiscoverOverride = () async {
        // User backgrounds the player while mDNS/UDP is still searching
        discovery.onAppLifecycleStateChanged(AppLifecycleState.paused);
        return false;
      };
      discovery.localhostHealthChecker = () async => false;
      discovery.serverInstalledChecker = () async => true;
      discovery.bindLocalServerStarter = () async {
        bindCalls++;
        return 'BOUND';
      };

      final status = await discovery.ensureBestServer();
      expect(status, equals(StreamingServerAvailability.installedNotRunning));
      expect(bindCalls, equals(0));
      expect(discovery.isLocalServerBound, isFalse);
    });

    test('Uninitialized/reset state is not stuck in checking and transitions through checking when probing', () async {
      final discovery = ProxyDiscoveryService.instance;
      expect(discovery.isCheckingServer, isFalse);
      expect(discovery.availability, equals(StreamingServerAvailability.notInstalled));

      final seenStatuses = <StreamingServerAvailability>[];
      discovery.isAndroidOverride = true;
      discovery.networkTypeProvider = () async => 'wifi';
      discovery.lanHealthCheckerOverride =
          ({Duration timeout = const Duration(milliseconds: 400)}) async => false;
      discovery.lanDiscoverOverride = () async => false;
      discovery.localhostHealthChecker = () async => false;
      discovery.serverInstalledChecker = () async => false;
      discovery.addListener(() {
        seenStatuses.add(discovery.availability);
      });

      final status = await discovery.ensureBestServer();
      expect(status, equals(StreamingServerAvailability.notInstalled));
      expect(seenStatuses, contains(StreamingServerAvailability.checking));
      expect(seenStatuses.last, equals(StreamingServerAvailability.notInstalled));
      expect(discovery.isCheckingServer, isFalse);
    });
  });
}
