import 'stream_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef ServerLogCallback = void Function(String message);

class CachedStream {
  final String directUrl;
  final DateTime expiresAt;
  final DateTime extractedAt;
  CachedStream(this.directUrl, this.expiresAt, {DateTime? extractedAt})
      : extractedAt = extractedAt ?? DateTime.now();
}

class CachedManifest {
  final Map<String, dynamic> data;
  final DateTime expiresAt;
  final DateTime extractedAt;
  CachedManifest(this.data, this.expiresAt, {DateTime? extractedAt})
      : extractedAt = extractedAt ?? DateTime.now();
}

class WttStreamingServer {
  static final RegExp _validVideoIdPattern = RegExp(r'^[A-Za-z0-9_-]{3,64}$');
  static bool isValidVideoId(String videoId) => _validVideoIdPattern.hasMatch(videoId);

  static final RegExp _validDownloadFilenamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*\.apk$');
  static bool isValidDownloadFilename(String filename) =>
      _validDownloadFilenamePattern.hasMatch(filename) && !filename.contains('..');

  final int httpPort;
  final int udpPort;
  final String? cookiesPath;
  final String instanceId;
  final String hostname;
  final Future<Map<String, dynamic>> Function(String videoId)? manifestExtractorOverride;
  final Future<ProcessResult> Function(String executable, List<String> arguments)? processRunnerOverride;
  final List<String>? binDirsOverride;
  final bool? isAndroidOverride;
  final Duration transientRetryDelay;
  final Duration freshStreamWindow;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);

  final Map<String, CachedStream> _streamCache = {};
  final Map<String, CachedManifest> _manifestCache = {};
  final Map<String, _CachedHlsPlaylist> _livePlaylistCache = {};
  final Map<String, _CachedEarliestSq> _liveEarliestSqCache = {};
  final ServerLogCallback? logCallback;
  final List<String> _logs = [];

  void _log(String msg) {
    final now = DateTime.now().toIso8601String().substring(11, 19);
    final entry = '[$now] $msg';
    _logs.add(entry);
    if (_logs.length > 200) _logs.removeAt(0);
    logCallback?.call(entry);
    print(msg);
  }

  WttStreamingServer({
    this.httpPort = 8080,
    this.udpPort = 8081,
    this.cookiesPath,
    String? instanceId,
    String? hostname,
    this.manifestExtractorOverride,
    this.processRunnerOverride,
    this.binDirsOverride,
    this.isAndroidOverride,
    this.logCallback,
    this.transientRetryDelay = const Duration(milliseconds: 1500),
    this.freshStreamWindow = const Duration(seconds: 15),
  })  : instanceId = instanceId ?? _generateInstanceId(),
        hostname = hostname ?? Platform.localHostname;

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

  static String _generateInstanceId() {
    final rand = Random();
    final bytes = List<int>.generate(8, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> start() async {
    // 1. Start HTTP Server
    _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, httpPort, shared: true);
    _httpServer!.listen(_handleHttpRequest);
    _log('🚀 [WTT_SERVER] HTTP stream proxy listening on http://0.0.0.0:$httpPort');

    // 2. Start UDP Discovery & Broadcast
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen(_handleUdpPacket);
      _log('📡 [WTT_SERVER] UDP discovery listener active on port $udpPort');

      // Periodic broadcast beacon every 3s
      _beaconTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        _broadcastDiscoveryBeacon();
      });
    } catch (e) {
      _log('⚠️ [WTT_SERVER] Failed to bind UDP discovery port $udpPort: $e');
    }
  }

  Future<void> stop() async {
    _beaconTimer?.cancel();
    _udpSocket?.close();
    await _httpServer?.close(force: true);
    _httpClient.close(force: true);
    print('🛑 [WTT_SERVER] Server stopped gracefully.');
  }

  bool get _isAndroidHost => isAndroidOverride ?? Platform.isAndroid;

  Map<String, dynamic> _discoveryPayload() => {
        'service': 'wtt-stream-proxy',
        'instance_id': instanceId,
        'hostname': hostname,
        'http_port': httpPort,
        'platform': _isAndroidHost ? 'android' : Platform.operatingSystem,
        'has_updates': _hasLocalUpdateApks(),
      };

  void _broadcastDiscoveryBeacon() {
    if (_udpSocket == null) return;
    try {
      final bytes = utf8.encode(jsonEncode(_discoveryPayload()));
      _udpSocket!.send(bytes, InternetAddress('255.255.255.255'), udpPort);
    } catch (_) {}
  }

  void _handleUdpPacket(RawSocketEvent event) {
    if (event == RawSocketEvent.read && _udpSocket != null) {
      final dg = _udpSocket!.receive();
      if (dg != null) {
        final message = utf8.decode(dg.data).trim();
        if (message == 'WTT_PROXY_DISCOVERY_PING') {
          _udpSocket!.send(utf8.encode(jsonEncode(_discoveryPayload())), dg.address, dg.port);
        }
      }
    }
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    // CORS headers
    req.response.headers.set('Access-Control-Allow-Origin', '*');
    req.response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    req.response.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type, Accept');

    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    _log('📥 ${req.method} ${req.uri.path} from ${req.connectionInfo?.remoteAddress.address ?? "unknown"}');
    try {
      if (path == '/health') {
        await _handleHealth(req);
      } else if (path == '/api/logs') {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'logs': _logs}));
        await req.response.close();
        return;
      } else if (path.startsWith('/api/manifest/')) {
        final videoId = path.substring('/api/manifest/'.length).trim();
        await _handleManifest(req, videoId);
      } else if (path.startsWith('/api/resolve/')) {
        final videoId = path.substring('/api/resolve/'.length).trim();
        await _handleResolve(req, videoId);
      } else if (path == '/api/updates/latest') {
        await _handleUpdatesFeed(req);
      } else if (path.startsWith('/download/')) {
        final filename = path.substring('/download/'.length).trim();
        await _handleDownload(req, filename);
      } else if (path.startsWith('/stream/')) {
        final videoId = path.substring('/stream/'.length).trim();
        final itag = req.uri.queryParameters['itag'] ?? req.uri.queryParameters['format'] ?? '';
        await _handleStream(req, videoId, itag);
      } else if (path.startsWith('/hls/')) {
        final rest = path.substring('/hls/'.length).split('/');
        if (rest.length == 2 && rest[0].isNotEmpty && rest[1].isNotEmpty) {
          final videoId = rest[0].trim();
          final itag = rest[1].replaceAll(RegExp(r'\.m3u8$'), '').trim();
          await _handleLiveHlsPlaylist(req, videoId, itag);
        } else {
          req.response.statusCode = HttpStatus.badRequest;
          req.response.write('Invalid /hls/ path');
          await req.response.close();
        }
      } else if (path.startsWith('/dash_hls/')) {
        final rest = path.substring('/dash_hls/'.length).split('/');
        if (rest.length == 2 && rest[0].isNotEmpty && rest[1].isNotEmpty) {
          final videoId = rest[0].trim();
          final itag = rest[1].replaceAll(RegExp(r'\.m3u8$'), '').trim();
          await _handleDashHlsPlaylist(req, videoId, itag);
        } else {
          req.response.statusCode = HttpStatus.badRequest;
          req.response.write('Invalid /dash_hls/ path');
          await req.response.close();
        }
      } else if (path.startsWith('/dash_seg/')) {
        final rest = path.substring('/dash_seg/'.length).split('/');
        final segVid = rest.length == 3 ? rest[0].trim() : '';
        final segItag = rest.length == 3 ? rest[1].trim() : '';
        final sq = rest.length == 3 ? int.tryParse(rest[2].split('.').first) : null;
        if (segVid.isNotEmpty && segItag.isNotEmpty && sq != null && sq >= 0) {
          await _handleDashSegment(req, segVid, segItag, sq);
        } else {
          req.response.statusCode = HttpStatus.badRequest;
          req.response.write('Invalid /dash_seg/ path');
          await req.response.close();
        }
      } else {
        req.response.statusCode = HttpStatus.notFound;
        req.response.write('Not Found');
        await req.response.close();
      }
    } catch (e, stack) {
      print('❌ [WTT_SERVER] Error handling ${req.method} $path: $e\n$stack');
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        req.response.write(jsonEncode({'error': e.toString()}));
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> _rejectInvalidVideoId(HttpRequest req) async {
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.badRequest;
    req.response.write(jsonEncode({'error': 'invalid video_id'}));
    await req.response.close();
  }

  Future<void> _handleHealth(HttpRequest req) async {
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    final payload = {
      'status': 'ok',
      'version': '2.0.0',
      ..._discoveryPayload(),
    };
    req.response.write(jsonEncode(payload));
    await req.response.close();
  }

  Future<void> _handleManifest(HttpRequest req, String videoId) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }

    final manifest = await _getOrExtractManifest(videoId);
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    req.response.write(jsonEncode(manifest));
    await req.response.close();
  }

  Future<void> _handleResolve(HttpRequest req, String videoId) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }

    if (req.uri.queryParameters['refresh'] == '1') {
      _streamCache.removeWhere((k, _) => k.startsWith('$videoId:'));
      _manifestCache.remove(videoId);
      _livePlaylistCache.removeWhere((k, _) => k.startsWith('$videoId:'));
      _liveEarliestSqCache.remove(videoId);
    }

    final manifest = await _getOrExtractManifest(videoId);
    final formats = (manifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
    final bool isLive = manifest['is_live'] == true || manifest['live_status'] == 'is_live';
    int? startSq = int.tryParse(req.uri.queryParameters['start_sq'] ?? '');
    if (startSq == null) {
      final startSec = int.tryParse(req.uri.queryParameters['start_seconds'] ?? '');
      if (startSec != null && startSec >= 0) {
        startSq = startSec ~/ 5;
      }
    }

    final host = req.headers.value('host') ?? '127.0.0.1:$httpPort';
    final scheme = req.uri.scheme.isNotEmpty ? req.uri.scheme : 'http';
    final baseUrl = '$scheme://$host';

    // 1. Cache all direct format URLs
    _cacheManifestStreams(
      videoId,
      manifest,
      extractedAt: _manifestCache[videoId]?.extractedAt,
    );

    const policy = StreamPolicy();

    bool isHlsFormat(Map<String, dynamic> f) {
      final protocol = (f['protocol'] ?? '').toString().toLowerCase();
      final url = (f['url'] ?? '').toString().toLowerCase();
      return protocol.contains('m3u8') || url.contains('manifest.googlevideo.com');
    }

    bool isDashSegmentedFormat(Map<String, dynamic> f) {
      final protocol = (f['protocol'] ?? '').toString().toLowerCase();
      final frags = f['fragments'];
      return protocol == 'http_dash_segments' && frags is List && frags.isNotEmpty;
    }

    int codecPriority(String vcodec) {
      final v = vcodec.toLowerCase();
      for (int i = 0; i < policy.codecPriority.length; i++) {
        if (v.startsWith(policy.codecPriority[i])) return i + 1;
      }
      return policy.codecPriority.length + 1;
    }

    // Filter out blocked itags (such as format 299 which causes aggressive IP pinning / 403 on mobile)
    var playableVideoFormats = formats.where((f) {
      final fId = (f['format_id'] ?? '').toString();
      final height = (f['height'] as num?)?.toInt() ?? 0;
      final url = (f['url'] ?? '').toString();
      final vcodec = (f['vcodec'] ?? 'none').toString();

      if (height <= 0 || url.isEmpty || fId.startsWith('sb') || vcodec == 'none') return false;
      if (policy.blockedItags.contains(fId)) return false;
      return true;
    }).toList();

    // Fallback if all video formats were blocked
    if (playableVideoFormats.isEmpty) {
      playableVideoFormats = formats.where((f) {
        final fId = (f['format_id'] ?? '').toString();
        final height = (f['height'] as num?)?.toInt() ?? 0;
        final url = (f['url'] ?? '').toString();
        final vcodec = (f['vcodec'] ?? 'none').toString();
        return height > 0 && url.isNotEmpty && !fId.startsWith('sb') && vcodec != 'none';
      }).toList();
    }

    // Select best video stream per resolution
    final Map<int, Map<String, dynamic>> heightMap = {};
    for (final f in playableVideoFormats) {
      final height = (f['height'] as num?)?.toInt() ?? 0;
      final existing = heightMap[height];

      if (existing == null) {
        heightMap[height] = f;
      } else {
        final isHls = isHlsFormat(f);
        final existingIsHls = isHlsFormat(existing);
        final fId = (f['format_id'] ?? '').toString();
        final existingId = (existing['format_id'] ?? '').toString();

        if (isHls && !existingIsHls) {
          heightMap[height] = f;
        } else if (isHls && existingIsHls) {
          bool isPrefHls(String id) =>
              policy.preferredHlsLiveItags.contains(id) || policy.preferredHlsVodItags.contains(id);
          final prefF = isPrefHls(fId);
          final prefE = isPrefHls(existingId);
          final cP = codecPriority((f['vcodec'] ?? '').toString());
          final existingCP = codecPriority((existing['vcodec'] ?? '').toString());
          if ((prefF && !prefE) || (prefF == prefE && cP < existingCP)) {
            heightMap[height] = f;
          }
        } else if (!isHls && !existingIsHls) {
          // Compare codec priority (AVC > VP9 > AV1)
          final cP = codecPriority((f['vcodec'] ?? '').toString());
          final existingCP = codecPriority((existing['vcodec'] ?? '').toString());
          if (cP < existingCP) {
            heightMap[height] = f;
          }
        }
      }
    }

    final sortedHeights = heightMap.keys.toList()..sort((a, b) => b.compareTo(a));
    final bool topIsHls = sortedHeights.isNotEmpty && isHlsFormat(heightMap[sortedHeights.first]!);

    // Extract audio streams (allowing yt-dlp HLS playlists whose acodec is null/'unknown', filtering DRC)
    bool isPlayableAudio(Map<String, dynamic> f) {
      final vcodec = (f['vcodec'] ?? 'none').toString();
      final rawAcodec = f['acodec']?.toString();
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (vcodec != 'none' || url.isEmpty || fId.startsWith('sb')) return false;
      final isLiveAudio = policy.liveAudioItags.contains(fId);
      if (rawAcodec == 'none' && !isLiveAudio) return false;
      if (rawAcodec == null && !isLiveAudio && !isHlsFormat(f)) return false;
      return true;
    }

    var audioFormats = formats.where((f) {
      if (!isPlayableAudio(f)) return false;
      final fId = (f['format_id'] ?? '').toString();
      if (policy.excludeDrc && fId.contains('drc')) return false;
      return true;
    }).toList();

    if (audioFormats.isEmpty) {
      audioFormats = formats.where(isPlayableAudio).toList();
    }

    Map<String, dynamic>? bestAudio;
    if (topIsHls) {
      // Prioritize HLS audio in policy order (234 before 233)
      for (final prefId in policy.liveAudioItags) {
        final match = audioFormats.where((f) => (f['format_id'] ?? '').toString() == prefId);
        if (match.isNotEmpty) {
          bestAudio = match.first;
          break;
        }
      }
    }

    if (bestAudio == null && audioFormats.isNotEmpty) {
      // Prioritize dashAudioItags (140, 251) sorted by ABR descending
      audioFormats.sort((a, b) {
        final fIdA = (a['format_id'] ?? '').toString();
        final fIdB = (b['format_id'] ?? '').toString();
        final isPrefA = policy.dashAudioItags.contains(fIdA);
        final isPrefB = policy.dashAudioItags.contains(fIdB);
        if (isPrefA && !isPrefB) return -1;
        if (!isPrefA && isPrefB) return 1;

        final abrA = (a['abr'] as num?)?.toDouble() ?? 0.0;
        final abrB = (b['abr'] as num?)?.toDouble() ?? 0.0;
        return abrB.compareTo(abrA);
      });
      bestAudio = audioFormats.first;
    }

    final List<Map<String, dynamic>> videoStreams = [];

    for (final h in sortedHeights) {
      final f = heightMap[h]!;
      final fId = f['format_id']?.toString() ?? '';
      final url = f['url']?.toString() ?? '';

      String streamUrl = url;
      if (isDashSegmentedFormat(f) && fId.isNotEmpty) {
        streamUrl = '$baseUrl/dash_hls/$videoId/$fId.m3u8';
      } else if (isLive && startSq != null && startSq >= 0 && fId.isNotEmpty && isHlsFormat(f)) {
        streamUrl = '$baseUrl/hls/$videoId/$fId.m3u8?start_sq=$startSq';
      } else if (!isHlsFormat(f)) {
        streamUrl = '$baseUrl/stream/$videoId?itag=$fId';
      }

      videoStreams.add({
        'height': h,
        'url': streamUrl,
      });
    }

    String audioUrl = '';
    final topIsMuxedHls = sortedHeights.isNotEmpty &&
        (heightMap[sortedHeights.first]!['acodec']?.toString() ?? 'none') != 'none' &&
        (heightMap[sortedHeights.first]!['acodec']?.toString() ?? '').isNotEmpty;

    if (!topIsMuxedHls && bestAudio != null) {
      final bUrl = bestAudio['url']?.toString() ?? '';
      final bId = bestAudio['format_id']?.toString() ?? '';

      if (isDashSegmentedFormat(bestAudio) && bId.isNotEmpty) {
        audioUrl = '$baseUrl/dash_hls/$videoId/$bId.m3u8';
      } else if (isLive && startSq != null && startSq >= 0 && bId.isNotEmpty && isHlsFormat(bestAudio)) {
        audioUrl = '$baseUrl/hls/$videoId/$bId.m3u8?start_sq=$startSq';
      } else if (isHlsFormat(bestAudio)) {
        audioUrl = bUrl;
      } else {
        audioUrl = '$baseUrl/stream/$videoId?itag=$bId';
      }
    }

    final response = {
      'youtubeId': videoId,
      'isLive': isLive,
      'videoStreams': videoStreams,
      'audioUrl': audioUrl,
      'httpHeaders': {
        'User-Agent':
            'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      },
    };

    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    req.response.write(jsonEncode(response));
    await req.response.close();
  }

  static const String _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  Future<HttpClientResponse> _openUpstreamGet(String url, String? clientRange) async {
    final upstreamReq = await _httpClient.openUrl('GET', Uri.parse(url));
    if (clientRange != null && clientRange.isNotEmpty) {
      upstreamReq.headers.set('Range', clientRange);
    }
    upstreamReq.headers.set('User-Agent', _desktopUserAgent);
    upstreamReq.headers.set('Referer', 'https://www.youtube.com/');
    return await upstreamReq.close();
  }

  Future<void> _pipeUpstreamResponse(HttpRequest req, HttpClientResponse upstreamResp) async {
    req.response.statusCode = upstreamResp.statusCode;
    for (final h in ['content-range', 'content-length', 'content-type', 'accept-ranges']) {
      final val = upstreamResp.headers.value(h);
      if (val != null && val.isNotEmpty) {
        req.response.headers.set(h, val);
      }
    }
    try {
      await req.response.addStream(upstreamResp);
    } catch (_) {
      // Client may abort mid-transfer when seeking across segments.
    }
    try {
      await req.response.close();
    } catch (_) {}
  }

  Future<void> _handleStream(HttpRequest req, String videoId, String itag) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }
    if (itag.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write('missing itag');
      await req.response.close();
      return;
    }

    final cacheKey = '$videoId:$itag';
    CachedStream? item = _streamCache[cacheKey];

    if (item == null || DateTime.now().isAfter(item.expiresAt)) {
      // Re-populate cache from manifest
      final manifest = await _getOrExtractManifest(videoId);
      item = _cacheManifestStreams(
        videoId,
        manifest,
        targetItag: itag,
        extractedAt: _manifestCache[videoId]?.extractedAt,
      );
    }

    if (item == null || item.directUrl.isEmpty) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('stream format $itag not found');
      await req.response.close();
      return;
    }

    final clientRange = req.headers.value('range');

    Future<HttpClientResponse> fetchFromUrl(String url) => _openUpstreamGet(url, clientRange);

    Future<void> drainQuietly(HttpClientResponse r) async {
      try {
        await r.drain<void>();
      } catch (_) {}
    }

    var upstreamResp = await fetchFromUrl(item.directUrl);

    // 1. Transient 403 backoff on newly-extracted URLs (e.g. pre-roll ad gate ~2-5s):
    // Retrying the same URL preserves its session instead of minting another cold 403 URL.
    if (upstreamResp.statusCode == HttpStatus.forbidden &&
        DateTime.now().difference(item.extractedAt) < freshStreamWindow) {
      for (int attempt = 1; attempt <= 2; attempt++) {
        await drainQuietly(upstreamResp);
        _log('⏳ [WTT_SERVER] Transient 403 on fresh URL for $videoId:$itag (retry $attempt/2 in ${transientRetryDelay.inMilliseconds}ms)...');
        await Future.delayed(transientRetryDelay);
        upstreamResp = await fetchFromUrl(item.directUrl);
        if (upstreamResp.statusCode != HttpStatus.forbidden) break;
      }
    }

    // 2. Persistent 403 Forbidden / 410 Gone Self-Healing Retry:
    // If GoogleVideo expired or still rejected the URL, evict cache, re-extract fresh manifest, and retry.
    if (upstreamResp.statusCode == HttpStatus.forbidden || upstreamResp.statusCode == HttpStatus.gone) {
      final failedStatus = upstreamResp.statusCode;
      _log('⚠️ [WTT_SERVER] Upstream returned $failedStatus for $videoId:$itag. Evicting cache and re-extracting...');
      await drainQuietly(upstreamResp);
      _streamCache.remove(cacheKey);
      _streamCache.remove('$videoId:$itag');
      _manifestCache.remove(videoId);

      final freshManifest = await _getOrExtractManifest(videoId);
      final freshItem = _cacheManifestStreams(
        videoId,
        freshManifest,
        targetItag: itag,
        extractedAt: _manifestCache[videoId]?.extractedAt,
      );

      if (freshItem == null || freshItem.directUrl.isEmpty) {
        req.response.statusCode = failedStatus;
        req.response.write('Upstream returned HTTP $failedStatus and format $itag was unavailable on retry');
        await req.response.close();
        return;
      }

      upstreamResp = await fetchFromUrl(freshItem.directUrl);
      if (upstreamResp.statusCode == HttpStatus.forbidden) {
        await drainQuietly(upstreamResp);
        _log('⏳ [WTT_SERVER] Freshly re-extracted URL returned 403 for $videoId:$itag, waiting ${transientRetryDelay.inMilliseconds}ms...');
        await Future.delayed(transientRetryDelay);
        upstreamResp = await fetchFromUrl(freshItem.directUrl);
      }
      _log('🔄 [WTT_SERVER] Auto-recovery retry returned HTTP ${upstreamResp.statusCode}');
    }

    await _pipeUpstreamResponse(req, upstreamResp);
  }

  Map<String, dynamic>? _findDashFormat(Map<String, dynamic> manifest, String itag) {
    final formats = (manifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? const [];
    for (final f in formats) {
      if ((f['format_id'] ?? '').toString() == itag && f['fragments'] is List && (f['fragments'] as List).isNotEmpty) {
        return f;
      }
    }
    return null;
  }

  Future<void> _handleDashHlsPlaylist(HttpRequest req, String videoId, String itag) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }
    if (itag.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write('missing itag');
      await req.response.close();
      return;
    }

    final manifest = await _getOrExtractManifest(videoId);
    final fmt = _findDashFormat(manifest, itag);
    if (fmt == null) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('segmented DASH format $itag not found');
      await req.response.close();
      return;
    }

    final frags = (fmt['fragments'] as List<dynamic>).cast<Map<String, dynamic>>();
    final ext = (fmt['ext'] ?? 'mp4').toString().toLowerCase();
    // FFmpeg's HLS demuxer blocks .webm under allowed_segment_extensions while permitting .mkv (same EBML container).
    final segExt = ext == 'webm' ? 'mkv' : ((ext == 'mp4' || ext == 'm4a') ? 'm4s' : ext);
    final baseUrl = 'http://${req.headers.value('host') ?? '127.0.0.1:$httpPort'}';

    final rawTarget = (fmt['target_duration'] as num?)?.toDouble();
    final fallbackDur = (rawTarget != null && rawTarget > 0) ? rawTarget : 5.0;
    double maxDur = fallbackDur;
    for (final fr in frags) {
      final d = (fr['duration'] as num?)?.toDouble();
      final effectiveD = (d != null && d > 0) ? d : fallbackDur;
      if (effectiveD > maxDur) maxDur = effectiveD;
    }

    final buf = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:7')
      ..writeln('#EXT-X-TARGETDURATION:${maxDur.ceil()}')
      ..writeln('#EXT-X-PLAYLIST-TYPE:VOD')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:0');

    for (int i = 0; i < frags.length; i++) {
      final rawDur = (frags[i]['duration'] as num?)?.toDouble();
      final segDur = (rawDur != null && rawDur > 0) ? rawDur : fallbackDur;
      buf
        ..writeln('#EXTINF:${segDur.toStringAsFixed(3)},')
        ..writeln('$baseUrl/dash_seg/$videoId/$itag/$i.$segExt');
    }
    buf.writeln('#EXT-X-ENDLIST');

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
    req.response.headers.set('Cache-Control', 'no-cache');
    req.response.write(buf.toString());
    await req.response.close();
  }

  Future<void> _handleDashSegment(HttpRequest req, String videoId, String itag, int sq) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }
    String? lookupUrl(Map<String, dynamic> manifest) {
      final fmt = _findDashFormat(manifest, itag);
      if (fmt == null) return null;
      final frags = (fmt['fragments'] as List<dynamic>).cast<Map<String, dynamic>>();
      if (sq < 0 || sq >= frags.length) return null;
      final u = frags[sq]['url']?.toString();
      return (u != null && u.isNotEmpty) ? u : null;
    }

    var manifest = await _getOrExtractManifest(videoId);
    var segUrl = lookupUrl(manifest);
    if (segUrl == null) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('segment $sq not found for $itag');
      await req.response.close();
      return;
    }

    final clientRange = req.headers.value('range');
    var upstreamResp = await _openUpstreamGet(segUrl, clientRange);

    if (upstreamResp.statusCode == HttpStatus.forbidden || upstreamResp.statusCode == HttpStatus.gone) {
      final failedStatus = upstreamResp.statusCode;
      _log('⚠️ [WTT_SERVER] /dash_seg/ returned $failedStatus for $videoId:$itag:$sq, refreshing manifest...');
      try {
        await upstreamResp.drain<void>();
      } catch (_) {}
      _streamCache.remove('$videoId:$itag');
      _manifestCache.remove(videoId);
      manifest = await _getOrExtractManifest(videoId);
      final freshUrl = lookupUrl(manifest);
      if (freshUrl == null) {
        req.response.statusCode = failedStatus;
        req.response.write('segment $sq unavailable after refresh');
        await req.response.close();
        return;
      }
      upstreamResp = await _openUpstreamGet(freshUrl, clientRange);
    }

    await _pipeUpstreamResponse(req, upstreamResp);
  }

  Future<void> _handleLiveHlsPlaylist(HttpRequest req, String videoId, String itag) async {
    if (!isValidVideoId(videoId)) {
      await _rejectInvalidVideoId(req);
      return;
    }
    if (itag.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write('missing itag');
      await req.response.close();
      return;
    }

    final cacheKey = '$videoId:$itag';
    _CachedHlsPlaylist? cachedPlaylist = _livePlaylistCache[cacheKey];
    if (cachedPlaylist == null || DateTime.now().isAfter(cachedPlaylist.expiresAt)) {
      var item = _streamCache[cacheKey];
      if (item == null || DateTime.now().isAfter(item.expiresAt)) {
        final manifest = await _getOrExtractManifest(videoId);
        item = _cacheManifestStreams(
          videoId,
          manifest,
          targetItag: itag,
          extractedAt: _manifestCache[videoId]?.extractedAt,
        );
      }
      if (item == null || item.directUrl.isEmpty) {
        req.response.statusCode = HttpStatus.notFound;
        req.response.write('Format $itag not found for $videoId');
        await req.response.close();
        return;
      }

      String? m3u8Text = await _fetchTextWithHeaders(item.directUrl);
      if (m3u8Text == null) {
        _log('⚠️ [WTT_SERVER] Failed fetching upstream live m3u8 for $videoId:$itag, evicting manifest and retrying...');
        _streamCache.remove('$videoId:$itag');
      _manifestCache.remove(videoId);
        _streamCache.removeWhere((k, _) => k.startsWith('$videoId:'));
        final manifest = await _getOrExtractManifest(videoId);
        final refreshed = _cacheManifestStreams(
          videoId,
          manifest,
          targetItag: itag,
          extractedAt: _manifestCache[videoId]?.extractedAt,
        );
        if (refreshed != null && refreshed.directUrl.isNotEmpty) {
          m3u8Text = await _fetchTextWithHeaders(refreshed.directUrl);
        }
      }

      if (m3u8Text == null) {
        req.response.statusCode = HttpStatus.badGateway;
        req.response.write('Upstream live playlist unavailable for $videoId:$itag');
        await req.response.close();
        return;
      }

      final parsed = _ParsedLiveHlsPlaylist.parse(m3u8Text);
      if (parsed == null) {
        req.response.statusCode = HttpStatus.badGateway;
        req.response.write('Invalid upstream HLS playlist for $videoId:$itag');
        await req.response.close();
        return;
      }
      cachedPlaylist = _CachedHlsPlaylist(parsed, DateTime.now().add(const Duration(seconds: 10)));
      _livePlaylistCache[cacheKey] = cachedPlaylist;
    }

    final parsed = cachedPlaylist.parsed;
    final int? requestedSq = int.tryParse(req.uri.queryParameters['start_sq'] ?? '');
    int effectiveStartSq;

    if (requestedSq == null) {
      effectiveStartSq = parsed.playlistFirstSq;
    } else if (requestedSq >= parsed.playlistFirstSq) {
      effectiveStartSq = requestedSq > parsed.headSq ? parsed.playlistFirstSq : requestedSq;
    } else {
      effectiveStartSq = await _resolveVerifiedStartSq(videoId, parsed, requestedSq < 0 ? 0 : requestedSq);
    }

    final isEventWindow = requestedSq != null;
    final buf = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:3');
    if (isEventWindow) {
      buf.writeln('#EXT-X-PLAYLIST-TYPE:EVENT');
    }
    buf
      ..writeln('#EXT-X-TARGETDURATION:${parsed.targetDuration}')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:$effectiveStartSq')
      ..writeln('#EXT-X-START:TIME-OFFSET=0,PRECISE=YES');

    for (int sq = effectiveStartSq; sq <= parsed.headSq; sq++) {
      buf
        ..writeln('#EXTINF:${parsed.segDurationStr},')
        ..writeln(parsed.segmentUrl(sq));
    }

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
    req.response.headers.set('Cache-Control', 'no-cache');
    req.response.write(buf.toString());
    await req.response.close();
  }

  Future<String?> _fetchTextWithHeaders(String url) async {
    try {
      final upstreamReq = await _httpClient.getUrl(Uri.parse(url));
      upstreamReq.headers.set(
        'User-Agent',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      );
      upstreamReq.headers.set('Referer', 'https://www.youtube.com/');
      final upstreamResp = await upstreamReq.close();
      if (upstreamResp.statusCode != HttpStatus.ok) {
        await upstreamResp.drain<void>();
        return null;
      }
      return await upstreamResp.transform(utf8.decoder).join();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _probeSegmentRange(String url) async {
    try {
      final req = await _httpClient.getUrl(Uri.parse(url));
      req.headers.set(
        'User-Agent',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      );
      req.headers.set('Referer', 'https://www.youtube.com/');
      req.headers.set('Range', 'bytes=0-1023');
      final resp = await req.close().timeout(const Duration(seconds: 8));
      final okStatus = resp.statusCode == HttpStatus.ok || resp.statusCode == HttpStatus.partialContent;
      if (!okStatus) {
        await resp.drain<void>();
        return false;
      }
      final bytes = await resp.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
      return bytes.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<int> _resolveVerifiedStartSq(
    String videoId,
    _ParsedLiveHlsPlaylist parsed,
    int requestedSq,
  ) async {
    final now = DateTime.now();
    var sqCache = _liveEarliestSqCache[videoId];
    if (sqCache != null && now.isAfter(sqCache.expiresAt)) {
      _liveEarliestSqCache.remove(videoId);
      sqCache = null;
    }

    if (sqCache != null) {
      if (sqCache.earliestValidSq != null && requestedSq <= sqCache.earliestValidSq!) {
        return sqCache.earliestValidSq!;
      }
      if (sqCache.verifiedValidSqs.contains(requestedSq)) {
        return requestedSq;
      }
    }

    if (await _probeSegmentRange(parsed.segmentUrl(requestedSq))) {
      sqCache ??= _CachedEarliestSq(expiresAt: now.add(const Duration(minutes: 2)));
      sqCache.verifiedValidSqs.add(requestedSq);
      _liveEarliestSqCache[videoId] = sqCache;
      return requestedSq;
    }

    int lo = requestedSq + 1;
    int hi = parsed.playlistFirstSq;
    int ans = parsed.playlistFirstSq;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (await _probeSegmentRange(parsed.segmentUrl(mid))) {
        ans = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }

    sqCache ??= _CachedEarliestSq(expiresAt: now.add(const Duration(minutes: 2)));
    sqCache.earliestValidSq = ans;
    sqCache.verifiedValidSqs.add(ans);
    _liveEarliestSqCache[videoId] = sqCache;
    return ans;
  }

  Future<Map<String, dynamic>> _getOrExtractManifest(String videoId) async {
    final cached = _manifestCache[videoId];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.data;
    }

    final data = manifestExtractorOverride != null
        ? await manifestExtractorOverride!(videoId)
        : await _runYtDlpManifest(videoId);
    final isLive = data['is_live'] == true ||
        data['live_status'] == 'is_live' ||
        data['live_status'] == 'post_live';
    final ttl = isLive ? const Duration(minutes: 15) : const Duration(hours: 5);
    _manifestCache[videoId] = CachedManifest(data, DateTime.now().add(ttl));
    return data;
  }

  /// Builds yt-dlp CLI arguments, omitting cookies unless [cookiesPath] is provided.
  static List<String> buildYtDlpArgs(
    String videoId, {
    required String denoPath,
    String? cookiesPath,
  }) {
    return [
      '--js-runtimes',
      'deno:$denoPath',
      '-j',
      '--no-warnings',
      if (cookiesPath != null && cookiesPath.isNotEmpty) ...['--cookies', cookiesPath],
      'https://www.youtube.com/watch?v=$videoId',
    ];
  }

  CachedStream? _cacheManifestStreams(
    String videoId,
    Map<String, dynamic> manifest, {
    String? targetItag,
    DateTime? extractedAt,
  }) {
    final formats = (manifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
    final now = DateTime.now();
    final streamExtractedAt = extractedAt ?? now;
    CachedStream? target;
    for (final f in formats) {
      final fId = f['format_id']?.toString() ?? '';
      final url = f['url']?.toString() ?? '';
      if (fId.isNotEmpty && url.isNotEmpty) {
        final cs = CachedStream(url, now.add(const Duration(hours: 5)), extractedAt: streamExtractedAt);
        _streamCache['$videoId:$fId'] = cs;
        if (targetItag != null && fId == targetItag) target = cs;
      }
    }
    return target;
  }

  Future<Map<String, dynamic>> _runYtDlpManifest(String videoId) async {
    if (!isValidVideoId(videoId)) {
      throw ArgumentError('Invalid video_id: $videoId');
    }
    final runProcess = processRunnerOverride ?? Process.run;
    final home = Platform.environment['HOME'] ?? '';
    final ytdlpPath = _resolveBinary('yt-dlp', [
      '$home/bin/yt-dlp',
      '$home/.local/bin/yt-dlp',
      '/usr/local/bin/yt-dlp',
      '/usr/bin/yt-dlp',
    ]);
    final denoPath = _resolveBinary('deno', [
      '$home/bin/deno',
      '$home/.local/bin/deno',
      '/usr/local/bin/deno',
      '/usr/bin/deno',
    ]);

    // 1. Prefer cookieless extraction so yt-dlp includes HLS 312/234 without tv_downgraded pre-roll 403s.
    final cookielessResult = await runProcess(
      ytdlpPath,
      buildYtDlpArgs(videoId, denoPath: denoPath),
    );
    String cookielessFailureDetail;
    if (cookielessResult.exitCode == 0) {
      try {
        final decoded = jsonDecode(cookielessResult.stdout as String) as Map<String, dynamic>;
        final formats = decoded['formats'] as List<dynamic>?;
        if (formats != null && formats.isNotEmpty) {
          return decoded;
        }
        cookielessFailureDetail = 'exitCode 0 returned empty formats';
      } catch (e) {
        cookielessFailureDetail = 'exitCode 0 returned invalid manifest JSON ($e)';
      }
    } else {
      cookielessFailureDetail = 'exitCode ${cookielessResult.exitCode}: ${cookielessResult.stderr}';
    }

    // 2. Fall back to cookies only when cookieless fails or yields no formats (e.g. sign-in / age gate).
    if (cookiesPath != null && cookiesPath!.isNotEmpty) {
      final rookiePath = _resolveBinary('ytdlp-rookie', [
        '$home/bin/ytdlp-rookie',
        '$home/Build/wtt-youtube-organizer/bin/ytdlp-rookie',
      ]);
      final cookieFile = File(cookiesPath!);
      if (!cookieFile.existsSync() || DateTime.now().difference(cookieFile.lastModifiedSync()) > const Duration(minutes: 15)) {
        if (File(rookiePath).existsSync()) {
          try {
            final res = await runProcess(rookiePath, []);
            if (res.exitCode == 0) {
              final bytes = res.stdout is List<int>
                  ? res.stdout as List<int>
                  : utf8.encode(res.stdout?.toString() ?? '');
              if (bytes.isNotEmpty) {
                cookieFile.parent.createSync(recursive: true);
                cookieFile.writeAsBytesSync(bytes);
              }
            }
          } catch (_) {}
        }
      }

      if (cookieFile.existsSync()) {
        _log('⚠️ [WTT_SERVER] Cookieless extraction failed for $videoId ($cookielessFailureDetail), retrying with cookies...');
        final cookieResult = await runProcess(
          ytdlpPath,
          buildYtDlpArgs(videoId, denoPath: denoPath, cookiesPath: cookiesPath!),
        );
        if (cookieResult.exitCode == 0) {
          return jsonDecode(cookieResult.stdout as String) as Map<String, dynamic>;
        }
        throw Exception('yt-dlp failed with exitCode ${cookieResult.exitCode}: ${cookieResult.stderr}');
      }
    }

    throw Exception('yt-dlp cookieless extraction failed ($cookielessFailureDetail)');
  }

  String _resolveBinary(String name, List<String> fallbacks) {
    for (final f in fallbacks) {
      if (File(f).existsSync()) return f;
    }
    return name;
  }

  static List<String> resolveDefaultBinDirs({Map<String, String>? env}) {
    final source = env ?? Platform.environment;
    final dirs = <String>[];
    final configured = source['WTT_BIN_DIR'];
    if (configured != null && configured.isNotEmpty) {
      dirs.add(configured);
    }
    final home = source['HOME'];
    if (home != null && home.isNotEmpty) {
      dirs.add('$home/Build/wtt-youtube-organizer/bin');
    }
    dirs.addAll(const ['bin', '../bin']);
    return dirs;
  }

  List<String> get _binDirs {
    if (binDirsOverride != null) return binDirsOverride!;
    if (_isAndroidHost) return const <String>[];
    return resolveDefaultBinDirs();
  }

  bool _hasLocalUpdateApks() {
    if (_isAndroidHost) return false;
    for (final dir in _binDirs) {
      try {
        final d = Directory(dir);
        if (!d.existsSync()) continue;
        for (final entity in d.listSync()) {
          if (entity is File && entity.path.endsWith('.apk')) {
            return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  Future<void> _sendUpdatesNotFound(HttpRequest req, String error) async {
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.notFound;
    req.response.write(jsonEncode({'error': error}));
    await req.response.close();
  }

  Future<void> _handleUpdatesFeed(HttpRequest req) async {
    if (_isAndroidHost) {
      await _sendUpdatesNotFound(
        req,
        'No APK updates hosted on Android server companion (use your desktop workstation proxy or GitHub Releases).',
      );
      return;
    }

    final host = req.headers.value('host') ?? '127.0.0.1:$httpPort';
    final scheme = req.uri.scheme.isNotEmpty ? req.uri.scheme : 'http';
    final baseUrl = '$scheme://$host';

    final binDirs = _binDirs;
    DateTime serverModified = DateTime.fromMillisecondsSinceEpoch(0);
    final seenNames = <String>{};

    _ApkCandidate? pixel9Candidate;
    _ApkCandidate? tvCandidate;
    _ApkCandidate? universalCandidate;
    _ApkCandidate? serverCandidate;

    for (final dir in binDirs) {
      final List<FileSystemEntity> entities;
      try {
        final d = Directory(dir);
        if (!d.existsSync()) continue;
        entities = d.listSync();
      } catch (_) {
        continue;
      }

      for (final entity in entities) {
        try {
          if (entity is! File || !entity.path.endsWith('.apk')) continue;
          final name = entity.uri.pathSegments.last;
          if (!seenNames.add(name)) continue;

          final mTime = entity.lastModifiedSync();
          final mtimeEpoch = (mTime.millisecondsSinceEpoch / 1000).round();

          int? sidecarBuildNum;
          String? sidecarCommit;
          String? sidecarFlavor;
          final sidecarFile = File('$dir/.$name.version.json');
          if (sidecarFile.existsSync()) {
            try {
              final stamp = jsonDecode(sidecarFile.readAsStringSync()) as Map<String, dynamic>;
              sidecarBuildNum = int.tryParse(stamp['build_number']?.toString() ?? '');
              sidecarCommit = stamp['git_commit']?.toString();
              sidecarFlavor = stamp['flavor']?.toString().toLowerCase();
            } catch (_) {}
          }

          if (!name.contains('server')) {
            final lower = name.toLowerCase();
            if (sidecarFlavor == 'play' ||
                lower.contains('-play') ||
                lower.contains('debug') ||
                lower.contains('emulator')) {
              continue;
            }
          }

          final candidate = _ApkCandidate(
            name: name,
            dir: dir,
            downloadUrl: '$baseUrl/download/$name',
            mtime: mTime,
            mtimeEpoch: mtimeEpoch,
            sidecarBuildNum: sidecarBuildNum,
            sidecarCommit: sidecarCommit,
          );

          if (name.contains('server')) {
            if (serverCandidate == null || candidate.effectiveEpoch > serverCandidate.effectiveEpoch) {
              serverCandidate = candidate;
            }
            if (mTime.isAfter(serverModified)) serverModified = mTime;
          } else if (name.contains('pixel9')) {
            if (pixel9Candidate == null || candidate.effectiveEpoch > pixel9Candidate.effectiveEpoch) {
              pixel9Candidate = candidate;
            }
          } else if (name.contains('tv')) {
            if (tvCandidate == null || candidate.effectiveEpoch > tvCandidate.effectiveEpoch) {
              tvCandidate = candidate;
            }
          } else if (name == 'wtt-organizer-release.apk') {
            if (universalCandidate == null || candidate.effectiveEpoch > universalCandidate.effectiveEpoch) {
              universalCandidate = candidate;
            }
          }
        } catch (_) {
          continue;
        }
      }
    }

    if (pixel9Candidate == null &&
        tvCandidate == null &&
        universalCandidate == null &&
        serverCandidate == null) {
      await _sendUpdatesNotFound(
        req,
        'No APK updates hosted on this server (use your desktop workstation proxy or GitHub Releases).',
      );
      return;
    }

    _ApkCandidate? pickFresher(_ApkCandidate? primary, _ApkCandidate? fallback) {
      if (primary == null) return fallback;
      if (fallback == null) return primary;
      if (fallback.effectiveEpoch > primary.effectiveEpoch + 5) return fallback;
      return primary;
    }

    final target = (req.uri.queryParameters['target'] ?? '').trim().toLowerCase();
    final abi = (req.uri.queryParameters['abi'] ?? '').trim().toLowerCase();
    final isTv = target == 'tv';
    final is32BitAbi = abi == 'armeabi-v7a' || abi == 'armeabi' || abi == 'x86';
    final wantsArm64Slim = !isTv && !is32BitAbi && (target == 'pixel9' || abi == 'arm64-v8a');

    final _ApkCandidate? selectedPlayer;
    if (isTv) {
      selectedPlayer = pickFresher(tvCandidate, universalCandidate);
    } else if (is32BitAbi) {
      selectedPlayer = universalCandidate;
    } else if (wantsArm64Slim) {
      selectedPlayer = pickFresher(pixel9Candidate, universalCandidate) ?? tvCandidate;
    } else {
      selectedPlayer = universalCandidate ?? pickFresher(tvCandidate, pixel9Candidate);
    }

    int? stampedBuildNum;
    String? stampedCommit;
    int? stampedServerBuildNum;
    String? stampedServerCommit;

    if (selectedPlayer != null) {
      if (selectedPlayer.sidecarBuildNum != null) {
        stampedBuildNum = selectedPlayer.sidecarBuildNum;
        stampedCommit = selectedPlayer.sidecarCommit;
      } else {
        final stampFile = File('${selectedPlayer.dir}/.build_version.json');
        if (stampFile.existsSync()) {
          try {
            final stamp = jsonDecode(stampFile.readAsStringSync()) as Map<String, dynamic>;
            final candidateNum = int.tryParse(stamp['build_number']?.toString() ?? '');
            final candidateApk = stamp['apk']?.toString();
            final candidateCommit = stamp['git_commit']?.toString();
            final matchesApk = candidateApk == selectedPlayer.name ||
                (candidateApk == null &&
                    candidateNum != null &&
                    (selectedPlayer.mtimeEpoch - candidateNum).abs() <= 600);
            if (matchesApk && candidateNum != null) {
              stampedBuildNum = candidateNum;
              stampedCommit = candidateCommit;
            }
          } catch (_) {}
        }
      }
    }

    if (serverCandidate?.sidecarBuildNum != null) {
      stampedServerBuildNum = serverCandidate!.sidecarBuildNum;
      stampedServerCommit = serverCandidate.sidecarCommit;
    } else {
      final serverDirs = serverCandidate != null ? [serverCandidate.dir] : binDirs;
      for (final dir in serverDirs) {
        final serverStampFile = File('$dir/.server_build_version.json');
        if (serverStampFile.existsSync()) {
          try {
            final stamp = jsonDecode(serverStampFile.readAsStringSync()) as Map<String, dynamic>;
            stampedServerBuildNum = int.tryParse(stamp['build_number']?.toString() ?? '');
            stampedServerCommit = stamp['git_commit']?.toString();
            break;
          } catch (_) {}
        }
      }
    }

    final buildTimestamp = stampedBuildNum ?? selectedPlayer?.mtimeEpoch ?? 0;
    final commitStr = (stampedCommit != null && stampedCommit.isNotEmpty) ? ' • #$stampedCommit' : '';
    final playerFormatted = formatTimestamp('$buildTimestamp');

    final serverBuildTimestamp = stampedServerBuildNum ??
        (serverModified.millisecondsSinceEpoch > 0
            ? (serverModified.millisecondsSinceEpoch / 1000).round()
            : buildTimestamp);
    final serverCommitStr =
        (stampedServerCommit != null && stampedServerCommit.isNotEmpty) ? ' • #$stampedServerCommit' : commitStr;
    final serverFormatted = formatTimestamp(serverBuildTimestamp.toString());
    final serverVerStr = serverFormatted.isNotEmpty
        ? 'v2.0.0 (Built $serverFormatted$serverCommitStr)'
        : 'v2.0.0+$serverBuildTimestamp$serverCommitStr';

    final createdAtDt =
        selectedPlayer?.mtime ?? DateTime.fromMillisecondsSinceEpoch(0);
    final notesDate = playerFormatted.isNotEmpty ? '$playerFormatted • ' : '';

    final payload = {
      'version': '2.0.0+$buildTimestamp',
      'version_name': '2.0.0',
      'build_number': '$buildTimestamp',
      'git_commit': stampedCommit ?? '',
      'download_url': selectedPlayer?.downloadUrl ?? '$baseUrl/download/wtt-organizer-release.apk',
      'server_download_url': serverCandidate?.downloadUrl ?? '$baseUrl/download/wtt-server.apk',
      'server_build_number': '$serverBuildTimestamp',
      'server_version': serverVerStr,
      'notes': 'Workstation dev build ($notesDate$buildTimestamp$commitStr)',
      'created_at': createdAtDt.toIso8601String(),
    };

    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    req.response.write(jsonEncode(payload));
    await req.response.close();
  }

  Future<void> _handleDownload(HttpRequest req, String filename) async {
    if (!isValidDownloadFilename(filename)) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write('Invalid download filename');
      await req.response.close();
      return;
    }
    final binDirs = _binDirs;
    File? targetFile;
    for (final dir in binDirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      final canonicalDir = d.resolveSymbolicLinksSync();
      final f = File('$canonicalDir/$filename');
      if (f.existsSync()) {
        final canonicalFile = f.resolveSymbolicLinksSync();
        if (canonicalFile.startsWith('$canonicalDir${Platform.pathSeparator}')) {
          targetFile = f;
          break;
        }
      }
    }

    if (targetFile == null) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('File $filename not found');
      await req.response.close();
      return;
    }

    req.response.headers.contentType = ContentType('application', 'vnd.android.package-archive');
    req.response.headers.set('Content-Disposition', 'attachment; filename="$filename"');
    req.response.headers.contentLength = targetFile.lengthSync();
    await req.response.addStream(targetFile.openRead());
    await req.response.close();
  }

}

class _ApkCandidate {
  final String name;
  final String dir;
  final String downloadUrl;
  final DateTime mtime;
  final int mtimeEpoch;
  final int? sidecarBuildNum;
  final String? sidecarCommit;

  int get effectiveEpoch => sidecarBuildNum ?? mtimeEpoch;

  _ApkCandidate({
    required this.name,
    required this.dir,
    required this.downloadUrl,
    required this.mtime,
    required this.mtimeEpoch,
    this.sidecarBuildNum,
    this.sidecarCommit,
  });
}

class _ParsedLiveHlsPlaylist {
  final String segUrlTemplate;
  final int playlistFirstSq;
  final int headSq;
  final int targetDuration;
  final String segDurationStr;

  _ParsedLiveHlsPlaylist({
    required this.segUrlTemplate,
    required this.playlistFirstSq,
    required this.headSq,
    required this.targetDuration,
    required this.segDurationStr,
  });

  String segmentUrl(int sq) => segUrlTemplate.replaceFirst('/sq/{sq}/', '/sq/$sq/');

  static _ParsedLiveHlsPlaylist? parse(String m3u8Text) {
    final sqRegex = RegExp(r'/sq/(\d+)/');
    final targetRegex = RegExp(r'^#EXT-X-TARGETDURATION:(\d+)');
    final infRegex = RegExp(r'^#EXTINF:([\d.]+)');

    String? template;
    final sqs = <int>[];
    int targetDuration = 5;
    String segDurationStr = '5.0';

    for (final raw in m3u8Text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final tMatch = targetRegex.firstMatch(line);
      if (tMatch != null) {
        targetDuration = int.tryParse(tMatch.group(1)!) ?? targetDuration;
        continue;
      }
      final iMatch = infRegex.firstMatch(line);
      if (iMatch != null) {
        segDurationStr = iMatch.group(1)!;
        continue;
      }
      if (line.startsWith('http')) {
        final sMatch = sqRegex.firstMatch(line);
        if (sMatch != null) {
          sqs.add(int.parse(sMatch.group(1)!));
          template ??= line.replaceFirst(sqRegex, '/sq/{sq}/');
        }
      }
    }

    if (sqs.isEmpty || template == null) return null;
    return _ParsedLiveHlsPlaylist(
      segUrlTemplate: template,
      playlistFirstSq: sqs.first,
      headSq: sqs.last,
      targetDuration: targetDuration,
      segDurationStr: segDurationStr,
    );
  }
}

class _CachedHlsPlaylist {
  final _ParsedLiveHlsPlaylist parsed;
  final DateTime expiresAt;
  _CachedHlsPlaylist(this.parsed, this.expiresAt);
}

class _CachedEarliestSq {
  final DateTime expiresAt;
  int? earliestValidSq;
  final Set<int> verifiedValidSqs = {};
  _CachedEarliestSq({required this.expiresAt});
}