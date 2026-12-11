import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'settings_service.dart';

class UpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final bool hasUpdate;
  final String? releaseNotes;
  final String? downloadUrl;
  final String? serverApkDownloadUrl;
  final String publishedAt;

  UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.hasUpdate,
    this.releaseNotes,
    this.downloadUrl,
    this.serverApkDownloadUrl,
    required this.publishedAt,
  });
}

class AppUpdateService {
  static final AppUpdateService instance = AppUpdateService._();
  AppUpdateService._();

  static const String defaultReleaseUrl =
      'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';

  Future<UpdateInfo> checkForUpdates({http.Client? client, String? customUrl}) async {
    final currentVersion = await getCurrentVersion();
    final updateUrl = customUrl ?? await SettingsService.instance.loadUpdateTrackUrl();

    final httpClient = client ?? http.Client();
    try {
      final uri = Uri.parse(updateUrl);
      final resp = await httpClient.get(uri, headers: {
        'Accept': 'application/vnd.github.v3+json',
        'User-Agent': 'WTT-Organizer-App',
      });

      if (resp.statusCode != 200) {
        throw Exception('Server returned HTTP ${resp.statusCode}');
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return parseUpdateResponse(data, currentVersion: currentVersion);
    } finally {
      if (client == null) httpClient.close();
    }
  }

  UpdateInfo parseUpdateResponse(Map<String, dynamic> data, {required String currentVersion}) {
    // 1. GitHub Releases response (contains 'tag_name' and 'assets')
    if (data.containsKey('tag_name')) {
      final tagName = data['tag_name']?.toString().replaceAll('v', '') ?? '1.0.0';
      final body = data['body']?.toString() ?? '';
      final publishedAt = data['published_at']?.toString() ?? '';
      final assets = (data['assets'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];

      String? playerApkUrl;
      String? serverApkUrl;

      for (final asset in assets) {
        final name = asset['name']?.toString() ?? '';
        final url = asset['browser_download_url']?.toString() ?? '';

        if (name.contains('server') && name.endsWith('.apk')) {
          serverApkUrl = url;
        } else if (name.endsWith('.apk')) {
          playerApkUrl = url;
        }
      }

      final hasUpdate = _isNewerVersion(tagName, currentVersion);

      return UpdateInfo(
        currentVersion: currentVersion,
        latestVersion: tagName,
        hasUpdate: hasUpdate,
        releaseNotes: body,
        downloadUrl: playerApkUrl ?? data['html_url']?.toString(),
        serverApkDownloadUrl: serverApkUrl,
        publishedAt: publishedAt,
      );
    }

    // 2. Custom Build / Artifacts Feed response (contains 'version' and 'download_url')
    final version = data['version']?.toString() ?? data['id']?.toString() ?? 'unknown';
    final downloadUrl = data['download_url']?.toString() ?? data['url']?.toString();
    final serverUrl = data['server_download_url']?.toString();

    final hasUpdate = version != currentVersion;

    return UpdateInfo(
      currentVersion: currentVersion,
      latestVersion: version,
      hasUpdate: hasUpdate,
      releaseNotes: data['notes']?.toString(),
      downloadUrl: downloadUrl,
      serverApkDownloadUrl: serverUrl,
      publishedAt: data['created_at']?.toString() ?? '',
    );
  }

  bool _isNewerVersion(String remote, String current) {
    try {
      final rParts = remote.split('.').map((p) => int.tryParse(p) ?? 0).toList();
      final cParts = current.split('.').map((p) => int.tryParse(p) ?? 0).toList();

      for (int i = 0; i < rParts.length && i < cParts.length; i++) {
        if (rParts[i] > cParts[i]) return true;
        if (rParts[i] < cParts[i]) return false;
      }
      return rParts.length > cParts.length;
    } catch (_) {
      return remote != current;
    }
  }

  Future<String> getCurrentVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return info.version.isNotEmpty ? info.version : '1.0.0';
    } catch (_) {
      return '1.0.0';
    }
  }

  Future<bool> launchDownload(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }
}
