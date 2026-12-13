import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/app_update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'dart:convert';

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
  });
}
