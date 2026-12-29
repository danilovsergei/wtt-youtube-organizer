import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'web_storage.dart';

class SettingsService {
  static final SettingsService instance = SettingsService._();
  SettingsService._();

  static const MethodChannel _channel = MethodChannel('wtt/settings');

  String? _customSettingsPath;

  @visibleForTesting
  String? get customSettingsPath => _customSettingsPath;

  int _settingsEpoch = 0;

  static const String _webSettingsKey = 'wtt_settings_v1';

  @visibleForTesting
  Map<String, String>? webStorageOverride;

  bool get _useWebStorage =>
      customSettingsPath == null && (kIsWeb || webStorageOverride != null);

  @visibleForTesting
  set customSettingsPath(String? path) {
    _customSettingsPath = path;
    webStorageOverride = null;
    _cachedSettings = null;
    _pendingSave = null;
    _inFlightSaves = 0;
    _settingsEpoch++;
  }

  Future<String> getFilesDirPath() async {
    if (customSettingsPath != null) {
      return File(customSettingsPath!).parent.path;
    }
    if (Platform.isAndroid) {
      try {
        final path = await _channel.invokeMethod<String>('getFilesDir');
        if (path != null && path.isNotEmpty) return path;
      } catch (_) {}
      return '/data/user/0/io.github.danilovsergei.wtt/files';
    }
    final dataHome = Platform.environment['XDG_CONFIG_HOME'] ??
        '${Platform.environment['HOME'] ?? '.'}/.config';
    return '$dataHome/wtt_organizer';
  }

  Future<File?> _getSettingsFile() async {
    if (kIsWeb) return null;

    if (customSettingsPath != null) {
      return File(customSettingsPath!);
    }

    if (Platform.isLinux) {
      final configHome = Platform.environment['XDG_CONFIG_HOME'];
      final home = Platform.environment['HOME'] ?? '.';
      final baseDir = configHome != null && configHome.isNotEmpty
          ? configHome
          : '$home/.config';
      final dir = Directory('$baseDir/wtt_organizer');
      if (!await dir.exists()) {
        try {
          await dir.create(recursive: true);
        } catch (_) {}
      }
      return File('${dir.path}/settings.json');
    }

    if (Platform.isAndroid) {
      String? dirPath;
      try {
        dirPath = await _channel.invokeMethod<String>('getFilesDir');
      } catch (_) {}

      dirPath ??= '/data/user/0/io.github.danilovsergei.wtt/files';
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        try {
          await dir.create(recursive: true);
        } catch (_) {
          final fallback = Directory('/data/data/io.github.danilovsergei.wtt/files');
          try {
            await fallback.create(recursive: true);
            return File('${fallback.path}/settings.json');
          } catch (_) {
            return null;
          }
        }
      }
      return File('${dir.path}/settings.json');
    }

    return null;
  }

  static const String _defaultUpdateTrackUrl =
      'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';

  Map<String, dynamic>? _cachedSettings;

  Future<Map<String, dynamic>> _readSettingsJson() async {
    if (_cachedSettings != null) return Map<String, dynamic>.from(_cachedSettings!);
    final epoch = _settingsEpoch;

    Map<String, dynamic> finish(Map<String, dynamic> diskData) {
      if (epoch == _settingsEpoch) {
        _cachedSettings ??= diskData;
        return Map<String, dynamic>.from(_cachedSettings!);
      }
      return Map<String, dynamic>.from(diskData);
    }

    if (_useWebStorage) {
      try {
        final raw = webStorageOverride != null
            ? webStorageOverride![_webSettingsKey]
            : readWebStorage(_webSettingsKey);
        if (raw == null || raw.trim().isEmpty) {
          return finish({});
        }
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        return finish(decoded);
      } catch (e) {
        debugPrint('[SETTINGS] Web read error: $e');
        return finish({});
      }
    }

    try {
      final file = await _getSettingsFile();
      if (file == null || !await file.exists()) {
        return finish({});
      }
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        return finish({});
      }
      final decoded = jsonDecode(content) as Map<String, dynamic>;
      return finish(decoded);
    } catch (_) {
      return finish({});
    }
  }

  Future<void> _writeSettingsJson(Map<String, dynamic> data, {int? expectedEpoch}) async {
    if (expectedEpoch != null && expectedEpoch != _settingsEpoch) return;
    _cachedSettings = Map<String, dynamic>.from(data);
    if (_useWebStorage) {
      final encoded = jsonEncode(data);
      if (webStorageOverride != null) {
        webStorageOverride![_webSettingsKey] = encoded;
      } else if (!writeWebStorage(_webSettingsKey, encoded)) {
        debugPrint('[SETTINGS] Web localStorage write failed (blocked or quota exceeded).');
      }
      return;
    }
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      if (expectedEpoch != null && expectedEpoch != _settingsEpoch) return;
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (e) {
      debugPrint('[SETTINGS] Write error: $e');
    }
  }

  Future<Set<String>> loadSelectedTournamentTypeNames() async {
    final data = await _readSettingsJson();
    final list = (data['selected_tournament_types'] as List<dynamic>?) ?? [];
    return list.map((e) => e.toString()).toSet();
  }

  Future<Map<String, String?>> loadUserSupabaseConfig() async {
    final data = await _readSettingsJson();
    return {
      'url': data['user_supabase_url'] as String?,
      'anon_key': data['user_supabase_anon_key'] as String?,
      'project_ref': data['user_supabase_project_ref'] as String?,
    };
  }

  Future<void>? _pendingSave;
  int _inFlightSaves = 0;

  @visibleForTesting
  bool get hasPendingSaves => _inFlightSaves > 0;

  @visibleForTesting
  Future<void> enqueueJsonUpdateForTest(void Function(Map<String, dynamic> data) mutate) =>
      _enqueueJsonUpdate(mutate);

  Future<void> _enqueueJsonUpdate(void Function(Map<String, dynamic> data) mutate) {
    final epoch = _settingsEpoch;
    _inFlightSaves++;
    final run = (_pendingSave ?? Future.value()).then((_) async {
      try {
        if (epoch != _settingsEpoch) return;
        final data = await _readSettingsJson();
        if (epoch != _settingsEpoch) return;
        mutate(data);
        await _writeSettingsJson(data, expectedEpoch: epoch);
      } catch (e) {
        debugPrint('[SETTINGS] Save error: $e');
      } finally {
        if (epoch == _settingsEpoch && _inFlightSaves > 0) {
          _inFlightSaves--;
        }
      }
    });
    _pendingSave = run;
    return run;
  }

  Future<void> saveSelectedTournamentTypeNames(Set<String> typeNames) =>
      _enqueueJsonUpdate((data) {
        data['selected_tournament_types'] = typeNames.toList();
      });

  Future<void> saveUserSupabaseConfig({
    required String? url,
    required String? anonKey,
    String? projectRef,
  }) =>
      _enqueueJsonUpdate((data) {
        if (url != null) {
          data['user_supabase_url'] = url;
        } else {
          data.remove('user_supabase_url');
        }
        if (anonKey != null) {
          data['user_supabase_anon_key'] = anonKey;
        } else {
          data.remove('user_supabase_anon_key');
        }
        if (projectRef != null) {
          data['user_supabase_project_ref'] = projectRef;
        } else {
          data.remove('user_supabase_project_ref');
        }
      });

  Future<int> loadPlaybackLoadingTimeoutSeconds() async {
    final data = await _readSettingsJson();
    return (data['playback_loading_timeout_seconds'] as num?)?.toInt() ?? 15;
  }

  Future<void> savePlaybackLoadingTimeoutSeconds(int seconds) =>
      _enqueueJsonUpdate((data) {
        data['playback_loading_timeout_seconds'] = seconds;
      });

  String getSynchronousAndroidIframePreferredQuality() {
    final value = _cachedSettings?['android_iframe_preferred_quality'];
    if (value is String && value.trim().isNotEmpty) {
      return value.trim().toLowerCase();
    }
    return 'best';
  }

  Future<String> loadAndroidIframePreferredQuality() async {
    final data = await _readSettingsJson();
    final value = data['android_iframe_preferred_quality'];
    if (value is String && value.trim().isNotEmpty) {
      return value.trim().toLowerCase();
    }
    return 'best';
  }

  Future<void> saveAndroidIframePreferredQuality(String quality) =>
      _enqueueJsonUpdate((data) {
        data['android_iframe_preferred_quality'] = quality.trim().toLowerCase();
      });

  Future<String?> loadKeepaliveRegisteredUrl() async {
    final data = await _readSettingsJson();
    return data['keepalive_registered_url'] as String?;
  }

  Future<void> saveKeepaliveRegisteredUrl(String? url) =>
      _enqueueJsonUpdate((data) {
        if (url != null) {
          data['keepalive_registered_url'] = url;
        } else {
          data.remove('keepalive_registered_url');
        }
      });

  Future<List<Map<String, dynamic>>> loadLinkedDevices() async {
    final data = await _readSettingsJson();
    final list = data['linked_devices'] as List<dynamic>?;
    if (list == null) return [];
    final devices = list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    // Automatically purge legacy generic placeholder if a named device is linked
    if (devices.any((d) => d['name'] != 'Facilitating Device')) {
      devices.removeWhere((d) => d['name'] == 'Facilitating Device');
    }
    return devices;
  }

  Future<void> saveLinkedDevice({
    required String name,
    required String role,
    String? status,
  }) =>
      _enqueueJsonUpdate((data) {
        final list = (data['linked_devices'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        list.removeWhere((d) => d['name'] == name);
        list.insert(0, {
          'name': name,
          'role': role,
          'status': status ?? 'Active',
          'linked_at': DateTime.now().toIso8601String(),
        });
        data['linked_devices'] = list;
      });

  Future<void> removeLinkedDevice(String name) =>
      _enqueueJsonUpdate((data) {
        final list = (data['linked_devices'] as List<dynamic>?)
                ?.map((e) => Map<String, dynamic>.from(e as Map))
                .toList() ??
            [];
        list.removeWhere((d) => d['name'] == name);
        data['linked_devices'] = list;
      });

  Future<bool> loadStreamProxyEnabled({bool defaultValue = true}) async {
    final data = await _readSettingsJson();
    return (data['stream_proxy_enabled'] as bool?) ?? defaultValue;
  }

  Future<void> saveStreamProxyEnabled(bool enabled) =>
      _enqueueJsonUpdate((data) {
        data['stream_proxy_enabled'] = enabled;
      });

  Future<String?> loadStreamProxyHost() async {
    final data = await _readSettingsJson();
    return data['stream_proxy_host'] as String?;
  }

  Future<int> loadStreamProxyPort() async {
    final data = await _readSettingsJson();
    return (data['stream_proxy_port'] as int?) ?? 8080;
  }

  Future<String?> loadStreamProxyInstanceId() async {
    final data = await _readSettingsJson();
    return data['stream_proxy_instance_id'] as String?;
  }

  Future<void> saveStreamProxyConfig({
    required String host,
    required int port,
    String? instanceId,
  }) =>
      _enqueueJsonUpdate((data) {
        data['stream_proxy_host'] = host;
        data['stream_proxy_port'] = port;
        if (instanceId != null) {
          data['stream_proxy_instance_id'] = instanceId;
        }
      });

  String getSynchronousUpdateTrackUrl() {
    final url = (_cachedSettings?['update_track_url'] as String?)?.trim();
    if (url != null && url.isNotEmpty) {
      return url;
    }
    return _defaultUpdateTrackUrl;
  }

  Future<String> loadUpdateTrackUrl() async {
    final data = await _readSettingsJson();
    final url = (data['update_track_url'] as String?)?.trim();
    if (url != null && url.isNotEmpty) {
      return url;
    }
    return _defaultUpdateTrackUrl;
  }

  Future<void> saveUpdateTrackUrl(String url) =>
      _enqueueJsonUpdate((data) {
        data['update_track_url'] = url.trim();
      });

  String? getSynchronousUpdateTrack() {
    final track = (_cachedSettings?['update_track'] as String?)?.trim();
    return (track != null && track.isNotEmpty) ? track : null;
  }

  Future<String?> loadUpdateTrack() async {
    final data = await _readSettingsJson();
    final track = (data['update_track'] as String?)?.trim();
    return (track != null && track.isNotEmpty) ? track : null;
  }

  Future<void> saveUpdateTrack(String track) =>
      _enqueueJsonUpdate((data) {
        data['update_track'] = track.trim();
      });

  /// Atomically persists both release track and optional feed URL override in a single disk write.
  Future<void> saveUpdatePreferences({
    required String track,
    String? url,
    bool clearUrl = false,
  }) =>
      _enqueueJsonUpdate((data) {
        data['update_track'] = track.trim();
        if (clearUrl) {
          data.remove('update_track_url');
        } else if (url != null && url.trim().isNotEmpty) {
          data['update_track_url'] = url.trim();
        }
      });
}
