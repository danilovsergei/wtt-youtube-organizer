import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_app_updater/flutter_app_updater.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'log_service.dart';
import 'proxy_discovery_service.dart';
import 'settings_service.dart';

export 'package:flutter_app_updater/flutter_app_updater.dart'
    show
        AppUpdaterService,
        AppVersionDetails,
        FlatpakUpdateConfig,
        GithubReleaseAsset,
        PackageUpdateStatus,
        ProxyPackageRelease,
        UpdateCheckResult,
        UpdateDeviceTarget,
        UpdatePackageSpec,
        UpdatePlatformBridge;

class _WttUpdatePlatformBridge implements UpdatePlatformBridge {
  static const MethodChannel _settingsChannel = MethodChannel('wtt/settings');

  const _WttUpdatePlatformBridge();

  @override
  Future<UpdateDeviceTarget> getDeviceTarget() async {
    final override = AppUpdateService.instance.deviceUpdateTargetOverride;
    if (override != null) {
      return UpdateDeviceTarget(
        isTv: override['isTv'] == true,
        abi: override['abi']?.toString() ?? '',
      );
    }
    if (kIsWeb || !Platform.isAndroid) {
      return const UpdateDeviceTarget();
    }
    try {
      final res = await _settingsChannel.invokeMethod<dynamic>(
        'getDeviceUpdateTarget',
      );
      if (res is Map) {
        return UpdateDeviceTarget(
          isTv: res['isTv'] == true,
          abi: res['abi']?.toString() ?? '',
        );
      }
    } catch (e) {
      LogService.instance.log('[UPDATE] getDeviceUpdateTarget failed: $e');
    }
    return const UpdateDeviceTarget();
  }

  @override
  Future<String> getFilesDir() => SettingsService.instance.getFilesDirPath();

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<void> openInstallSettings() async {}

  @override
  Future<String> installApk(String filePath) async {
    if (kIsWeb || !Platform.isAndroid) return 'UNSUPPORTED';
    return await _settingsChannel.invokeMethod<String>('installApk', {
          'filePath': filePath,
        }) ??
        'INSTALLING';
  }

  @override
  Future<bool> launchExternalUrl(String url) =>
      AppUpdateService.instance.launchDownload(url);
}

/// WTT adapter configuring the shared `flutter_app_updater` package for the
/// primary `WTT Player App` and optional `WTT Server Companion` packages.
class AppUpdateService {
  static final AppUpdateService instance = AppUpdateService._();
  static const bool isPlayStoreBuild = bool.fromEnvironment(
    'IS_PLAY_STORE',
    defaultValue: false,
  );
  AppUpdateService._();

  static const String defaultReleaseUrl =
      'https://api.github.com/repos/danilovsergei/wtt-youtube-organizer/releases/latest';
  static const String defaultFlatpakDownloadUrl =
      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest/download/wtt.flatpak';
  static const String releasesPageUrl =
      'https://github.com/danilovsergei/wtt-youtube-organizer/releases/latest';

  static const String compileGitCommit = String.fromEnvironment(
    'GIT_COMMIT',
    defaultValue: '',
  );
  static const String compileTimestamp = String.fromEnvironment(
    'BUILD_TIMESTAMP',
    defaultValue: '',
  );

  @visibleForTesting
  bool? isFlatpakOverride;

  @visibleForTesting
  Map<String, dynamic>? deviceUpdateTargetOverride;

  @visibleForTesting
  http.Client? customHttpClient;

  bool get isFlatpak {
    if (isFlatpakOverride != null) return isFlatpakOverride!;
    return !kIsWeb &&
        Platform.isLinux &&
        ((Platform.environment['FLATPAK_ID']?.isNotEmpty ?? false) ||
            File('/.flatpak-info').existsSync());
  }

  String buildFlatpakInstallCommand({String? downloadUrl}) =>
      AppUpdaterService.buildFlatpakInstallCommand(
        downloadUrl: downloadUrl,
        defaultDownloadUrl: defaultFlatpakDownloadUrl,
      );

  /// Builds WTT's multi-package [UpdatePackageSpec] list for `flutter_app_updater`.
  List<UpdatePackageSpec> buildPackageSpecs() {
    return [
      UpdatePackageSpec(
        id: 'player',
        title: 'WTT Player App',
        isPrimary: true,
        targetApkName: 'wtt-update.apk',
        installActionLabel: 'Update Player App',
        isPlayStoreRedirectOnly: isPlayStoreBuild,
        loadInstalledVersion: getVersionDetails,
        selectGithubAsset: (assets, target) {
          GithubReleaseAsset? pixel9Asset;
          GithubReleaseAsset? tvAsset;
          GithubReleaseAsset? universalAsset;
          GithubReleaseAsset? fallbackAsset;
          for (final asset in assets) {
            final lower = asset.name.toLowerCase();
            if (!lower.endsWith('.apk') ||
                lower.contains('server') ||
                lower.contains('-play') ||
                lower.contains('debug') ||
                lower.contains('emulator')) {
              continue;
            }
            if (lower.contains('pixel9')) {
              pixel9Asset ??= asset;
            } else if (lower.contains('tv')) {
              tvAsset ??= asset;
            } else if (lower == 'wtt-organizer-release.apk') {
              universalAsset ??= asset;
            } else {
              fallbackAsset ??= asset;
            }
          }
          final abi = target.abi.trim().toLowerCase();
          final is32Bit =
              abi == 'armeabi-v7a' || abi == 'armeabi' || abi == 'x86';
          final wantsArm64Slim =
              !target.isTv && !is32Bit && abi == 'arm64-v8a';
          if (target.isTv) {
            return tvAsset ?? universalAsset ?? fallbackAsset;
          }
          if (is32Bit) {
            return universalAsset ?? fallbackAsset;
          }
          if (wantsArm64Slim) {
            return pixel9Asset ?? universalAsset ?? tvAsset ?? fallbackAsset;
          }
          return universalAsset ?? fallbackAsset ?? tvAsset ?? pixel9Asset;
        },
        extractProxyPackage: (payload, proxyBaseUrl) {
          final url = (payload['download_url'] ?? '').toString().trim();
          if (url.isEmpty) return null;
          return ProxyPackageRelease(
            versionName: (payload['version_name'] ?? '1.0.0').toString(),
            buildNumber: (payload['build_number'] ?? '').toString(),
            gitCommit: payload['git_commit']?.toString(),
            apkName: (payload['apk_name'] ?? 'wtt-organizer-release.apk')
                .toString(),
            sizeBytes: (payload['size_bytes'] as num?)?.toInt() ?? 0,
            downloadUrl: url,
            notes: payload['notes']?.toString(),
          );
        },
      ),
      if (!isFlatpak)
        UpdatePackageSpec(
          id: 'server',
          title: 'WTT Server Companion',
          subtitle:
              'Required for standalone stream extraction on your device when away from Home PC.',
          isPrimary: false,
          targetApkName: 'wtt-server.apk',
          installActionLabel: 'Update WTT Server',
          notInstalledActionLabel: 'Install WTT Server',
          notInstalledStatusText: 'Status: Not installed on this phone',
          isPlayStoreRedirectOnly: isPlayStoreBuild,
          loadInstalledVersion:
              ProxyDiscoveryService.instance.getServerVersionDetails,
          selectGithubAsset: (assets, target) {
            for (final asset in assets) {
              final lower = asset.name.toLowerCase();
              if (lower.contains('server') && lower.endsWith('.apk')) {
                return asset;
              }
            }
            return null;
          },
          extractProxyPackage: (payload, proxyBaseUrl) {
            final url = (payload['server_download_url'] ?? '')
                .toString()
                .trim();
            if (url.isEmpty) return null;
            return ProxyPackageRelease(
              versionName: '1.0.0',
              buildNumber: (payload['server_build_number'] ?? '').toString(),
              apkName: 'wtt-server.apk',
              downloadUrl: url,
              latestVersionDisplay: payload['server_version']?.toString(),
            );
          },
        ),
    ];
  }

  /// Creates the configured [AppUpdaterService] backed by WTT's platform bridge
  /// and passive LAN discovery (which never enables `Home Streaming Proxy`).
  AppUpdaterService createUpdaterService({
    http.Client? client,
    Future<String?> Function()? discoverProxyBaseUrl,
  }) {
    return AppUpdaterService(
      githubLatestReleaseUrl: defaultReleaseUrl,
      githubReleasesPageUrl: releasesPageUrl,
      packages: buildPackageSpecs(),
      platformBridge: const _WttUpdatePlatformBridge(),
      discoverProxyBaseUrl:
          discoverProxyBaseUrl ??
          ProxyDiscoveryService.instance.discoverLanProxyBaseUrl,
      httpClient: client ?? customHttpClient,
      userAgent: 'WTT-Organizer-App',
      logger: LogService.instance.log,
    );
  }

  Future<UpdateCheckResult> checkForUpdates({
    http.Client? client,
    String? proxyBaseUrl,
    bool includeLocalProxy = true,
  }) => createUpdaterService(client: client).checkForUpdates(
    proxyBaseUrl: proxyBaseUrl,
    includeLocalProxy: includeLocalProxy,
  );

  Future<AppVersionDetails> getVersionDetails() async {
    var versionName = '1.0.0';
    var buildNumber = compileTimestamp.isNotEmpty ? compileTimestamp : '1';
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.isNotEmpty) versionName = info.version;
      if (info.buildNumber.isNotEmpty && info.buildNumber != '1') {
        buildNumber = info.buildNumber;
      }
    } catch (_) {
      // PackageInfo can be unavailable in headless tests or unsupported runners.
    }
    return AppVersionDetails(
      versionName: versionName,
      buildNumber: buildNumber,
      gitCommit: compileGitCommit.isNotEmpty ? compileGitCommit : null,
      formattedBuildTime: AppVersionDetails.formatEpochTimestamp(buildNumber),
    );
  }

  Future<String> getCurrentVersion() async =>
      (await getVersionDetails()).versionName;

  Future<void> downloadAndInstallUpdate(
    String downloadUrl, {
    String targetApkName = 'wtt-update.apk',
    http.Client? client,
    String? proxyBaseUrl,
    required void Function(double progress, String status) onProgress,
  }) {
    final proxy = ProxyDiscoveryService.instance;
    final trustedProxyBase =
        proxyBaseUrl ??
        ((proxy.isVerifiedOnLAN &&
                proxy.serverHost != null &&
                proxy.serverHost!.trim().isNotEmpty)
            ? LanProxyCandidate(
                host: proxy.serverHost!.trim(),
                httpPort: proxy.serverHttpPort > 0 ? proxy.serverHttpPort : 8080,
              ).baseUrl
            : null);
    final spec = UpdatePackageSpec(
      id: targetApkName,
      title: targetApkName,
      targetApkName: targetApkName,
      installActionLabel: 'Update',
      loadInstalledVersion: () async => null,
      selectGithubAsset: (_, _) => null,
      extractProxyPackage: (_, _) => null,
    );
    return createUpdaterService(client: client).downloadAndInstallUpdate(
      PackageUpdateStatus(
        spec: spec,
        installedVersion: null,
        latestVersionDisplay: '',
        latestBuildNumber: '',
        versionName: '',
        apkName: targetApkName,
        hasUpdate: true,
        downloadUrl: downloadUrl,
        source: AppUpdaterService.sourceLocal,
      ),
      proxyBaseUrl: trustedProxyBase,
      onProgress: onProgress,
    );
  }

  Future<bool> launchDownload(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }
}
