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
  });
}
