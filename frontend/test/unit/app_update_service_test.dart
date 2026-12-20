import 'dart:convert';
import 'dart:io';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('AppUpdateService Unit Tests', () {
    test('parses official GitHub Releases payload and detects update', () {
      final githubJson = {
        'tag_name': 'v1.5.0',
        'body': 'New features and bug fixes',
        'published_at': '2026-12-10T12:00:00Z',
        'html_url': 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/tag/v1.5.0',
        'assets': [
          {
            'name': 'wtt-organizer-pixel9.apk',
            'browser_download_url': 'https://github.com/releases/download/v1.5.0/wtt-organizer-pixel9.apk',
          },
          {
            'name': 'wtt-server.apk',
            'browser_download_url': 'https://github.com/releases/download/v1.5.0/wtt-server.apk',
          },
        ],
      };

      final updateInfo = AppUpdateService.instance.parseUpdateResponse(
        githubJson,
        currentVersion: '1.0.0',
      );

      expect(updateInfo.hasUpdate, isTrue);
      expect(updateInfo.latestVersion, equals('1.5.0'));
      expect(updateInfo.currentVersion, equals('1.0.0'));
      expect(updateInfo.downloadUrl, equals('https://github.com/releases/download/v1.5.0/wtt-organizer-pixel9.apk'));
      expect(updateInfo.serverApkDownloadUrl, equals('https://github.com/releases/download/v1.5.0/wtt-server.apk'));
      expect(updateInfo.releaseNotes, equals('New features and bug fixes'));
    });

    test('detects when app is up-to-date', () {
      final githubJson = {
        'tag_name': 'v1.0.0',
        'assets': [],
      };

      final updateInfo = AppUpdateService.instance.parseUpdateResponse(
        githubJson,
        currentVersion: '1.0.0',
      );

      expect(updateInfo.hasUpdate, isFalse);
      expect(updateInfo.latestVersion, equals('1.0.0'));
    });

    test('parses custom workflow / build artifacts feed for internal builds', () {
      final customBuildJson = {
        'version': 'build-482',
        'download_url': 'https://internal-server.local/artifacts/wtt-organizer-482.apk',
        'server_download_url': 'https://internal-server.local/artifacts/wtt-server-482.apk',
        'notes': 'Continuous integration internal test build',
      };

      final updateInfo = AppUpdateService.instance.parseUpdateResponse(
        customBuildJson,
        currentVersion: '1.0.0',
      );

      expect(updateInfo.hasUpdate, isTrue);
      expect(updateInfo.latestVersion, equals('build-482'));
      expect(updateInfo.downloadUrl, equals('https://internal-server.local/artifacts/wtt-organizer-482.apk'));
      expect(updateInfo.serverApkDownloadUrl, equals('https://internal-server.local/artifacts/wtt-server-482.apk'));
      expect(updateInfo.releaseNotes, equals('Continuous integration internal test build'));
    });

    test('checkForUpdates queries endpoint with mock client', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.0.0',
            'assets': [
              {
                'name': 'wtt-organizer.apk',
                'browser_download_url': 'https://download.url/app.apk',
              }
            ],
          }),
          200,
        );
      });

      final update = await AppUpdateService.instance.checkForUpdates(
        client: mockClient,
        customUrl: 'https://test-updates.local/latest',
      );

      expect(update.hasUpdate, isTrue);
      expect(update.latestVersion, equals('2.0.0'));
      expect(update.downloadUrl, equals('https://download.url/app.apk'));
    });

    test('persists custom update track URL in settings', () async {
      final settings = SettingsService.instance;
      settings.customSettingsPath = '/tmp/test_update_track_${DateTime.now().millisecondsSinceEpoch}.json';

      // 1. Initial default URL
      expect(await settings.loadUpdateTrackUrl(), equals(AppUpdateService.defaultReleaseUrl));
      expect(settings.getSynchronousUpdateTrackUrl(), equals(AppUpdateService.defaultReleaseUrl));

      // 2. Save custom workstation URL
      const customUrl = 'http://192.168.31.49:8080/api/updates/latest';
      await settings.saveUpdateTrackUrl(customUrl);

      // 3. Verify persisted in memory and on disk
      expect(await settings.loadUpdateTrackUrl(), equals(customUrl));
      expect(settings.getSynchronousUpdateTrackUrl(), equals(customUrl));
    });

    test('parses .flatpak asset URL from GitHub Releases payload', () {
      final githubJson = {
        'tag_name': 'v1.6.0',
        'body': 'Flatpak release bundle',
        'published_at': '2026-12-12T12:00:00Z',
        'html_url': 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/tag/v1.6.0',
        'assets': [
          {
            'name': 'wtt-organizer-pixel9.apk',
            'browser_download_url': 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.6.0/wtt-organizer-pixel9.apk',
          },
          {
            'name': 'wtt-server.apk',
            'browser_download_url': 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.6.0/wtt-server.apk',
          },
          {
            'name': 'wtt.flatpak',
            'browser_download_url': 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.6.0/wtt.flatpak',
          },
        ],
      };

      final updateInfo = AppUpdateService.instance.parseUpdateResponse(
        githubJson,
        currentVersion: '1.0.0',
      );

      expect(updateInfo.hasUpdate, isTrue);
      expect(updateInfo.latestVersion, equals('1.6.0'));
      expect(
        updateInfo.flatpakDownloadUrl,
        equals('https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.6.0/wtt.flatpak'),
      );
      expect(
        updateInfo.downloadUrl,
        equals('https://github.com/danilovsergei/wtt-youtube-organizer/releases/download/v1.6.0/wtt-organizer-pixel9.apk'),
      );
    });

    test('buildFlatpakInstallCommand uses default latest release URL and safely quotes explicit URL', () {
      expect(
        AppUpdateService.instance.buildFlatpakInstallCommand(),
        equals(
          r'''TMP_DIR=$(mktemp -d) && curl -fLo "$TMP_DIR/wtt.flatpak" 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest/download/wtt.flatpak' && flatpak install --user -y --reinstall "$TMP_DIR/wtt.flatpak" && rm -rf "$TMP_DIR"''',
        ),
      );

      expect(
        AppUpdateService.instance.buildFlatpakInstallCommand(
          downloadUrl: '   ',
        ),
        equals(
          r'''TMP_DIR=$(mktemp -d) && curl -fLo "$TMP_DIR/wtt.flatpak" 'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest/download/wtt.flatpak' && flatpak install --user -y --reinstall "$TMP_DIR/wtt.flatpak" && rm -rf "$TMP_DIR"''',
        ),
      );

      expect(
        AppUpdateService.instance.buildFlatpakInstallCommand(
          downloadUrl: 'https://example.com/v2/wtt.flatpak?token=abc&v=2',
        ),
        equals(
          r'''TMP_DIR=$(mktemp -d) && curl -fLo "$TMP_DIR/wtt.flatpak" 'https://example.com/v2/wtt.flatpak?token=abc&v=2' && flatpak install --user -y --reinstall "$TMP_DIR/wtt.flatpak" && rm -rf "$TMP_DIR"''',
        ),
      );
    });

    test('isFlatpak respects isFlatpakOverride', () {
      addTearDown(() {
        AppUpdateService.instance.isFlatpakOverride = null;
      });

      AppUpdateService.instance.isFlatpakOverride = true;
      expect(AppUpdateService.instance.isFlatpak, isTrue);

      AppUpdateService.instance.isFlatpakOverride = false;
      expect(AppUpdateService.instance.isFlatpak, isFalse);
    });

    test('buildUpdateCheckUri and checkForUpdates attach target=tv and abi for proxy feeds while skipping github.com', () async {
      addTearDown(() {
        AppUpdateService.instance.deviceUpdateTargetOverride = null;
      });

      final tvUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest',
        isTv: true,
        abi: 'armeabi-v7a',
      );
      expect(tvUri.queryParameters['target'], equals('tv'));
      expect(tvUri.queryParameters['abi'], equals('armeabi-v7a'));

      final phoneUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest',
        isTv: false,
        abi: 'arm64-v8a',
      );
      expect(phoneUri.queryParameters.containsKey('target'), isFalse);
      expect(phoneUri.queryParameters['abi'], equals('arm64-v8a'));

      final preservedUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest?target=tv',
        isTv: false,
        abi: 'armeabi-v7a',
      );
      expect(preservedUri.queryParameters['target'], equals('tv'));
      expect(preservedUri.queryParameters['abi'], equals('armeabi-v7a'));

      final preservedBothUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest?target=pixel9&abi=arm64-v8a',
        isTv: true,
        abi: 'armeabi-v7a',
      );
      expect(preservedBothUri.queryParameters['target'], equals('pixel9'));
      expect(preservedBothUri.queryParameters['abi'], equals('arm64-v8a'));

      final emptyAbiUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest',
        isTv: false,
        abi: '',
      );
      expect(emptyAbiUri.toString(), equals('http://192.168.31.49:8080/api/updates/latest'));

      final nullAbiUri = AppUpdateService.instance.buildUpdateCheckUri(
        'http://192.168.31.49:8080/api/updates/latest',
        isTv: false,
        abi: null,
      );
      expect(nullAbiUri.toString(), equals('http://192.168.31.49:8080/api/updates/latest'));

      final githubUri = AppUpdateService.instance.buildUpdateCheckUri(
        AppUpdateService.defaultReleaseUrl,
        isTv: true,
        abi: 'armeabi-v7a',
      );
      expect(githubUri.toString(), equals(AppUpdateService.defaultReleaseUrl));

      Uri? requestedUri;
      final mockClient = MockClient((request) async {
        requestedUri = request.url;
        return http.Response(jsonEncode({'version': '1.0.0+999', 'download_url': 'http://x/app.apk'}), 200);
      });

      AppUpdateService.instance.deviceUpdateTargetOverride = {
        'isTv': true,
        'abi': 'armeabi-v7a',
      };
      await AppUpdateService.instance.checkForUpdates(
        client: mockClient,
        customUrl: 'http://192.168.31.49:8080/api/updates/latest',
      );
      expect(requestedUri?.queryParameters['target'], equals('tv'));
      expect(requestedUri?.queryParameters['abi'], equals('armeabi-v7a'));
    });

    test('deduceLocalDevelopmentUrl derives URL from LAN proxy and ignores loopback on Android', () {
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '192.168.31.49', proxyPort: 8080),
        equals('http://192.168.31.49:8080/api/updates/latest'),
      );
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: ' 192.168.31.49 ', proxyPort: 0),
        equals('http://192.168.31.49:8080/api/updates/latest'),
      );
      expect(AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: null), isNull);
      expect(AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: ''), isNull);
      expect(AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '   '), isNull);

      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '127.0.0.1', proxyPort: 8080, isAndroid: true),
        isNull,
      );
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: 'localhost', proxyPort: 8080, isAndroid: true),
        isNull,
      );
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '::1', proxyPort: 8080, isAndroid: true),
        isNull,
      );
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '[::1]', proxyPort: 8080, isAndroid: true),
        isNull,
      );
      expect(
        AppUpdateService.deduceLocalDevelopmentUrl(proxyHost: '127.0.0.1', proxyPort: 8080, isAndroid: false),
        equals('http://127.0.0.1:8080/api/updates/latest'),
      );
      final ipv6Uri = AppUpdateService.deduceLocalDevelopmentUrl(
        proxyHost: '::1',
        proxyPort: 8080,
        isAndroid: false,
      );
      expect(ipv6Uri, equals('http://[::1]:8080/api/updates/latest'));
      expect(Uri.parse(ipv6Uri!).host, equals('::1'));
    });

    test('resolveInitialReleaseTrack and resolveInitialFeedUrl handle defaults, legacy migration, DHCP updates, and custom URLs', () {
      expect(
        AppUpdateService.resolveInitialReleaseTrack(
          savedTrack: null,
          savedUrl: AppUpdateService.defaultReleaseUrl,
        ),
        equals(UpdateReleaseTrack.github),
      );
      expect(
        AppUpdateService.resolveInitialReleaseTrack(
          savedTrack: null,
          savedUrl: 'http://192.168.31.49:8080/api/updates/latest',
        ),
        equals(UpdateReleaseTrack.localDevelopment),
      );
      expect(
        AppUpdateService.resolveInitialReleaseTrack(
          savedTrack: 'local',
          savedUrl: AppUpdateService.defaultReleaseUrl,
        ),
        equals(UpdateReleaseTrack.localDevelopment),
      );
      expect(
        AppUpdateService.resolveInitialReleaseTrack(
          savedTrack: 'github',
          savedUrl: 'http://192.168.31.49:8080/api/updates/latest',
        ),
        equals(UpdateReleaseTrack.github),
      );

      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.github,
          savedUrl: AppUpdateService.defaultReleaseUrl,
          deducedLocalUrl: 'http://192.168.31.60:8080/api/updates/latest',
        ),
        equals(AppUpdateService.defaultReleaseUrl),
      );
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.github,
          savedTrack: 'github',
          savedUrl: 'https://mirror.example.com/wtt/releases.json',
          deducedLocalUrl: 'http://192.168.31.60:8080/api/updates/latest',
        ),
        equals('https://mirror.example.com/wtt/releases.json'),
      );

      // Legacy migration (savedTrack == null) + DHCP IP change -> tracks new proxy IP automatically
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedTrack: null,
          savedUrl: 'http://192.168.31.49:8080/api/updates/latest',
          deducedLocalUrl: 'http://192.168.31.60:8080/api/updates/latest',
        ),
        equals('http://192.168.31.60:8080/api/updates/latest'),
      );

      // Explicit local track without saved override (cleared) -> tracks new DHCP proxy IP
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedTrack: 'local',
          savedUrl: '',
          deducedLocalUrl: 'http://192.168.31.60:8080/api/updates/latest',
        ),
        equals('http://192.168.31.60:8080/api/updates/latest'),
      );

      // Explicit custom local URL ending in /api/updates/latest -> preserved even when LAN proxy differs
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedTrack: 'local',
          savedUrl: 'http://10.0.0.5:8080/api/updates/latest',
          deducedLocalUrl: 'http://192.168.31.60:8080/api/updates/latest',
        ),
        equals('http://10.0.0.5:8080/api/updates/latest'),
      );

      // No proxy available -> empty unless user saved a non-GitHub custom URL
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedUrl: AppUpdateService.defaultReleaseUrl,
          deducedLocalUrl: null,
        ),
        equals(''),
      );
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedUrl: '',
          deducedLocalUrl: null,
        ),
        equals(''),
      );
      expect(
        AppUpdateService.resolveInitialFeedUrl(
          track: UpdateReleaseTrack.localDevelopment,
          savedTrack: 'local',
          savedUrl: 'http://10.0.0.9:8080/api/updates/latest',
          deducedLocalUrl: null,
        ),
        equals('http://10.0.0.9:8080/api/updates/latest'),
      );
    });

    test('SettingsService persists update preferences, clears URL, tracks hasPendingSaves, and cancels stale epoch saves', () async {
      final settings = SettingsService.instance;
      final pathA = '/tmp/test_update_track_mode_${DateTime.now().microsecondsSinceEpoch}_a.json';
      final pathB = '/tmp/test_update_track_mode_${DateTime.now().microsecondsSinceEpoch}_b.json';
      addTearDown(() {
        settings.customSettingsPath = null;
        for (final p in [pathA, pathB]) {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
        }
      });

      settings.customSettingsPath = pathA;
      expect(await settings.loadUpdateTrack(), isNull);
      expect(settings.getSynchronousUpdateTrack(), isNull);

      final saveFut = settings.saveUpdateTrack('local');
      expect(settings.hasPendingSaves, isTrue);
      await saveFut;
      expect(settings.hasPendingSaves, isFalse);
      expect(await settings.loadUpdateTrack(), equals('local'));

      await settings.saveUpdatePreferences(
        track: 'local',
        url: 'http://10.0.0.5:8080/api/updates/latest',
      );
      expect(await settings.loadUpdateTrackUrl(), equals('http://10.0.0.5:8080/api/updates/latest'));

      await settings.saveUpdatePreferences(track: 'local', clearUrl: true);
      expect(await settings.loadUpdateTrack(), equals('local'));
      expect(await settings.loadUpdateTrackUrl(), equals(AppUpdateService.defaultReleaseUrl));

      // Firing a save on pathA then immediately switching to pathB must not write pathA's data into pathB
      final staleSave = settings.saveUpdatePreferences(
        track: 'github',
        url: 'http://stale-host/should-not-leak',
      );
      settings.customSettingsPath = pathB;
      expect(settings.hasPendingSaves, isFalse);
      await staleSave;
      expect(await settings.loadUpdateTrack(), isNull);
      expect(await settings.loadUpdateTrackUrl(), equals(AppUpdateService.defaultReleaseUrl));

      // Throwing mutation must not poison _pendingSave queue or leak _inFlightSaves
      await settings.enqueueJsonUpdateForTest((_) => throw StateError('simulated error'));
      expect(settings.hasPendingSaves, isFalse);
      await settings.saveUpdateTrack('local');
      expect(settings.hasPendingSaves, isFalse);
      expect(await settings.loadUpdateTrack(), equals('local'));

      // Concurrent read on pathA suspended while switching to pathB must not populate pathB cache
      settings.customSettingsPath = pathA;
      final staleRead = settings.loadUpdateTrack();
      settings.customSettingsPath = pathB;
      await staleRead;
      expect(settings.getSynchronousUpdateTrack(), isNull);

      // Same-epoch cold-cache concurrent read/write must not overwrite newly written cache with stale disk data
      File(pathB).writeAsStringSync(jsonEncode({'update_track': 'github'}));
      settings.customSettingsPath = pathB;
      final coldRead = settings.loadUpdateTrack();
      final concurrentSave = settings.saveUpdatePreferences(
        track: 'local',
        url: 'http://10.0.0.12:8080/feed',
      );
      await Future.wait([coldRead, concurrentSave]);
      expect(settings.getSynchronousUpdateTrack(), equals('local'));
      expect(await settings.loadUpdateTrackUrl(), equals('http://10.0.0.12:8080/feed'));
    });

    test('checkForUpdates surfaces server JSON error message alongside HTTP status code', () async {
      final service = AppUpdateService.instance;
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'error': 'No APK updates hosted on this server.'}),
          404,
          headers: {'content-type': 'application/json'},
        );
      });

      await expectLater(
        () => service.checkForUpdates(
          customUrl: 'http://192.168.31.104:8080/api/updates/latest',
          client: mockClient,
        ),
        throwsA(
          predicate<Object>(
            (e) => e.toString().contains('Server returned HTTP 404') &&
                e.toString().contains('No APK updates hosted on this server.'),
          ),
        ),
      );

      final htmlErrorClient = MockClient((request) async {
        return http.Response('<html>502 Bad Gateway</html>', 502);
      });
      await expectLater(
        () => service.checkForUpdates(
          customUrl: 'http://192.168.31.104:8080/api/updates/latest',
          client: htmlErrorClient,
        ),
        throwsA(
          predicate<Object>((e) => e.toString() == 'Exception: Server returned HTTP 502'),
        ),
      );
    });
  });
}
