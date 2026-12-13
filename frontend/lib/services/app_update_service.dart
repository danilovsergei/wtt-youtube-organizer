import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'dart:io';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'settings_service.dart';

class AppVersionDetails {
  final String versionName;
  final String buildNumber;
  final String? gitCommit;
  final String formattedBuildTime;

  AppVersionDetails({
    required this.versionName,
    required this.buildNumber,
    this.gitCommit,
    required this.formattedBuildTime,
  });

  String get displayString {
    final commitPart = (gitCommit != null && gitCommit!.isNotEmpty) ? ' • #$gitCommit' : '';
    if (formattedBuildTime.isNotEmpty) {
      return 'v$versionName (Built $formattedBuildTime$commitPart)';
    }
    return 'v$versionName+$buildNumber$commitPart';
  }
}


class UpdateInfo {
  final String currentVersion;
  final String latestVersion;
  final AppVersionDetails currentVersionDetails;
  final bool hasUpdate;
  final String? releaseNotes;
  final String? downloadUrl;
  final String? flatpakDownloadUrl;
  final String? serverApkDownloadUrl;
  final String? serverBuildNumber;
  final String? serverLatestVersion;
  final String publishedAt;

  UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.currentVersionDetails,
    required this.hasUpdate,
    this.releaseNotes,
    this.downloadUrl,
    this.flatpakDownloadUrl,
    this.serverApkDownloadUrl,
    this.serverBuildNumber,
    this.serverLatestVersion,
    required this.publishedAt,
  });
}

class AppUpdateService {
  static final AppUpdateService instance = AppUpdateService._();
  static const bool isPlayStoreBuild = bool.fromEnvironment('IS_PLAY_STORE', defaultValue: false);
  AppUpdateService._();

  static const String defaultReleaseUrl =
      'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';
  static const String defaultFlatpakDownloadUrl =
      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest/download/wtt.flatpak';
  static const String releasesPageUrl =
      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest';

  @visibleForTesting
  bool? isFlatpakOverride;

  @visibleForTesting
  http.Client? customHttpClient;

  bool get isFlatpak {
    if (isFlatpakOverride != null) return isFlatpakOverride!;
    return !kIsWeb &&
        Platform.isLinux &&
        ((Platform.environment['FLATPAK_ID']?.isNotEmpty ?? false) ||
            File('/.flatpak-info').existsSync());
  }

  String buildFlatpakInstallCommand({String? downloadUrl}) {
    final trimmed = downloadUrl?.trim();
    final url = (trimmed != null && trimmed.isNotEmpty)
        ? trimmed
        : defaultFlatpakDownloadUrl;
    final safeUrl = url.replaceAll("'", "'\\''");
    return 'TMP_DIR=\$(mktemp -d) && curl -fLo "\$TMP_DIR/wtt.flatpak" \'$safeUrl\' && flatpak install --user -y --reinstall "\$TMP_DIR/wtt.flatpak" && rm -rf "\$TMP_DIR"';
  }

  Future<UpdateInfo> checkForUpdates({http.Client? client, String? customUrl}) async {
    final currentDetails = await getVersionDetails();
    final updateUrl = customUrl ?? await SettingsService.instance.loadUpdateTrackUrl();

    final httpClient = client ?? customHttpClient ?? http.Client();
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
      return parseUpdateResponse(
        data,
        currentVersion: currentDetails.versionName,
        currentDetails: currentDetails,
      );
    } finally {
      if (client == null && customHttpClient == null) httpClient.close();
    }
  }

  UpdateInfo parseUpdateResponse(
    Map<String, dynamic> data, {
    required String currentVersion,
    AppVersionDetails? currentDetails,
  }) {
    final details = currentDetails ??
        AppVersionDetails(
          versionName: currentVersion,
          buildNumber: '1',
          formattedBuildTime: '',
        );
    // 1. GitHub Releases response (contains 'tag_name' and 'assets')
    if (data.containsKey('tag_name')) {
      final tagName = data['tag_name']?.toString().replaceAll('v', '') ?? '1.0.0';
      final body = data['body']?.toString() ?? '';
      final publishedAt = data['published_at']?.toString() ?? '';
      final assets = (data['assets'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];

      String? playerApkUrl;
      String? flatpakUrl;
      String? serverApkUrl;

      for (final asset in assets) {
        final name = asset['name']?.toString() ?? '';
        final url = asset['browser_download_url']?.toString() ?? '';

        if (name.contains('server') && name.endsWith('.apk')) {
          serverApkUrl = url;
        } else if (name.endsWith('.apk')) {
          playerApkUrl = url;
        } else if (name.toLowerCase().endsWith('.flatpak') && url.isNotEmpty) {
          flatpakUrl = url;
        }
      }

      final hasUpdate = _isNewerVersion(tagName, currentVersion);

      return UpdateInfo(
        currentVersion: currentVersion,
        latestVersion: tagName,
        currentVersionDetails: details,
        hasUpdate: hasUpdate,
        releaseNotes: body,
        downloadUrl: playerApkUrl ?? data['html_url']?.toString(),
        flatpakDownloadUrl: flatpakUrl,
        serverApkDownloadUrl: serverApkUrl,
        serverBuildNumber: null,
        serverLatestVersion: tagName,
        publishedAt: publishedAt,
      );
    }

    // 2. Custom Build / Artifacts Feed response (contains 'version' and 'download_url')
    final version = data['version']?.toString() ?? data['id']?.toString() ?? 'unknown';
    final downloadUrl = data['download_url']?.toString() ?? data['url']?.toString();
    final serverUrl = data['server_download_url']?.toString();

    final remoteBuildNum = int.tryParse(data['build_number']?.toString() ?? '');
    final currentBuildNum = int.tryParse(details.buildNumber);

    bool hasUpdate = false;
    if (remoteBuildNum != null && currentBuildNum != null) {
      hasUpdate = remoteBuildNum > currentBuildNum;
    } else {
      hasUpdate = version != currentVersion && _isNewerVersion(version, currentVersion);
    }

    final String displayLatestVersion;
    if (remoteBuildNum != null && remoteBuildNum > 1000000000) {
      final formattedRemote = formatTimestamp(remoteBuildNum.toString());
      displayLatestVersion = '$version (Built $formattedRemote)';
    } else {
      displayLatestVersion = version;
    }

    final serverBuildNum = data['server_build_number']?.toString();
    String? serverLatestVer = data['server_version']?.toString();
    if (serverBuildNum != null && serverBuildNum.isNotEmpty) {
      final formattedServer = formatTimestamp(serverBuildNum);
      serverLatestVer = formattedServer.isNotEmpty
          ? 'v1.0.0 (Built $formattedServer)'
          : 'v1.0.0+$serverBuildNum';
    }

    return UpdateInfo(
      currentVersion: currentVersion,
      latestVersion: displayLatestVersion,
      currentVersionDetails: details,
      hasUpdate: hasUpdate,
      releaseNotes: data['notes']?.toString(),
      downloadUrl: downloadUrl,
      serverApkDownloadUrl: serverUrl,
      serverBuildNumber: serverBuildNum,
      serverLatestVersion: serverLatestVer,
      publishedAt: data['created_at']?.toString() ?? '',
    );
  }

  bool _isNewerVersion(String remote, String current) {
    if (remote == current) return false;
    try {
      final rParts = remote.replaceAll(RegExp(r'[^0-9.]'), '').split('.').where((p) => p.isNotEmpty).map((p) => int.tryParse(p) ?? 0).toList();
      final cParts = current.replaceAll(RegExp(r'[^0-9.]'), '').split('.').where((p) => p.isNotEmpty).map((p) => int.tryParse(p) ?? 0).toList();

      if (rParts.isEmpty || cParts.isEmpty) {
        return remote != current;
      }

      for (int i = 0; i < rParts.length && i < cParts.length; i++) {
        if (rParts[i] > cParts[i]) return true;
        if (rParts[i] < cParts[i]) return false;
      }
      return rParts.length > cParts.length;
    } catch (_) {
      return remote != current;
    }
  }

  static const String compileGitCommit = String.fromEnvironment('GIT_COMMIT', defaultValue: '');
  static const String compileTimestamp = String.fromEnvironment('BUILD_TIMESTAMP', defaultValue: '');

  static String formatTimestamp(String timestampStr) {
    final epoch = int.tryParse(timestampStr);
    if (epoch != null && epoch > 1000000000) {
      final dt = DateTime.fromMillisecondsSinceEpoch(epoch * 1000).toLocal();
      const monthNames = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
      ];
      final month = monthNames[dt.month - 1];
      final day = dt.day;
      final hour = dt.hour.toString().padLeft(2, '0');
      final minute = dt.minute.toString().padLeft(2, '0');
      return '$month $day, $hour:$minute';
    }
    return '';
  }

  Future<AppVersionDetails> getVersionDetails() async {
    String versionName = '1.0.0';
    String buildNumber = compileTimestamp.isNotEmpty ? compileTimestamp : '1';

    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.isNotEmpty) versionName = info.version;
      if (info.buildNumber.isNotEmpty && info.buildNumber != '1') {
        buildNumber = info.buildNumber;
      }
    } catch (_) {}

    final formatted = formatTimestamp(buildNumber);

    return AppVersionDetails(
      versionName: versionName,
      buildNumber: buildNumber,
      gitCommit: compileGitCommit.isNotEmpty ? compileGitCommit : null,
      formattedBuildTime: formatted,
    );
  }

  Future<String> getCurrentVersion() async {
    final details = await getVersionDetails();
    return details.versionName;
  }

  Future<void> downloadAndInstallUpdate(
    String downloadUrl, {
    String targetApkName = 'wtt-update.apk',
    http.Client? client,
    required void Function(double progress, String status) onProgress,
  }) async {
    onProgress(0.0, 'Connecting to server...');
    final httpClient = client ?? http.Client();
    try {
      final req = http.Request('GET', Uri.parse(downloadUrl));
      req.headers['User-Agent'] = 'WTT-Organizer-App';
      final streamedResp = await httpClient.send(req);

      if (streamedResp.statusCode != 200) {
        throw Exception('Download failed with HTTP ${streamedResp.statusCode}');
      }

      final totalBytes = streamedResp.contentLength ?? 0;
      final filesDir = await SettingsService.instance.getFilesDirPath();
      final dir = Directory(filesDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final targetFile = File('$filesDir/$targetApkName');
      if (targetFile.existsSync()) {
        try { targetFile.deleteSync(); } catch (_) {}
      }

      int receivedBytes = 0;
      final sink = targetFile.openWrite();

      await for (final chunk in streamedResp.stream) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) {
          final progress = (receivedBytes / totalBytes).clamp(0.0, 1.0);
          final mbReceived = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
          final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress(progress, 'Downloading update: $mbReceived / $mbTotal MB (${(progress * 100).toInt()}%)');
        } else {
          final mbReceived = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress(0.5, 'Downloading update: $mbReceived MB');
        }
      }
      await sink.flush();
      await sink.close();

      onProgress(1.0, 'Starting Android package installer...');

      if (Platform.isAndroid) {
        const channel = MethodChannel('wtt/settings');
        final res = await channel.invokeMethod<String>('installApk', {'filePath': targetFile.path});
        if (res == 'NEEDS_PERMISSION') {
          onProgress(1.0, 'Please enable "Allow from this source" in Settings, then return and tap Update Player');
        } else {
          onProgress(1.0, 'Opening Android update prompt...');
        }
      } else {
        onProgress(1.0, 'Downloaded update to ${targetFile.path}');
      }
    } finally {
      if (client == null) httpClient.close();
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