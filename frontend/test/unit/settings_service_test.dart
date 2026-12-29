import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SettingsService Unit Tests', () {
    late File tempFile;
    late SettingsService service;

    setUp(() {
      service = SettingsService.instance;
      final tempDir = Directory.systemTemp.createTempSync('settings_test_');
      tempFile = File('${tempDir.path}/test_settings.json');
      service.customSettingsPath = tempFile.path;
    });

    tearDown(() {
      if (tempFile.parent.existsSync()) {
        tempFile.parent.deleteSync(recursive: true);
      }
      service.customSettingsPath = null;
    });

    test('Returns empty set when settings file does not exist', () async {
      expect(tempFile.existsSync(), isFalse);
      final types = await service.loadSelectedTournamentTypeNames();
      expect(types, isEmpty);
    });

    test('Saves and loads selected tournament type names', () async {
      await service.saveSelectedTournamentTypeNames({'smash', 'champions'});
      expect(tempFile.existsSync(), isTrue);

      final loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, {'smash', 'champions'});
    });

    test('Overwrites previous settings when updating tournament types', () async {
      await service.saveSelectedTournamentTypeNames({'smash'});
      var loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, {'smash'});

      await service.saveSelectedTournamentTypeNames({'contender', 'youthContender'});
      loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, {'contender', 'youthContender'});

      await service.saveSelectedTournamentTypeNames({});
      loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, isEmpty);
    });

    test('Gracefully handles corrupt or empty file', () async {
      tempFile.writeAsStringSync('invalid-json{{{');
      var loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, isEmpty);

      tempFile.writeAsStringSync('');
      loaded = await service.loadSelectedTournamentTypeNames();
      expect(loaded, isEmpty);
    });

    test('Saves, loads, and clears keepalive registered URL', () async {
      expect(await service.loadKeepaliveRegisteredUrl(), isNull);

      await service.saveKeepaliveRegisteredUrl('https://myproject.supabase.co');
      expect(await service.loadKeepaliveRegisteredUrl(), 'https://myproject.supabase.co');

      await service.saveKeepaliveRegisteredUrl(null);
      expect(await service.loadKeepaliveRegisteredUrl(), isNull);
    });

    test('Saves, loads, and removes linked devices', () async {
      expect(await service.loadLinkedDevices(), isEmpty);

      await service.saveLinkedDevice(
        name: 'Android TV',
        role: 'controlled',
        status: 'Active',
      );

      final devices = await service.loadLinkedDevices();
      expect(devices.length, 1);
      expect(devices.first['name'], 'Android TV');
      expect(devices.first['status'], 'Active');

      await service.removeLinkedDevice('Android TV');
      expect(await service.loadLinkedDevices(), isEmpty);
    });

    test('Defaults to 15s playback loading timeout, saves and loads custom timeout', () async {
      expect(await service.loadPlaybackLoadingTimeoutSeconds(), 15);

      await service.savePlaybackLoadingTimeoutSeconds(30);
      expect(await service.loadPlaybackLoadingTimeoutSeconds(), 30);

      await service.savePlaybackLoadingTimeoutSeconds(10);
      expect(await service.loadPlaybackLoadingTimeoutSeconds(), 10);
    });

    test('Resets cache when switching customSettingsPath and updates cache on existing-file saves', () async {
      final secondDir = Directory.systemTemp.createTempSync('settings_test_second_');
      final secondFile = File('${secondDir.path}/second_settings.json');
      try {
        secondFile.writeAsStringSync('{"selected_tournament_types":["contender"]}');

        await service.saveSelectedTournamentTypeNames({'smash'});
        expect(await service.loadSelectedTournamentTypeNames(), {'smash'});

        service.customSettingsPath = secondFile.path;
        expect(await service.loadSelectedTournamentTypeNames(), {'contender'});

        await service.saveLinkedDevice(name: 'Living Room TV', role: 'peer', status: 'Active');
        final devices = await service.loadLinkedDevices();
        expect(devices.length, 1);
        expect(devices.first['name'], 'Living Room TV');

        service.customSettingsPath = tempFile.path;
        expect(await service.loadSelectedTournamentTypeNames(), {'smash'});
        expect(await service.loadLinkedDevices(), isEmpty);
      } finally {
        if (secondDir.existsSync()) {
          secondDir.deleteSync(recursive: true);
        }
      }
    });

    test('Preserves user Supabase config across keepalive, proxy, update URL saves, and cold reload', () async {
      // Simulate startup settings read populating _cachedSettings before Cloud Sync login.
      expect(await service.loadSelectedTournamentTypeNames(), isEmpty);

      await service.saveUserSupabaseConfig(
        url: 'https://userproj.supabase.co',
        anonKey: 'sb_anon_123',
        projectRef: 'userproj',
      );
      await service.saveKeepaliveRegisteredUrl('https://userproj.supabase.co');
      await service.saveStreamProxyConfig(
        host: '192.168.31.49',
        port: 8080,
        instanceId: 'srv-1',
      );
      await service.saveUpdateTrackUrl('http://192.168.31.49:8080/api/updates/latest');

      // Simulate cold restart after an APK update by clearing the in-memory cache.
      service.customSettingsPath = tempFile.path;

      expect(await service.loadUserSupabaseConfig(), {
        'url': 'https://userproj.supabase.co',
        'anon_key': 'sb_anon_123',
        'project_ref': 'userproj',
      });
      expect(await service.loadKeepaliveRegisteredUrl(), 'https://userproj.supabase.co');
      expect(await service.loadStreamProxyHost(), '192.168.31.49');
      expect(await service.loadStreamProxyPort(), 8080);
      expect(await service.loadUpdateTrackUrl(), 'http://192.168.31.49:8080/api/updates/latest');
    });
  });

  group('Web localStorage Persistence', () {
    late Map<String, String> fakeLocalStorage;
    late SettingsService service;

    setUp(() {
      service = SettingsService.instance;
      fakeLocalStorage = {};
      service.customSettingsPath = null;
      service.webStorageOverride = fakeLocalStorage;
    });

    tearDown(() {
      service.webStorageOverride = null;
      service.customSettingsPath = null;
    });

    test('persists and reloads Supabase config, filters, keepalive, and linked devices across reload', () async {
      await service.saveUserSupabaseConfig(
        url: 'https://webproj.supabase.co',
        anonKey: 'web_anon_key',
        projectRef: 'webproj',
      );
      await service.saveSelectedTournamentTypeNames({'smash', 'champions'});
      await service.saveKeepaliveRegisteredUrl('https://webproj.supabase.co');
      await service.saveLinkedDevice(
        name: 'Pixel 9',
        role: 'peer',
        status: 'Active',
      );

      expect(fakeLocalStorage.isNotEmpty, isTrue);

      // Simulate browser page reload by clearing cache while retaining localStorage.
      service.customSettingsPath = null;
      service.webStorageOverride = fakeLocalStorage;

      expect(await service.loadUserSupabaseConfig(), {
        'url': 'https://webproj.supabase.co',
        'anon_key': 'web_anon_key',
        'project_ref': 'webproj',
      });
      expect(await service.loadSelectedTournamentTypeNames(), {'smash', 'champions'});
      expect(await service.loadKeepaliveRegisteredUrl(), 'https://webproj.supabase.co');
      final devices = await service.loadLinkedDevices();
      expect(devices.length, 1);
      expect(devices.first['name'], 'Pixel 9');
    });

    test('clears Supabase config from Web localStorage and handles corrupt JSON', () async {
      await service.saveUserSupabaseConfig(
        url: 'https://webproj.supabase.co',
        anonKey: 'web_anon_key',
        projectRef: 'webproj',
      );
      await service.saveUserSupabaseConfig(
        url: null,
        anonKey: null,
        projectRef: null,
      );

      service.customSettingsPath = null;
      service.webStorageOverride = fakeLocalStorage;
      expect(await service.loadUserSupabaseConfig(), {
        'url': null,
        'anon_key': null,
        'project_ref': null,
      });

      fakeLocalStorage['wtt_settings_v1'] = '{broken-json';
      service.customSettingsPath = null;
      service.webStorageOverride = fakeLocalStorage;
      expect(await service.loadSelectedTournamentTypeNames(), isEmpty);
    });
  });

  group('SettingsService Android WebView & stream proxy defaults', () {
    late SettingsService service;
    late File tempFile;

    setUp(() {
      service = SettingsService.instance;
      final tempDir = Directory.systemTemp.createTempSync('settings_proxy_test_');
      tempFile = File('${tempDir.path}/settings.json');
      service.customSettingsPath = tempFile.path;
      service.webStorageOverride = null;
    });

    tearDown(() {
      if (tempFile.parent.existsSync()) {
        tempFile.parent.deleteSync(recursive: true);
      }
      service.customSettingsPath = null;
    });

    test('loadStreamProxyEnabled honors defaultValue and persists overrides across cache reset', () async {
      expect(await service.loadStreamProxyEnabled(defaultValue: false), isFalse);
      expect(await service.loadStreamProxyEnabled(defaultValue: true), isTrue);

      await service.saveStreamProxyEnabled(true);
      service.customSettingsPath = tempFile.path;
      expect(await service.loadStreamProxyEnabled(defaultValue: false), isTrue);

      await service.saveStreamProxyEnabled(false);
      service.customSettingsPath = tempFile.path;
      expect(await service.loadStreamProxyEnabled(defaultValue: true), isFalse);
    });

    test('android iframe preferred quality defaults to best, trims/lowercases, and persists across cache reset', () async {
      expect(service.getSynchronousAndroidIframePreferredQuality(), 'best');
      expect(await service.loadAndroidIframePreferredQuality(), 'best');

      await service.saveAndroidIframePreferredQuality('  HD1080  ');
      expect(service.getSynchronousAndroidIframePreferredQuality(), 'hd1080');

      service.customSettingsPath = tempFile.path;
      expect(await service.loadAndroidIframePreferredQuality(), 'hd1080');
      expect(service.getSynchronousAndroidIframePreferredQuality(), 'hd1080');
    });

    test(
      'tracks hasPendingSaves, cancels stale epoch saves/reads, and recovers after a throwing mutation',
      () async {
        final pathA = tempFile.path;
        final pathB = '${tempFile.parent.path}/other_settings.json';
        addTearDown(() {
          final f = File(pathB);
          if (f.existsSync()) f.deleteSync();
        });

        final saveFut = service.saveStreamProxyConfig(
          host: '192.168.1.10',
          port: 8080,
          instanceId: 'a-1',
        );
        expect(service.hasPendingSaves, isTrue);
        await saveFut;
        expect(service.hasPendingSaves, isFalse);
        expect(await service.loadStreamProxyHost(), '192.168.1.10');

        // Firing a save on pathA then immediately switching to pathB must not write pathA data into pathB.
        final staleSave = service.saveStreamProxyConfig(
          host: '10.0.0.99',
          port: 9090,
          instanceId: 'stale',
        );
        service.customSettingsPath = pathB;
        expect(service.hasPendingSaves, isFalse);
        await staleSave;
        expect(await service.loadStreamProxyHost(), isNull);

        // Throwing mutation must not poison _pendingSave queue or leak _inFlightSaves.
        await service.enqueueJsonUpdateForTest(
          (_) => throw StateError('simulated error'),
        );
        expect(service.hasPendingSaves, isFalse);
        await service.saveStreamProxyConfig(
          host: '192.168.1.20',
          port: 8080,
          instanceId: 'b-1',
        );
        expect(service.hasPendingSaves, isFalse);
        expect(await service.loadStreamProxyHost(), '192.168.1.20');

        // Concurrent read on pathA suspended while switching to pathB must not populate pathB cache.
        service.customSettingsPath = pathA;
        final staleRead = service.loadStreamProxyHost();
        service.customSettingsPath = pathB;
        await staleRead;
        expect(await service.loadStreamProxyHost(), '192.168.1.20');
      },
    );
  });
}
