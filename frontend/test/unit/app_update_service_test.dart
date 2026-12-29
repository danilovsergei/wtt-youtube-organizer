import 'dart:convert';
import 'dart:io';

import 'package:flutter_app/services/app_update_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('AppUpdateService Unit Tests', () {
    tearDown(() {
      AppUpdateService.instance.isFlatpakOverride = null;
      AppUpdateService.instance.deviceUpdateTargetOverride = null;
      AppUpdateService.instance.customHttpClient = null;
      ProxyDiscoveryService.instance.resetForTest();
    });

    test(
      'parses GitHub Releases with both player and companion server packages',
      () async {
        final service = AppUpdateService.instance;
        service.isFlatpakOverride = false;
        final client = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'tag_name': 'v2.5.0',
              'published_at': '2026-12-29T00:00:00Z',
              'assets': [
                {
                  'name': 'wtt-organizer-release.apk',
                  'size': 52428800,
                  'browser_download_url':
                      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v2.5.0/wtt-organizer-release.apk',
                },
                {
                  'name': 'wtt-server.apk',
                  'size': 31457280,
                  'browser_download_url':
                      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v2.5.0/wtt-server.apk',
                },
                {
                  'name': 'wtt.flatpak',
                  'browser_download_url':
                      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v2.5.0/wtt.flatpak',
                },
              ],
            }),
            200,
          );
        });

        final result = await service.checkForUpdates(
          client: client,
          includeLocalProxy: false,
        );
        expect(result.packages, hasLength(2));
        expect(
          result.flatpakDownloadUrl,
          equals(
            'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v2.5.0/wtt.flatpak',
          ),
        );

        final player = result.packages[0];
        expect(player.spec.id, equals('player'));
        expect(player.hasUpdate, isTrue);
        expect(player.source, equals(AppUpdaterService.sourceGithub));
        expect(player.apkName, equals('wtt-organizer-release.apk'));

        final server = result.packages[1];
        expect(server.spec.id, equals('server'));
        expect(server.apkName, equals('wtt-server.apk'));
        expect(server.hasUpdate, isTrue);
      },
    );

    test(
      'checks GitHub and LAN proxy in parallel, attaching target=tv and abi, and selects newer proxy build',
      () async {
        final service = AppUpdateService.instance;
        service.isFlatpakOverride = false;
        service.deviceUpdateTargetOverride = {'isTv': true, 'abi': 'arm64-v8a'};

        final requestedUris = <Uri>[];
        final nowEpoch = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
        final client = MockClient((request) async {
          requestedUris.add(request.url);
          if (request.url.host == 'api.github.com') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v1.0.0',
                'published_at': DateTime.fromMillisecondsSinceEpoch(
                  (nowEpoch - 1000) * 1000,
                  isUtc: true,
                ).toIso8601String(),
                'assets': [
                  {
                    'name': 'wtt-organizer-release.apk',
                    'browser_download_url':
                        'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.0.0/wtt-organizer-release.apk',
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
              'git_commit': 'deadbeef',
              'download_url':
                  'http://192.168.31.49:8080/download/wtt-organizer-release.apk',
              'server_download_url':
                  'http://192.168.31.49:8080/download/wtt-server.apk',
              'server_build_number': '${nowEpoch + 3600}',
            }),
            200,
          );
        });

        final result = await service.checkForUpdates(
          client: client,
          proxyBaseUrl: 'http://192.168.31.49:8080',
        );
        final ghUri = requestedUris.singleWhere(
          (u) => u.host == 'api.github.com',
        );
        expect(ghUri.queryParameters, isEmpty);

        final proxyUri = requestedUris.singleWhere(
          (u) => u.host == '192.168.31.49',
        );
        expect(proxyUri.path, equals('/api/updates/latest'));
        expect(proxyUri.queryParameters['target'], equals('tv'));
        expect(proxyUri.queryParameters['abi'], equals('arm64-v8a'));

        expect(result.primaryPackage.hasUpdate, isTrue);
        expect(
          result.primaryPackage.source,
          equals(AppUpdaterService.sourceLocal),
        );
        expect(
          result.primaryPackage.downloadUrl,
          equals(
            'http://192.168.31.49:8080/download/wtt-organizer-release.apk',
          ),
        );
      },
    );

    test(
      'buildFlatpakInstallCommand uses default latest release URL and safely quotes explicit URL',
      () {
        final service = AppUpdateService.instance;
        final defaultCmd = service.buildFlatpakInstallCommand();
        expect(
          defaultCmd,
          contains(AppUpdateService.defaultFlatpakDownloadUrl),
        );
        expect(defaultCmd, contains('flatpak install --user -y --reinstall'));

        final quotedCmd = service.buildFlatpakInstallCommand(
          downloadUrl: "https://example.com/it's.flatpak",
        );
        expect(quotedCmd, contains("it'\\''s.flatpak"));
      },
    );

    test(
      'isFlatpak respects isFlatpakOverride and hides companion package spec on Flatpak',
      () {
        AppUpdateService.instance.isFlatpakOverride = true;
        expect(AppUpdateService.instance.isFlatpak, isTrue);
        expect(AppUpdateService.instance.buildPackageSpecs(), hasLength(1));

        AppUpdateService.instance.isFlatpakOverride = false;
        expect(AppUpdateService.instance.isFlatpak, isFalse);
        expect(AppUpdateService.instance.buildPackageSpecs(), hasLength(2));
      },
    );

    test(
      'selectGithubAsset selects TV, 32-bit, arm64 pixel9, and default universal APKs while excluding play/debug/server',
      () {
        final spec = AppUpdateService.instance.buildPackageSpecs().firstWhere(
          (p) => p.id == 'player',
        );
        expect(
          spec.isPlayStoreRedirectOnly,
          equals(AppUpdateService.isPlayStoreBuild),
        );
        final assets = [
          const GithubReleaseAsset(
            name: 'wtt-organizer-debug.apk',
            downloadUrl: 'https://example.com/debug.apk',
          ),
          const GithubReleaseAsset(
            name: 'wtt-organizer-pixel9.apk',
            downloadUrl: 'https://example.com/pixel9.apk',
          ),
          const GithubReleaseAsset(
            name: 'wtt-organizer-play.apk',
            downloadUrl: 'https://example.com/play.apk',
          ),
          const GithubReleaseAsset(
            name: 'wtt-organizer-release.apk',
            downloadUrl: 'https://example.com/release.apk',
          ),
          const GithubReleaseAsset(
            name: 'wtt-organizer-tv.apk',
            downloadUrl: 'https://example.com/tv.apk',
          ),
          const GithubReleaseAsset(
            name: 'wtt-server.apk',
            downloadUrl: 'https://example.com/server.apk',
          ),
        ];

        expect(
          spec
              .selectGithubAsset(
                assets,
                const UpdateDeviceTarget(isTv: true, abi: 'arm64-v8a'),
              )
              ?.name,
          equals('wtt-organizer-tv.apk'),
        );
        expect(
          spec
              .selectGithubAsset(
                assets.where((a) => a.name != 'wtt-organizer-tv.apk').toList(),
                const UpdateDeviceTarget(isTv: true, abi: 'arm64-v8a'),
              )
              ?.name,
          equals('wtt-organizer-release.apk'),
        );
        expect(
          spec
              .selectGithubAsset(
                assets,
                const UpdateDeviceTarget(isTv: false, abi: 'armeabi-v7a'),
              )
              ?.name,
          equals('wtt-organizer-release.apk'),
        );
        expect(
          spec
              .selectGithubAsset(
                assets,
                const UpdateDeviceTarget(isTv: false, abi: 'arm64-v8a'),
              )
              ?.name,
          equals('wtt-organizer-pixel9.apk'),
        );
        expect(
          spec.selectGithubAsset(assets, const UpdateDeviceTarget())?.name,
          equals('wtt-organizer-release.apk'),
        );
      },
    );

    test(
      'downloadAndInstallUpdate validates against trusted LAN proxy host and rejects mismatched/untrusted URLs',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'wtt_update_dl_test_',
        );
        SettingsService.instance.customSettingsPath =
            '${tempDir.path}/settings.json';
        addTearDown(() {
          SettingsService.instance.customSettingsPath = null;
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        ProxyDiscoveryService.instance.setServerForTest(
          host: '192.168.31.49',
          port: 8080,
          verified: true,
        );
        await expectLater(
          AppUpdateService.instance.downloadAndInstallUpdate(
            'http://evil.example.com/download/wtt-server.apk',
            onProgress: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
        final payload = utf8.encode('FAKE_APK');
        final client = MockClient(
          (request) async => http.Response.bytes(
            payload,
            200,
            headers: {'content-length': '${payload.length}'},
          ),
        );
        final progress = <double>[];
        await expectLater(
          AppUpdateService.instance.downloadAndInstallUpdate(
            'http://192.168.31.49:8080/download/wtt-server.apk',
            targetApkName: 'wtt-server.apk',
            client: client,
            onProgress: (p, _) => progress.add(p),
          ),
          completes,
        );
        expect(progress.last, equals(1.0));
        expect(
          File('${tempDir.path}/updates/wtt-server.apk').readAsStringSync(),
          equals('FAKE_APK'),
        );
      },
    );
  });

  group('ProxyDiscoveryService.discoverLanProxyBaseUrl', () {
    tearDown(() {
      ProxyDiscoveryService.instance.resetForTest();
    });

    test(
      'probes cached /health passively without mutating service state',
      () async {
        final proxy = ProxyDiscoveryService.instance;
        proxy.setServerForTest(
          host: '192.168.31.49',
          port: 8080,
          verified: false,
        );
        proxy.setAutoDiscoveryEnabled(false);
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        var healthRequests = 0;
        proxy.customHttpClient = MockClient((request) async {
          if (request.url.toString() == 'http://192.168.31.49:8080/health') {
            healthRequests++;
            return http.Response(
              jsonEncode({'service': 'wtt-stream-proxy'}),
              200,
            );
          }
          return http.Response('not found', 404);
        });

        final healthUrl = await proxy.discoverLanProxyBaseUrl();
        expect(healthRequests, equals(1));
        expect(healthUrl, equals('http://192.168.31.49:8080'));
        expect(proxy.isAutoDiscoveryEnabled, isFalse);
        expect(proxy.isVerifiedOnLAN, isFalse);
        expect(
          proxy.availability,
          equals(StreamingServerAvailability.notInstalled),
        );
      },
    );

    test('skips /health and UDP discovery on cellular transport', () async {
      final proxy = ProxyDiscoveryService.instance;
      proxy.setServerForTest(
        host: '192.168.31.49',
        port: 8080,
        verified: false,
      );
      proxy.networkTypeProvider = () async => 'cellular';
      var healthRequests = 0;
      proxy.customHttpClient = MockClient((request) async {
        healthRequests++;
        return http.Response('ok', 200);
      });

      final cellularResult = await proxy.discoverLanProxyBaseUrl(
        forceProbe: true,
      );
      expect(cellularResult, isNull);
      expect(healthRequests, equals(0));
    });

    test('forceProbe bypasses _isVerifiedOnLAN short-circuit', () async {
      final proxy = ProxyDiscoveryService.instance;
      proxy.setServerForTest(
        host: '192.168.31.49',
        port: 8080,
        verified: true,
      );
      proxy.networkTypeProvider = () async => 'wifi';
      proxy.localIpsProvider = () async => {'127.0.0.1'};
      var healthRequests = 0;
      proxy.customHttpClient = MockClient((request) async {
        healthRequests++;
        return http.Response('down', 503);
      });
      proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
      proxy.udpDiscoveryPortOverride = 18999;

      final forcedMiss = await proxy.discoverLanProxyBaseUrl(
        forceProbe: true,
        timeout: const Duration(milliseconds: 120),
      );
      expect(healthRequests, equals(1));
      expect(forcedMiss, isNull);
    });

    test(
      'returns desktop UDP responder passively without mutating serverHost/LAN state',
      () async {
        final responder = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(responder.close);
        responder.listen((event) {
          if (event != RawSocketEvent.read) return;
          final dg = responder.receive();
          if (dg == null) return;
          if (utf8.decode(dg.data) == 'WTT_PROXY_DISCOVERY_PING') {
            responder.send(
              utf8.encode(
                jsonEncode({
                  'service': 'wtt-stream-proxy',
                  'http_port': 8080,
                  'platform': 'linux',
                  'has_updates': true,
                  'host_override': '192.168.31.49',
                }),
              ),
              dg.address,
              dg.port,
            );
          }
        });

        final proxy = ProxyDiscoveryService.instance;
        proxy.setAutoDiscoveryEnabled(false);
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
        proxy.udpDiscoveryPortOverride = responder.port;

        final udpUrl = await proxy.discoverLanProxyBaseUrl(
          timeout: const Duration(milliseconds: 500),
        );
        expect(udpUrl, equals('http://192.168.31.49:8080'));
        expect(proxy.isAutoDiscoveryEnabled, isFalse);
        expect(proxy.isVerifiedOnLAN, isFalse);
        expect(
          proxy.availability,
          equals(StreamingServerAvailability.notInstalled),
        );
        expect(proxy.serverHost, isNull);
      },
    );

    test(
      'ignores Android companion servers without APK updates on /health and UDP',
      () async {
        final responder = await RawDatagramSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(responder.close);
        responder.listen((event) {
          if (event != RawSocketEvent.read) return;
          final dg = responder.receive();
          if (dg == null) return;
          if (utf8.decode(dg.data) == 'WTT_PROXY_DISCOVERY_PING') {
            responder.send(
              utf8.encode(
                jsonEncode({
                  'service': 'wtt-stream-proxy',
                  'http_port': 8080,
                  'platform': 'android',
                  'has_updates': false,
                  'host_override': '192.168.31.88',
                }),
              ),
              dg.address,
              dg.port,
            );
          }
        });

        final proxy = ProxyDiscoveryService.instance;
        proxy.setServerForTest(
          host: '192.168.31.88',
          port: 8080,
          verified: false,
        );
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
        proxy.udpDiscoveryPortOverride = responder.port;
        var healthRequests = 0;
        proxy.customHttpClient = MockClient((request) async {
          healthRequests++;
          return http.Response(
            jsonEncode({
              'service': 'wtt-stream-proxy',
              'platform': 'android',
              'has_updates': false,
            }),
            200,
          );
        });

        final result = await proxy.discoverLanProxyBaseUrl(
          timeout: const Duration(milliseconds: 300),
        );
        expect(healthRequests, equals(1));
        expect(result, isNull);

        proxy.resetForTest();
        proxy.setServerForTest(
          host: '192.168.31.88',
          port: 8080,
          verified: true,
          hostsUpdates: false,
        );
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
        proxy.udpDiscoveryPortOverride = responder.port;
        final verifiedCompanionResult = await proxy.discoverLanProxyBaseUrl(
          timeout: const Duration(milliseconds: 300),
        );
        expect(verifiedCompanionResult, isNull);
      },
    );

    test(
      'verifyOnHomeNetwork and setCustomServer update _serverHostsUpdates from /health',
      () async {
        final proxy = ProxyDiscoveryService.instance;
        final tempDir = Directory.systemTemp.createTempSync(
          'wtt_proxy_health_test_',
        );
        SettingsService.instance.customSettingsPath =
            '${tempDir.path}/settings.json';
        addTearDown(() {
          SettingsService.instance.customSettingsPath = null;
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        proxy.setServerForTest(
          host: '192.168.31.88',
          port: 8080,
          verified: false,
        );
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
        proxy.udpDiscoveryPortOverride = 18998;
        proxy.customHttpClient = MockClient((request) async {
          if (request.url.host == '192.168.31.88') {
            return http.Response(
              jsonEncode({
                'service': 'wtt-stream-proxy',
                'platform': 'android',
                'has_updates': false,
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'service': 'wtt-stream-proxy',
              'platform': 'linux',
              'has_updates': true,
            }),
            200,
          );
        });

        expect(await proxy.verifyOnHomeNetwork(), isTrue);
        expect(proxy.isVerifiedOnLAN, isTrue);
        expect(
          await proxy.discoverLanProxyBaseUrl(
            timeout: const Duration(milliseconds: 100),
          ),
          isNull,
        );

        expect(await proxy.setCustomServer('192.168.31.49', 8080), isTrue);
        expect(
          await proxy.discoverLanProxyBaseUrl(),
          equals('http://192.168.31.49:8080'),
        );

        expect(await proxy.setCustomServer('192.168.31.88', 8080), isTrue);
        expect(
          await proxy.discoverLanProxyBaseUrl(
            timeout: const Duration(milliseconds: 100),
          ),
          isNull,
        );
      },
    );

    test(
      'legacy UDP responder omitting has_updates is accepted for desktop and rejected for android',
      () async {
        Future<RawDatagramSocket> startResponder(Map<String, Object?> body) async {
          final socket = await RawDatagramSocket.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          addTearDown(socket.close);
          socket.listen((event) {
            if (event != RawSocketEvent.read) return;
            final dg = socket.receive();
            if (dg == null) return;
            if (utf8.decode(dg.data) == 'WTT_PROXY_DISCOVERY_PING') {
              socket.send(
                utf8.encode(jsonEncode(body)),
                dg.address,
                dg.port,
              );
            }
          });
          return socket;
        }

        final desktopSocket = await startResponder({
          'service': 'wtt-stream-proxy',
          'http_port': 8080,
          'host_override': '192.168.31.49',
        });
        final androidSocket = await startResponder({
          'service': 'wtt-stream-proxy',
          'http_port': 8080,
          'platform': 'android',
          'host_override': '192.168.31.88',
        });

        final proxy = ProxyDiscoveryService.instance;
        proxy.networkTypeProvider = () async => 'wifi';
        proxy.localIpsProvider = () async => {'127.0.0.1'};
        proxy.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;

        proxy.udpDiscoveryPortOverride = desktopSocket.port;
        expect(
          await proxy.discoverLanProxyBaseUrl(
            timeout: const Duration(milliseconds: 300),
          ),
          equals('http://192.168.31.49:8080'),
        );

        proxy.udpDiscoveryPortOverride = androidSocket.port;
        expect(
          await proxy.discoverLanProxyBaseUrl(
            timeout: const Duration(milliseconds: 300),
          ),
          isNull,
        );
      },
    );

    test(
      'downloadAndInstallUpdate brackets IPv6 trusted proxy hosts',
      () async {
        final tempDir = Directory.systemTemp.createTempSync(
          'wtt_update_ipv6_test_',
        );
        SettingsService.instance.customSettingsPath =
            '${tempDir.path}/settings.json';
        addTearDown(() {
          SettingsService.instance.customSettingsPath = null;
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        ProxyDiscoveryService.instance.setServerForTest(
          host: 'fd00::1',
          port: 8080,
          verified: true,
        );
        final payload = utf8.encode('FAKE_IPV6_APK');
        final client = MockClient(
          (request) async => http.Response.bytes(
            payload,
            200,
            headers: {'content-length': '${payload.length}'},
          ),
        );
        await expectLater(
          AppUpdateService.instance.downloadAndInstallUpdate(
            'http://[fd00::1]:8080/download/wtt-server.apk',
            targetApkName: 'wtt-server.apk',
            client: client,
            onProgress: (_, _) {},
          ),
          completes,
        );
        expect(
          File('${tempDir.path}/updates/wtt-server.apk').readAsStringSync(),
          equals('FAKE_IPV6_APK'),
        );
      },
    );
  });
}
