import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class SettingsService {
  static final SettingsService instance = SettingsService._();
  SettingsService._();

  static const MethodChannel _channel = MethodChannel('wtt/settings');

  @visibleForTesting
  String? customSettingsPath;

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

  Map<String, dynamic>? _cachedSettings;

  Future<Map<String, dynamic>> _readSettingsJson() async {
    if (kIsWeb) return {};
    if (_cachedSettings != null) return Map<String, dynamic>.from(_cachedSettings!);
    try {
      final file = await _getSettingsFile();
      if (file == null || !await file.exists()) {
        _cachedSettings = {};
        return _cachedSettings!;
      }
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        _cachedSettings = {};
        return _cachedSettings!;
      }
      _cachedSettings = jsonDecode(content) as Map<String, dynamic>;
      return Map<String, dynamic>.from(_cachedSettings!);
    } catch (_) {
      _cachedSettings = {};
      return _cachedSettings!;
    }
  }

  Future<void> _writeSettingsJson(Map<String, dynamic> data) async {
    _cachedSettings = Map<String, dynamic>.from(data);
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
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

  Future<void> saveSelectedTournamentTypeNames(Set<String> typeNames) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doSaveTypes(typeNames));
    return _pendingSave!;
  }

  Future<void> saveUserSupabaseConfig({
    required String? url,
    required String? anonKey,
    String? projectRef,
  }) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doSaveConfig(url, anonKey, projectRef));
    return _pendingSave!;
  }

  Future<int> loadPlaybackLoadingTimeoutSeconds() async {
    final data = await _readSettingsJson();
    return (data['playback_loading_timeout_seconds'] as num?)?.toInt() ?? 15;
  }

  Future<void> savePlaybackLoadingTimeoutSeconds(int seconds) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doSaveLoadingTimeout(seconds));
    return _pendingSave!;
  }

  Future<void> _doSaveLoadingTimeout(int seconds) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final data = await _readSettingsJson();
      data['playback_loading_timeout_seconds'] = seconds;
      await file.writeAsString(jsonEncode(data));
    } catch (_) {}
  }

  Future<String?> loadKeepaliveRegisteredUrl() async {
    final data = await _readSettingsJson();
    return data['keepalive_registered_url'] as String?;
  }

  Future<void> saveKeepaliveRegisteredUrl(String? url) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doSaveKeepalive(url));
    return _pendingSave!;
  }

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
  }) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doSaveLinkedDevice(name, role, status));
    return _pendingSave!;
  }

  Future<void> removeLinkedDevice(String name) {
    _pendingSave = (_pendingSave ?? Future.value()).then((_) => _doRemoveLinkedDevice(name));
    return _pendingSave!;
  }

  Future<void> _doSaveTypes(Set<String> typeNames) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final data = await _readSettingsJson();
      data['selected_tournament_types'] = typeNames.toList();

      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<void> _doSaveConfig(String? url, String? anonKey, String? projectRef) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final data = await _readSettingsJson();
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

      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<void> _doSaveKeepalive(String? url) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final data = await _readSettingsJson();
      if (url != null) {
        data['keepalive_registered_url'] = url;
      } else {
        data.remove('keepalive_registered_url');
      }

      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<void> _doSaveLinkedDevice(String name, String role, String? status) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      final data = await _readSettingsJson();
      final list = (data['linked_devices'] as List<dynamic>?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
      list.removeWhere((d) => d['name'] == name);
      list.insert(0, {
        'name': name,
        'role': role,
        'status': status ?? 'Active',
        'linked_at': DateTime.now().toIso8601String(),
      });
      data['linked_devices'] = list;
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<void> _doRemoveLinkedDevice(String name) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      final data = await _readSettingsJson();
      final list = (data['linked_devices'] as List<dynamic>?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
      list.removeWhere((d) => d['name'] == name);
      data['linked_devices'] = list;
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  Future<bool> loadStreamProxyEnabled() async {
    final data = await _readSettingsJson();
    return (data['stream_proxy_enabled'] as bool?) ?? true;
  }

  Future<void> saveStreamProxyEnabled(bool enabled) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      final data = await _readSettingsJson();
      data['stream_proxy_enabled'] = enabled;
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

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
  }) async {
    if (kIsWeb) return;
    try {
      final file = await _getSettingsFile();
      if (file == null) return;
      final data = await _readSettingsJson();
      data['stream_proxy_host'] = host;
      data['stream_proxy_port'] = port;
      if (instanceId != null) {
        data['stream_proxy_instance_id'] = instanceId;
      }
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(jsonEncode(data), flush: true);
      await tmpFile.rename(file.path);
    } catch (_) {}
  }

  String getSynchronousUpdateTrackUrl() {
    final url = (_cachedSettings?['update_track_url'] as String?)?.trim();
    if (url != null && url.isNotEmpty) {
      return url;
    }
    return 'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';
  }

  Future<String> loadUpdateTrackUrl() async {
    final data = await _readSettingsJson();
    final url = (data['update_track_url'] as String?)?.trim();
    if (url != null && url.isNotEmpty) {
      return url;
    }
    return 'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';
  }

  Future<void> saveUpdateTrackUrl(String url) async {
    final data = await _readSettingsJson();
    data['update_track_url'] = url.trim();
    await _writeSettingsJson(data);
  }
}
