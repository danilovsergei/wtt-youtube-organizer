import 'app_update_service.dart';
import 'package:flutter_app_updater/flutter_app_updater.dart' as updater;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:multicast_dns/multicast_dns.dart';
import '../video/ytdlp/ytdlp_models.dart';
import '../video/ytdlp/linux_ytdlp.dart';
import 'log_service.dart';
import 'settings_service.dart';

enum StreamingServerAvailability {
  checking,
  connectedLan,
  startingLocalhost,
  connectedLocalhost,
  installedNotRunning,
  notInstalled,
}

class ProxyDiscoveryService extends ChangeNotifier {
  static final ProxyDiscoveryService instance = ProxyDiscoveryService._();
  ProxyDiscoveryService._();

  static const MethodChannel _settingsChannel = MethodChannel('wtt/settings');
  static const EventChannel _networkEventsChannel = EventChannel(
    'wtt/network_events',
  );

  bool _isAutoDiscoveryEnabled = true;
  String? _serverHost;
  int _serverHttpPort = 8080;
  String? _serverInstanceId;
  String? _serverHostname;
  bool _isVerifiedOnLAN = false;
  bool _serverHostsUpdates = true;
  bool _isInitializing = false;
  bool _isLocalServerBound = false;
  bool _isAppInBackground = false;
  StreamingServerAvailability _availability =
      StreamingServerAvailability.notInstalled;
  Future<StreamingServerAvailability>? _inFlightEnsure;
  bool _inFlightAllowsAutoStart = false;
  StreamSubscription<dynamic>? _networkEventSub;
  Timer? _networkDebounceTimer;
  Timer? _backgroundStopTimer;

  @visibleForTesting
  Future<Set<String>> Function()? localIpsProvider;

  @visibleForTesting
  int udpDiscoveryPortOverride = 8081;

  @visibleForTesting
  InternetAddress? udpDiscoveryAddressOverride;

  @visibleForTesting
  bool? isAndroidOverride;

  @visibleForTesting
  Future<String> Function()? networkTypeProvider;

  @visibleForTesting
  Future<bool> Function()? localhostHealthChecker;

  @visibleForTesting
  Future<bool> Function()? serverInstalledChecker;

  @visibleForTesting
  Future<String> Function()? bindLocalServerStarter;

  @visibleForTesting
  Future<void> Function()? bindLocalServerStopper;

  @visibleForTesting
  Future<bool> Function({Duration timeout})? lanHealthCheckerOverride;

  @visibleForTesting
  Future<bool> Function()? lanDiscoverOverride;

  @visibleForTesting
  Future<String?> Function()? lanUpdateFeedDiscoverOverride;

  @visibleForTesting
  http.Client? customHttpClient;

  @visibleForTesting
  int? localServerPortOverride;

  @visibleForTesting
  Duration localStartPollInterval = const Duration(milliseconds: 300);

  @visibleForTesting
  Duration localStartTimeout = const Duration(seconds: 8);

  @visibleForTesting
  Duration backgroundStopGraceDuration = const Duration(seconds: 60);

  bool get isAutoDiscoveryEnabled => _isAutoDiscoveryEnabled;
  String? get serverHost => _serverHost;
  int get serverHttpPort => _serverHttpPort;
  String? get serverHostname => _serverHostname;
  bool get isVerifiedOnLAN => _isVerifiedOnLAN;
  StreamingServerAvailability get availability => _availability;
  bool get isLocalhostActive =>
      _availability == StreamingServerAvailability.connectedLocalhost;
  bool get isCheckingServer =>
      _availability == StreamingServerAvailability.checking;
  bool get isStartingLocalServer =>
      _availability == StreamingServerAvailability.startingLocalhost;
  bool get hasActiveStreamingServer =>
      _isVerifiedOnLAN ||
      _availability == StreamingServerAvailability.connectedLan ||
      _availability == StreamingServerAvailability.connectedLocalhost;
  bool get isLocalServerBound => _isLocalServerBound;
  bool get isAndroidPlatform =>
      isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
  int get effectiveLocalPort => localServerPortOverride ?? 8080;

  static bool get _isAutomatedTestBinding {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains(
        'Automated',
      );
    } catch (_) {
      return true;
    }
  }

  /// Returns true when [host] refers to loopback or a local network interface IP.
  static bool isLocalSelfHost(String? host, Set<String> localIps) =>
      updater.isLocalSelfHost(host, localIps);

  /// Excludes self-device addresses and prefers desktop/update-hosting servers
  /// (`has_updates == true` or non-Android `platform`) over remote Android companions.
  static Map<String, dynamic>? selectBestDiscoveredProxy(
    List<Map<String, dynamic>> candidates, {
    required Set<String> localIps,
  }) {
    final mapped = candidates
        .map(
          (c) => updater.LanProxyCandidate(
            host: c['host']?.toString() ?? '',
            httpPort: (c['http_port'] as num?)?.toInt() ?? 8080,
            instanceId: c['instance_id']?.toString(),
            hostname: c['hostname']?.toString(),
            platform: c['platform']?.toString(),
            hasUpdates: c['has_updates'] == true,
            rawPayload: c,
          ),
        )
        .toList();
    final best = updater.selectBestLanProxyCandidate(
      mapped,
      localIps: localIps,
    );
    return best?.rawPayload;
  }

  Future<Set<String>> _getLocalIpv4Addresses() async {
    if (localIpsProvider != null) {
      return await localIpsProvider!();
    }
    final ips = <String>{'127.0.0.1', 'localhost', '::1'};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          ips.add(addr.address.toLowerCase());
        }
      }
    } catch (_) {}
    return ips;
  }

  /// Initializes the service by reading saved config and probing the LAN.
  Future<void> initialize() async {
    if (kIsWeb || _isInitializing) return;
    _isInitializing = true;

    try {
      final previousAutoDiscovery = _isAutoDiscoveryEnabled;
      _isAutoDiscoveryEnabled = await SettingsService.instance
          .loadStreamProxyEnabled(defaultValue: !isAndroidPlatform);
      if (_isAutoDiscoveryEnabled != previousAutoDiscovery) {
        notifyListeners();
      }
      _serverHost = await SettingsService.instance.loadStreamProxyHost();
      _serverHttpPort = await SettingsService.instance.loadStreamProxyPort();
      _serverInstanceId = await SettingsService.instance
          .loadStreamProxyInstanceId();

      final localIps = await _getLocalIpv4Addresses();
      if (_serverHost != null && isLocalSelfHost(_serverHost, localIps)) {
        LogService.instance.log(
          '[PROXY] Ignoring cached self-device IP $_serverHost; re-discovering LAN workstation...',
        );
        _serverHost = null;
        _serverInstanceId = null;
      }

      LogService.instance.log(
        '[PROXY] Initialized: enabled=$_isAutoDiscoveryEnabled, cachedHost=$_serverHost:$_serverHttpPort',
      );

      _subscribeNetworkEventsIfAndroid();
      await ensureBestServer();
    } catch (e) {
      LogService.instance.log('[PROXY] Initialization error: $e');
    } finally {
      _isInitializing = false;
    }
  }

  void _subscribeNetworkEventsIfAndroid() {
    if (!isAndroidPlatform ||
        _networkEventSub != null ||
        _isAutomatedTestBinding) {
      return;
    }
    _settingsChannel.setMethodCallHandler((call) async {
      if (call.method == 'onBoundServerDisconnected') {
        _isLocalServerBound = false;
        if (_availability == StreamingServerAvailability.connectedLocalhost ||
            _availability == StreamingServerAvailability.startingLocalhost) {
          _setAvailability(
            StreamingServerAvailability.installedNotRunning,
            lanVerified: false,
          );
        }
      }
      return null;
    });
    try {
      _networkEventSub = _networkEventsChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          final transport = event?.toString().trim().toLowerCase() ?? 'none';
          onNetworkChanged(transport);
        },
        onError: (Object err) {
          LogService.instance.log('[PROXY] Network EventChannel warning: $err');
        },
      );
    } catch (e) {
      LogService.instance.log(
        '[PROXY] Failed to subscribe to network events: $e',
      );
    }
  }

  @visibleForTesting
  void setServerForTest({
    required String host,
    required int port,
    String? instanceId,
    String? hostname,
    bool verified = true,
    bool hostsUpdates = true,
  }) {
    _serverHost = host;
    _serverHttpPort = port;
    _serverInstanceId = instanceId;
    _serverHostname = hostname;
    _isVerifiedOnLAN = verified;
    _serverHostsUpdates = hostsUpdates;
    _availability = verified
        ? StreamingServerAvailability.connectedLan
        : StreamingServerAvailability.notInstalled;
  }

  @visibleForTesting
  void setAvailabilityForTest(StreamingServerAvailability status) {
    _availability = status;
    _isVerifiedOnLAN = status == StreamingServerAvailability.connectedLan;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _isAutoDiscoveryEnabled = true;
    _isInitializing = false;
    _serverHost = null;
    _serverHttpPort = 8080;
    _serverInstanceId = null;
    _serverHostname = null;
    _isVerifiedOnLAN = false;
    _serverHostsUpdates = true;
    _isLocalServerBound = false;
    _isAppInBackground = false;
    _availability = StreamingServerAvailability.notInstalled;
    _inFlightEnsure = null;
    _inFlightAllowsAutoStart = false;
    _networkDebounceTimer?.cancel();
    _networkDebounceTimer = null;
    _backgroundStopTimer?.cancel();
    _backgroundStopTimer = null;
    unawaited(_networkEventSub?.cancel());
    _networkEventSub = null;
    localIpsProvider = null;
    udpDiscoveryPortOverride = 8081;
    udpDiscoveryAddressOverride = null;
    isAndroidOverride = null;
    networkTypeProvider = null;
    localhostHealthChecker = null;
    serverInstalledChecker = null;
    bindLocalServerStarter = null;
    bindLocalServerStopper = null;
    lanHealthCheckerOverride = null;
    lanDiscoverOverride = null;
    lanUpdateFeedDiscoverOverride = null;
    customHttpClient = null;
    localServerPortOverride = null;
    localStartPollInterval = const Duration(milliseconds: 300);
    localStartTimeout = const Duration(seconds: 8);
    backgroundStopGraceDuration = const Duration(seconds: 60);
  }

  /// Manually configure or override the server address.
  Future<bool> setCustomServer(String host, int port) async {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty) return false;

    LogService.instance.log(
      '[PROXY] Testing custom server: http://$cleanHost:$port/health',
    );
    try {
      final url = Uri.parse('http://$cleanHost:$port/health');
      final client = customHttpClient ?? http.Client();
      try {
        final response = await client
            .get(url)
            .timeout(const Duration(seconds: 4));

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body) as Map<String, dynamic>;
          if (data['service'] == 'wtt-stream-proxy') {
            final isLocal = isLocalSelfHost(
              cleanHost,
              await _getLocalIpv4Addresses(),
            );
            if (isLocal) {
              // Do not overwrite cached LAN proxy host with loopback/self-device IP;
              // returning to Home Wi-Fi must still probe or discover the workstation proxy.
              _setAvailability(
                StreamingServerAvailability.connectedLocalhost,
                lanVerified: false,
              );
            } else {
              _serverHost = cleanHost;
              _serverHttpPort = port;
              _serverInstanceId = data['instance_id'] as String?;
              _serverHostname = data['hostname'] as String?;
              _serverHostsUpdates = _hostsApkUpdates(
                hasUpdates: data['has_updates'],
                platform: data['platform'],
              );
              if (_isLocalServerBound) {
                await stopLocalCompanionServer();
              }
              _setAvailability(
                StreamingServerAvailability.connectedLan,
                lanVerified: true,
              );

              await SettingsService.instance.saveStreamProxyConfig(
                host: _serverHost!,
                port: _serverHttpPort,
                instanceId: _serverInstanceId,
              );
            }

            LogService.instance.log(
              '[PROXY] Successfully verified server $cleanHost:$port (local=$isLocal)',
            );
            return true;
          }
        }
      } finally {
        if (customHttpClient == null) {
          client.close();
        }
      }
    } catch (e) {
      LogService.instance.log('[PROXY] Failed to connect to custom server: $e');
    }

    return false;
  }

  /// Discovers the WTT stream proxy using standard Chromecast mDNS (Multicast DNS on 224.0.0.251:5353).
  Future<bool> discoverServer({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (lanDiscoverOverride != null) {
      return await lanDiscoverOverride!();
    }
    if (kIsWeb || _isAutomatedTestBinding) {
      return false;
    }

    // 1. Primary: Chromecast-standard mDNS
    final mdnsFound = await discoverViaMDNS(timeout: timeout);
    if (mdnsFound) return true;

    // 2. Secondary: UDP Broadcast
    LogService.instance.log(
      '[PROXY] mDNS yielded no response, checking UDP broadcast...',
    );
    return await _discoverViaUDP(const Duration(milliseconds: 1000));
  }

  /// Performs mDNS lookup for _wtt-proxy._tcp.local
  Future<bool> discoverViaMDNS({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final MDnsClient client = MDnsClient();
    final localIps = await _getLocalIpv4Addresses();
    try {
      await client.start();

      await for (final PtrResourceRecord ptr
          in client
              .lookup<PtrResourceRecord>(
                ResourceRecordQuery.serverPointer('_wtt-proxy._tcp.local'),
              )
              .timeout(timeout, onTimeout: (sink) => sink.close())) {
        LogService.instance.log('[PROXY] mDNS found PTR: ${ptr.domainName}');

        await for (final SrvResourceRecord srv
            in client
                .lookup<SrvResourceRecord>(
                  ResourceRecordQuery.service(ptr.domainName),
                )
                .timeout(
                  const Duration(seconds: 1),
                  onTimeout: (sink) => sink.close(),
                )) {
          LogService.instance.log(
            '[PROXY] mDNS found SRV: target=${srv.target}, port=${srv.port}',
          );

          await for (final IPAddressResourceRecord a
              in client
                  .lookup<IPAddressResourceRecord>(
                    ResourceRecordQuery.addressIPv4(srv.target),
                  )
                  .timeout(
                    const Duration(seconds: 1),
                    onTimeout: (sink) => sink.close(),
                  )) {
            final resolvedIp = a.address.address;
            if (!isLocalSelfHost(resolvedIp, localIps) &&
                !resolvedIp.startsWith('172.17.')) {
              _serverHost = resolvedIp;
              _serverHttpPort = srv.port;
              _serverHostname = srv.target;
              _serverHostsUpdates = true;

              LogService.instance.log(
                '[PROXY] ✅ Discovered via Chromecast mDNS: $_serverHost:$_serverHttpPort ($_serverHostname)',
              );

              if (_isLocalServerBound) {
                await stopLocalCompanionServer();
              }
              _setAvailability(
                StreamingServerAvailability.connectedLan,
                lanVerified: true,
              );

              await SettingsService.instance.saveStreamProxyConfig(
                host: _serverHost!,
                port: _serverHttpPort,
              );
              return true;
            }
          }
        }
      }
    } catch (e) {
      LogService.instance.log('[PROXY] mDNS discovery warning: $e');
    } finally {
      client.stop();
    }

    return false;
  }

  @visibleForTesting
  Future<bool> discoverViaUDPForTest(Duration timeout) =>
      _discoverViaUDP(timeout);

  static const updater.LanDiscoveryConfig _wttDiscoveryConfig =
      updater.LanDiscoveryConfig(
        udpPort: 8081,
        pingMessage: 'WTT_PROXY_DISCOVERY_PING',
        expectedServiceName: 'wtt-stream-proxy',
        defaultHttpPort: 8080,
      );

  Future<updater.LanProxyCandidate?> _probeLanProxy(Duration timeout) {
    return updater.discoverLanProxy(
      _wttDiscoveryConfig,
      timeout: timeout,
      discoveryAddressOverride: udpDiscoveryAddressOverride,
      udpPortOverride: udpDiscoveryPortOverride,
      localIpsProvider: localIpsProvider != null
          ? () => localIpsProvider!()
          : null,
      log: LogService.instance.log,
    );
  }

  static bool _hostsApkUpdates({Object? hasUpdates, Object? platform}) {
    if (hasUpdates == false) return false;
    if (hasUpdates != true &&
        platform?.toString().trim().toLowerCase() == 'android') {
      return false;
    }
    return true;
  }

  /// Passively discovers a LAN proxy base URL (`http://<ip>:<port>`) without
  /// enabling Home Streaming Proxy, changing [_isVerifiedOnLAN] / [_availability],
  /// mutating [_serverHost], or starting the companion app.
  Future<String?> discoverLanProxyBaseUrl({
    Duration timeout = const Duration(seconds: 2),
    bool forceProbe = false,
  }) async {
    if (lanUpdateFeedDiscoverOverride != null) {
      return await lanUpdateFeedDiscoverOverride!();
    }
    if (kIsWeb) return null;
    final isAutomatedNoOverrides =
        _isAutomatedTestBinding &&
        customHttpClient == null &&
        udpDiscoveryAddressOverride == null &&
        networkTypeProvider == null;
    if (isAutomatedNoOverrides) {
      final host = _serverHost?.trim() ?? '';
      if (host.isEmpty ||
          !_serverHostsUpdates ||
          isLocalSelfHost(host, {'127.0.0.1', 'localhost', '::1'})) {
        return null;
      }
      final port = _serverHttpPort > 0 ? _serverHttpPort : 8080;
      return updater.LanProxyCandidate(host: host, httpPort: port).baseUrl;
    }

    final transport = await _getNetworkType();
    if (transport == 'cellular' || transport == 'none') {
      return null;
    }

    final localIps = await _getLocalIpv4Addresses();
    final cachedHost = _serverHost?.trim() ?? '';
    final normalizedPort = _serverHttpPort > 0 ? _serverHttpPort : 8080;
    if (cachedHost.isNotEmpty && !isLocalSelfHost(cachedHost, localIps)) {
      final cachedBaseUrl = updater.LanProxyCandidate(
        host: cachedHost,
        httpPort: normalizedPort,
      ).baseUrl;
      if (!forceProbe && _isVerifiedOnLAN && _serverHostsUpdates) {
        return cachedBaseUrl;
      }

      if (!(_isVerifiedOnLAN && !_serverHostsUpdates)) {
        final client = customHttpClient ?? http.Client();
        try {
          final healthUrl = Uri.parse('$cachedBaseUrl/health');
          final response = await client
              .get(healthUrl)
              .timeout(const Duration(milliseconds: 600));
          if (response.statusCode == 200) {
            final data = jsonDecode(response.body);
            if (data is Map<String, dynamic> &&
                data['service'] == 'wtt-stream-proxy' &&
                _hostsApkUpdates(
                  hasUpdates: data['has_updates'],
                  platform: data['platform'],
                )) {
              return cachedBaseUrl;
            }
          }
        } catch (_) {
          // Fall through to UDP LAN discovery when cached host is unreachable.
        } finally {
          if (customHttpClient == null) {
            client.close();
          }
        }
      }
    }

    final best = await _probeLanProxy(timeout);
    if (best != null &&
        _hostsApkUpdates(
          hasUpdates: best.rawPayload['has_updates'],
          platform: best.rawPayload['platform'] ?? best.platform,
        )) {
      return best.baseUrl;
    }
    return null;
  }

  Future<bool> _discoverViaUDP(Duration timeout) async {
    final best = await _probeLanProxy(timeout);
    if (best == null) return false;

    _serverHost = best.host;
    _serverHttpPort = best.httpPort;
    _serverInstanceId = best.instanceId;
    _serverHostname = best.hostname;
    _serverHostsUpdates = _hostsApkUpdates(
      hasUpdates: best.rawPayload['has_updates'],
      platform: best.rawPayload['platform'] ?? best.platform,
    );

    LogService.instance.log(
      '[PROXY] Discovered proxy via UDP at $_serverHost:$_serverHttpPort '
      '(platform=${best.platform}, has_updates=${best.hasUpdates})',
    );

    if (_isLocalServerBound) {
      await stopLocalCompanionServer();
    }
    _setAvailability(
      StreamingServerAvailability.connectedLan,
      lanVerified: true,
    );

    await SettingsService.instance.saveStreamProxyConfig(
      host: _serverHost!,
      port: _serverHttpPort,
      instanceId: _serverInstanceId,
    );
    return true;
  }

  void _clearStaleLanAvailability() {
    if (_availability == StreamingServerAvailability.connectedLan ||
        _isVerifiedOnLAN) {
      _setAvailability(
        isLocalhostActive
            ? StreamingServerAvailability.connectedLocalhost
            : StreamingServerAvailability.notInstalled,
        lanVerified: false,
      );
    }
  }

  /// Ultra-fast LAN health probe (400ms timeout).
  /// Never clobbers an active [StreamingServerAvailability.connectedLocalhost]
  /// or [StreamingServerAvailability.installedNotRunning] state when Home LAN is unreachable.
  Future<bool> verifyOnHomeNetwork({
    Duration timeout = const Duration(milliseconds: 400),
  }) async {
    final localIps = await _getLocalIpv4Addresses();
    if (_serverHost != null && isLocalSelfHost(_serverHost, localIps)) {
      _serverHost = null;
      _serverInstanceId = null;
    }

    if (lanHealthCheckerOverride != null) {
      final reachable = await lanHealthCheckerOverride!(timeout: timeout);
      if (reachable) {
        _setAvailability(
          StreamingServerAvailability.connectedLan,
          lanVerified: true,
        );
      } else {
        _clearStaleLanAvailability();
      }
      return reachable;
    }
    if (kIsWeb) return false;
    if (_isAutomatedTestBinding && customHttpClient == null) return false;
    if (_serverHost == null || _serverHost!.isEmpty) {
      final discovered = await discoverServer();
      if (!discovered || _serverHost == null) {
        _clearStaleLanAvailability();
        return false;
      }
    }

    try {
      final url = Uri.parse('http://$_serverHost:$_serverHttpPort/health');
      final client = customHttpClient ?? http.Client();
      try {
        final response = await client.get(url).timeout(timeout);
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body) as Map<String, dynamic>;
          if (data['service'] == 'wtt-stream-proxy') {
            if (_serverInstanceId != null &&
                data['instance_id'] != _serverInstanceId) {
              LogService.instance.log('[PROXY] Server instance ID mismatch');
              _clearStaleLanAvailability();
              return false;
            }
            _serverInstanceId ??= data['instance_id'] as String?;
            _serverHostname ??= data['hostname'] as String?;
            _serverHostsUpdates = _hostsApkUpdates(
              hasUpdates: data['has_updates'],
              platform: data['platform'],
            );
            _setAvailability(
              StreamingServerAvailability.connectedLan,
              lanVerified: true,
            );
            return true;
          }
        }
      } finally {
        if (customHttpClient == null) {
          client.close();
        }
      }
    } catch (_) {}

    _clearStaleLanAvailability();
    return false;
  }

  void _setAvailability(StreamingServerAvailability next, {bool? lanVerified}) {
    final nextLan =
        lanVerified ?? (next == StreamingServerAvailability.connectedLan);
    if (_availability == next && _isVerifiedOnLAN == nextLan) return;
    _availability = next;
    _isVerifiedOnLAN = nextLan;
    notifyListeners();
  }

  Future<bool> isProxyActiveAndAvailable() async {
    if (!_isAutoDiscoveryEnabled) return false;
    return await verifyOnHomeNetwork();
  }

  VideoStreamMetadata _parseResolvePayload(String responseBody) {
    final data = jsonDecode(responseBody) as Map<String, dynamic>;
    final streamsJson = (data['videoStreams'] as List<dynamic>?) ?? [];
    final videoStreams = streamsJson.map((item) {
      final m = item as Map<String, dynamic>;
      return YtStreamInfo(m['height'] as int, m['url'] as String);
    }).toList();

    final audioUrl = data['audioUrl'] as String?;
    final headersMap = (data['httpHeaders'] as Map<String, dynamic>?) ?? {};
    final httpHeaders = headersMap.map((k, v) => MapEntry(k, v.toString()));
    final isLive = data['isLive'] == true;

    return VideoStreamMetadata(
      videoStreams: videoStreams,
      audioUrl: audioUrl,
      httpHeaders: httpHeaders,
      isLive: isLive,
    );
  }

  Uri _buildResolveUri(
    String host,
    String youtubeId, {
    bool forceRefresh = false,
    int? startSq,
  }) {
    final queryParams = <String, String>{};
    if (forceRefresh) queryParams['refresh'] = '1';
    if (startSq != null && startSq >= 0) queryParams['start_sq'] = '$startSq';
    return Uri.parse(
      'http://$host/api/resolve/$youtubeId',
    ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);
  }

  Future<VideoStreamMetadata> resolveFromProxy(
    String youtubeId, {
    int? startSq,
  }) async {
    // 1. Primary: Resolve via proxy relay endpoint (/api/resolve/) to get proxy-relayed stream URLs!
    // This avoids GoogleVideo IP-pinning HTTP 403 Forbidden errors on mobile devices.
    final url = _buildResolveUri(
      '$_serverHost:$_serverHttpPort',
      youtubeId,
      startSq: startSq,
    );
    LogService.instance.log(
      '[PROXY] Resolving stream via proxy relay endpoint: $url',
    );

    try {
      final httpClient = customHttpClient;
      final response = httpClient != null
          ? await httpClient.get(url).timeout(const Duration(seconds: 10))
          : await http.get(url).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final metadata = _parseResolvePayload(response.body);
        LogService.instance.log(
          '[PROXY] Successfully resolved ${metadata.videoStreams.length} proxy-relayed streams for $youtubeId',
        );
        return metadata;
      }
    } catch (e) {
      LogService.instance.log('[PROXY] Warning resolving via /api/resolve: $e');
    }

    // 2. Fallback: Fetch raw manifest pass-through
    final manifestUrl = Uri.parse(
      'http://$_serverHost:$_serverHttpPort/api/manifest/$youtubeId',
    );
    LogService.instance.log(
      '[PROXY] Fallback fetching raw manifest: $manifestUrl',
    );

    final httpClient = customHttpClient;
    final response = httpClient != null
        ? await httpClient.get(manifestUrl).timeout(const Duration(seconds: 10))
        : await http.get(manifestUrl).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception(
        'Proxy returned status ${response.statusCode}: ${response.body}',
      );
    }

    final rawManifest = jsonDecode(response.body) as Map<String, dynamic>;
    return LinuxYtDlpService.parseManifest(rawManifest);
  }

  Future<VideoStreamMetadata> resolveViaStreamProxy(
    String youtubeId, {
    String? hostOverride,
    bool forceRefresh = false,
    int? startSq,
  }) async {
    final host = hostOverride ?? '$_serverHost:$_serverHttpPort';
    final url = _buildResolveUri(
      host,
      youtubeId,
      forceRefresh: forceRefresh,
      startSq: startSq,
    );
    LogService.instance.log(
      '[PROXY] Resolving stream via proxy relay endpoint: $url',
    );

    final httpClient = customHttpClient;
    final response = httpClient != null
        ? await httpClient.get(url).timeout(const Duration(seconds: 10))
        : await http.get(url).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception(
        'Proxy returned status ${response.statusCode}: ${response.body}',
      );
    }

    final metadata = _parseResolvePayload(response.body);
    LogService.instance.log(
      '[PROXY] Successfully resolved ${metadata.videoStreams.length} proxy-relayed streams for $youtubeId',
    );
    return metadata;
  }

  Future<bool> isLocalhostServerRunning() async {
    if (localhostHealthChecker != null) {
      return await localhostHealthChecker!();
    }
    if (_isAutomatedTestBinding) return false;
    final client = customHttpClient ?? http.Client();
    try {
      final port = effectiveLocalPort;
      final resp = await client
          .get(Uri.parse('http://127.0.0.1:$port/health'))
          .timeout(const Duration(milliseconds: 1500));
      if (resp.statusCode != 200) return false;
      final data = jsonDecode(resp.body);
      return data is Map<String, dynamic> &&
          data['service'] == 'wtt-stream-proxy';
    } catch (_) {
      return false;
    } finally {
      if (customHttpClient == null) {
        client.close();
      }
    }
  }

  Future<String> _getNetworkType() async {
    if (networkTypeProvider != null) {
      return (await networkTypeProvider!()).trim().toLowerCase();
    }
    if (!isAndroidPlatform) return 'wifi';
    try {
      return (await _settingsChannel.invokeMethod<String>(
            'getNetworkType',
          ))?.trim().toLowerCase() ??
          'none';
    } catch (_) {
      return 'none';
    }
  }

  Future<String> _startBoundLocalServer() async {
    if (bindLocalServerStarter != null) {
      return await bindLocalServerStarter!();
    }
    if (!isAndroidPlatform) return 'FAILED';
    try {
      return (await _settingsChannel.invokeMethod<String>(
            'startBoundLocalServer',
          )) ??
          'FAILED';
    } catch (e) {
      LogService.instance.log('[PROXY] startBoundLocalServer failed: $e');
      return 'FAILED';
    }
  }

  Future<void> stopLocalCompanionServer() async {
    if (!_isLocalServerBound &&
        _availability != StreamingServerAvailability.connectedLocalhost &&
        _availability != StreamingServerAvailability.startingLocalhost) {
      return;
    }
    _isLocalServerBound = false;
    try {
      if (bindLocalServerStopper != null) {
        await bindLocalServerStopper!();
      } else if (isAndroidPlatform) {
        await _settingsChannel.invokeMethod<bool>('stopBoundLocalServer');
      }
    } catch (e) {
      LogService.instance.log('[PROXY] stopLocalCompanionServer warning: $e');
    }
    if (_availability == StreamingServerAvailability.connectedLocalhost ||
        _availability == StreamingServerAvailability.startingLocalhost) {
      _setAvailability(
        StreamingServerAvailability.installedNotRunning,
        lanVerified: false,
      );
    }
  }

  void onNetworkChanged(String transport) {
    LogService.instance.log('[PROXY] Network transport changed: $transport');
    _networkDebounceTimer?.cancel();
    if (!_isAutoDiscoveryEnabled) return;
    if (_isAppInBackground) {
      LogService.instance.log(
        '[PROXY] Skipping background auto-switch ($transport); will re-evaluate on resume',
      );
      return;
    }
    _networkDebounceTimer = Timer(const Duration(milliseconds: 400), () {
      if (_isAppInBackground) return;
      unawaited(ensureBestServer());
    });
  }

  void onAppLifecycleStateChanged(AppLifecycleState state) {
    if (AppUpdateService.isPlayStoreBuild) return;
    if (state == AppLifecycleState.detached) {
      _isAppInBackground = true;
      _backgroundStopTimer?.cancel();
      _backgroundStopTimer = null;
      unawaited(stopLocalCompanionServer());
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _isAppInBackground = true;
      if (_isLocalServerBound) {
        _backgroundStopTimer?.cancel();
        _backgroundStopTimer = Timer(backgroundStopGraceDuration, () {
          LogService.instance.log(
            '[PROXY] Background grace elapsed; stopping bound local server',
          );
          unawaited(stopLocalCompanionServer());
        });
      }
      return;
    }
    if (state == AppLifecycleState.resumed) {
      _isAppInBackground = false;
      _backgroundStopTimer?.cancel();
      _backgroundStopTimer = null;
      if (_isAutoDiscoveryEnabled) {
        unawaited(ensureBestServer());
      }
    }
  }

  /// Resolves and starts the best available streaming server (Home LAN proxy on
  /// Wi-Fi/Ethernet, or silent background local companion server on Android when
  /// away from Home LAN). Coalesces concurrent callers while upgrading a passive
  /// in-flight probe when an auto-start caller arrives.
  Future<StreamingServerAvailability> ensureBestServer({
    bool allowAutoStartLocal = true,
  }) async {
    if (AppUpdateService.isPlayStoreBuild) {
      return StreamingServerAvailability.notInstalled;
    }
    final existing = _inFlightEnsure;
    if (existing != null) {
      final existingAutoStart = _inFlightAllowsAutoStart;
      final result = await existing;
      if (allowAutoStartLocal &&
          !existingAutoStart &&
          result == StreamingServerAvailability.installedNotRunning) {
        return ensureBestServer(allowAutoStartLocal: true);
      }
      return result;
    }
    _inFlightAllowsAutoStart = allowAutoStartLocal;
    final future = _runEnsureBestServer(
      allowAutoStartLocal: allowAutoStartLocal,
    );
    _inFlightEnsure = future;
    future.whenComplete(() {
      if (identical(_inFlightEnsure, future)) {
        _inFlightEnsure = null;
        _inFlightAllowsAutoStart = false;
      }
    });
    return future;
  }

  Future<StreamingServerAvailability> _runEnsureBestServer({
    required bool allowAutoStartLocal,
  }) async {
    final isAutomatedNoOverrides =
        _isAutomatedTestBinding &&
        lanHealthCheckerOverride == null &&
        lanDiscoverOverride == null &&
        networkTypeProvider == null &&
        localhostHealthChecker == null &&
        serverInstalledChecker == null &&
        bindLocalServerStarter == null;
    if (isAutomatedNoOverrides) {
      return _availability;
    }

    if (!_isAutoDiscoveryEnabled) {
      if (await isLocalhostServerRunning()) {
        _setAvailability(
          StreamingServerAvailability.connectedLocalhost,
          lanVerified: false,
        );
        return StreamingServerAvailability.connectedLocalhost;
      }
      final fallback =
          (isAndroidPlatform && await isServerCompanionAppInstalled())
          ? StreamingServerAvailability.installedNotRunning
          : StreamingServerAvailability.notInstalled;
      _setAvailability(fallback, lanVerified: false);
      return fallback;
    }

    if (!hasActiveStreamingServer) {
      _setAvailability(
        StreamingServerAvailability.checking,
        lanVerified: false,
      );
    }

    final localIps = await _getLocalIpv4Addresses();
    if (_serverHost != null && isLocalSelfHost(_serverHost, localIps)) {
      _serverHost = null;
      _serverInstanceId = null;
    }

    final transport = await _getNetworkType();

    // 1. Check cached LAN host first if present (fast timeout); skip broadcast discovery on cellular/none.
    bool lanReachable = false;
    final canReachLan = transport != 'cellular' && transport != 'none';
    if (canReachLan ||
        (_serverHost != null &&
            _serverHost!.isNotEmpty &&
            transport != 'none')) {
      if (_serverHost != null && _serverHost!.isNotEmpty) {
        lanReachable = await verifyOnHomeNetwork(
          timeout: const Duration(milliseconds: 800),
        );
      }
      if (!lanReachable && canReachLan) {
        final discovered = await discoverServer();
        if (discovered) {
          lanReachable = await verifyOnHomeNetwork(
            timeout: const Duration(milliseconds: 800),
          );
        }
      }
    }

    if (lanReachable) {
      if (_isLocalServerBound) {
        await stopLocalCompanionServer();
      }
      _setAvailability(
        StreamingServerAvailability.connectedLan,
        lanVerified: true,
      );
      return StreamingServerAvailability.connectedLan;
    }

    // 2. Away from Home LAN: check or silently start on-device companion server on Android.
    if (!isAndroidPlatform) {
      _setAvailability(
        StreamingServerAvailability.notInstalled,
        lanVerified: false,
      );
      return StreamingServerAvailability.notInstalled;
    }

    if (await isLocalhostServerRunning()) {
      _setAvailability(
        StreamingServerAvailability.connectedLocalhost,
        lanVerified: false,
      );
      return StreamingServerAvailability.connectedLocalhost;
    }

    if (!(await isServerCompanionAppInstalled())) {
      _setAvailability(
        StreamingServerAvailability.notInstalled,
        lanVerified: false,
      );
      return StreamingServerAvailability.notInstalled;
    }

    if (!allowAutoStartLocal || _isAppInBackground) {
      _setAvailability(
        StreamingServerAvailability.installedNotRunning,
        lanVerified: false,
      );
      return StreamingServerAvailability.installedNotRunning;
    }

    _setAvailability(
      StreamingServerAvailability.startingLocalhost,
      lanVerified: false,
    );
    final bindOutcome = await _startBoundLocalServer();
    if (bindOutcome != 'BOUND') {
      LogService.instance.log(
        '[PROXY] Bound local server start outcome=$bindOutcome',
      );
      _setAvailability(
        StreamingServerAvailability.installedNotRunning,
        lanVerified: false,
      );
      return StreamingServerAvailability.installedNotRunning;
    }

    _isLocalServerBound = true;
    if (_isAppInBackground) {
      LogService.instance.log(
        '[PROXY] App moved to background during local bind; unbinding immediately',
      );
      await stopLocalCompanionServer();
      _setAvailability(
        StreamingServerAvailability.installedNotRunning,
        lanVerified: false,
      );
      return StreamingServerAvailability.installedNotRunning;
    }
    final deadline = DateTime.now().add(localStartTimeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(localStartPollInterval);
      if (!_isLocalServerBound) {
        return _availability;
      }
      if (await isLocalhostServerRunning()) {
        _setAvailability(
          StreamingServerAvailability.connectedLocalhost,
          lanVerified: false,
        );
        return StreamingServerAvailability.connectedLocalhost;
      }
    }

    LogService.instance.log(
      '[PROXY] Timed out waiting for bound local server on 127.0.0.1',
    );
    await stopLocalCompanionServer();
    _setAvailability(
      StreamingServerAvailability.installedNotRunning,
      lanVerified: false,
    );
    return StreamingServerAvailability.installedNotRunning;
  }

  Future<AppVersionDetails?> getServerVersionDetails() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      const channel = MethodChannel('wtt/settings');
      final res = await channel.invokeMethod<Map<dynamic, dynamic>>(
        'getServerVersionDetails',
      );
      if (res != null) {
        final versionName = res['versionName']?.toString() ?? '1.0.0';
        String buildNumber = res['buildNumber']?.toString() ?? '';
        final installTimestamp = res['installTimestamp']?.toString() ?? '';

        String formatted = AppVersionDetails.formatEpochTimestamp(buildNumber);
        if (formatted.isEmpty && installTimestamp.isNotEmpty) {
          formatted = AppVersionDetails.formatEpochTimestamp(installTimestamp);
          if (buildNumber == '1' || buildNumber.isEmpty) {
            buildNumber = installTimestamp;
          }
        }

        return AppVersionDetails(
          versionName: versionName,
          buildNumber: buildNumber,
          formattedBuildTime: formatted,
        );
      }
    } catch (_) {}
    return null;
  }

  Future<bool> isServerCompanionAppInstalled() async {
    if (serverInstalledChecker != null) {
      return await serverInstalledChecker!();
    }
    if (!isAndroidPlatform) return false;
    try {
      return await _settingsChannel.invokeMethod<bool>('isServerInstalled') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> launchServerCompanionApp() async {
    if (!isAndroidPlatform) return false;
    try {
      return await _settingsChannel.invokeMethod<bool>('launchServerApp') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<StreamingServerAvailability> checkServerStatus({
    bool allowAutoStartLocal = false,
  }) async {
    return await ensureBestServer(allowAutoStartLocal: allowAutoStartLocal);
  }

  /// Direct proxy APK URL only when Home LAN proxy is verified on non–Play Store builds.
  String? getProxyServerApkDownloadUrl() {
    if (AppUpdateService.isPlayStoreBuild) return null;
    if (_availability != StreamingServerAvailability.connectedLan &&
        !_isVerifiedOnLAN) {
      return null;
    }
    final host = _serverHost?.trim() ?? '';
    if (host.isEmpty || host == '127.0.0.1' || host == 'localhost') {
      return null;
    }
    final port = _serverHttpPort > 0 ? _serverHttpPort : 8080;
    return 'http://$host:$port/download/wtt-server.apk';
  }

  String getServerInstallGuideUrl() => AppUpdateService.releasesPageUrl;

  String getServerDownloadUrl() {
    return getProxyServerApkDownloadUrl() ?? getServerInstallGuideUrl();
  }

  void setAutoDiscoveryEnabled(bool enabled) {
    _isAutoDiscoveryEnabled = enabled;
    SettingsService.instance.saveStreamProxyEnabled(enabled);
    if (enabled) {
      notifyListeners();
      unawaited(ensureBestServer());
    } else {
      _isVerifiedOnLAN = false;
      _availability = isLocalhostActive
          ? StreamingServerAvailability.connectedLocalhost
          : StreamingServerAvailability.notInstalled;
      notifyListeners();
    }
  }
}
