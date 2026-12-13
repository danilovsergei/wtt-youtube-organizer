import 'stream_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef ServerLogCallback = void Function(String message);

class CachedStream {
  final String directUrl;
  final DateTime expiresAt;
  CachedStream(this.directUrl, this.expiresAt);
}

class CachedManifest {
  final Map<String, dynamic> data;
  final DateTime expiresAt;
  CachedManifest(this.data, this.expiresAt);
}

class WttStreamingServer {
  final int httpPort;
  final int udpPort;
  final String? cookiesPath;
  final String instanceId;
  final String hostname;
  final Future<Map<String, dynamic>> Function(String videoId)? manifestExtractorOverride;
  final List<String>? binDirsOverride;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);

  final Map<String, CachedStream> _streamCache = {};
  final Map<String, CachedManifest> _manifestCache = {};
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
    this.binDirsOverride,
    this.logCallback,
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

  void _broadcastDiscoveryBeacon() {
    if (_udpSocket == null) return;
    try {
      final payload = jsonEncode({
        'service': 'wtt-stream-proxy',
        'instance_id': instanceId,
        'hostname': hostname,
        'http_port': httpPort,
      });
      final bytes = utf8.encode(payload);
      _udpSocket!.send(bytes, InternetAddress('255.255.255.255'), udpPort);
    } catch (_) {}
  }

  void _handleUdpPacket(RawSocketEvent event) {
    if (event == RawSocketEvent.read && _udpSocket != null) {
      final dg = _udpSocket!.receive();
      if (dg != null) {
        final message = utf8.decode(dg.data).trim();
        if (message == 'WTT_PROXY_DISCOVERY_PING') {
          final reply = jsonEncode({
            'service': 'wtt-stream-proxy',
            'instance_id': instanceId,
            'hostname': hostname,
            'http_port': httpPort,
          });
          _udpSocket!.send(utf8.encode(reply), dg.address, dg.port);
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

  Future<void> _handleHealth(HttpRequest req) async {
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    final payload = {
      'status': 'ok',
      'service': 'wtt-stream-proxy',
      'instance_id': instanceId,
      'hostname': hostname,
      'version': '1.0.0',
      'http_port': httpPort,
    };
    req.response.write(jsonEncode(payload));
    await req.response.close();
  }

  Future<void> _handleManifest(HttpRequest req, String videoId) async {
    if (videoId.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write(jsonEncode({'error': 'missing video_id'}));
      await req.response.close();
      return;
    }

    final manifest = await _getOrExtractManifest(videoId);
    req.response.headers.contentType = ContentType.json;
    req.response.statusCode = HttpStatus.ok;
    req.response.write(jsonEncode(manifest));
    await req.response.close();
  }

  Future<void> _handleResolve(HttpRequest req, String videoId) async {
    if (videoId.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write(jsonEncode({'error': 'missing video_id'}));
      await req.response.close();
      return;
    }

    final manifest = await _getOrExtractManifest(videoId);
    final formats = (manifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];

    final host = req.headers.value('host') ?? '127.0.0.1:$httpPort';
    final scheme = req.uri.scheme.isNotEmpty ? req.uri.scheme : 'http';
    final baseUrl = '$scheme://$host';

    // 1. Cache all direct format URLs
    final now = DateTime.now();
    for (final f in formats) {
      final fId = f['format_id']?.toString() ?? '';
      final url = f['url']?.toString() ?? '';
      if (fId.isNotEmpty && url.isNotEmpty) {
        _streamCache['$videoId:$fId'] = CachedStream(url, now.add(const Duration(hours: 5)));
      }
    }

    const policy = StreamPolicy();

    bool isHlsFormat(Map<String, dynamic> f) {
      final protocol = (f['protocol'] ?? '').toString().toLowerCase();
      final url = (f['url'] ?? '').toString().toLowerCase();
      return protocol.contains('m3u8') || url.contains('manifest.googlevideo.com');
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

        if (isHls && !existingIsHls) {
          heightMap[height] = f;
        } else if (isHls && existingIsHls && (policy.preferredHlsLiveItags.contains(fId) || policy.preferredHlsVodItags.contains(fId))) {
          heightMap[height] = f;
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

    // Extract audio streams (filtering DRC if policy requests it)
    var audioFormats = formats.where((f) {
      final vcodec = (f['vcodec'] ?? 'none').toString();
      final acodec = (f['acodec'] ?? 'none').toString();
      final fId = (f['format_id'] ?? '').toString();
      if (vcodec != 'none' || acodec == 'none') return false;
      if (policy.excludeDrc && fId.contains('drc')) return false;
      return true;
    }).toList();

    if (audioFormats.isEmpty) {
      audioFormats = formats.where((f) => (f['vcodec'] ?? 'none').toString() == 'none' && (f['acodec'] ?? 'none').toString() != 'none').toList();
    }

    Map<String, dynamic>? bestAudio;
    if (topIsHls) {
      // Prioritize HLS audio (format 234 / 233)
      for (final f in audioFormats) {
        final fId = (f['format_id'] ?? '').toString();
        if (policy.liveAudioItags.contains(fId)) {
          bestAudio = f;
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
      final protocol = f['protocol']?.toString() ?? '';

      String streamUrl = url;
      if (!url.contains('manifest.googlevideo.com') && !protocol.contains('m3u8')) {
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
      final bProtocol = bestAudio['protocol']?.toString() ?? '';
      final bId = bestAudio['format_id']?.toString() ?? '';

      if (bUrl.contains('manifest.googlevideo.com') || bProtocol.contains('m3u8')) {
        audioUrl = bUrl;
      } else {
        audioUrl = '$baseUrl/stream/$videoId?itag=$bId';
      }
    }

    final response = {
      'youtubeId': videoId,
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

  Future<void> _handleStream(HttpRequest req, String videoId, String itag) async {
    if (videoId.isEmpty || itag.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      req.response.write('missing video_id or itag');
      await req.response.close();
      return;
    }

    final cacheKey = '$videoId:$itag';
    CachedStream? item = _streamCache[cacheKey];

    if (item == null || DateTime.now().isAfter(item.expiresAt)) {
      // Re-populate cache from manifest
      final manifest = await _getOrExtractManifest(videoId);
      final formats = (manifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      final now = DateTime.now();
      for (final f in formats) {
        final fId = f['format_id']?.toString() ?? '';
        final url = f['url']?.toString() ?? '';
        if (fId.isNotEmpty && url.isNotEmpty) {
          final cs = CachedStream(url, now.add(const Duration(hours: 5)));
          _streamCache['$videoId:$fId'] = cs;
          if (fId == itag) item = cs;
        }
      }
    }

    if (item == null || item.directUrl.isEmpty) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('stream format $itag not found');
      await req.response.close();
      return;
    }

    final clientRange = req.headers.value('range');
    const userAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

    Future<HttpClientResponse> fetchFromUrl(String url) async {
      final uri = Uri.parse(url);
      final req = await _httpClient.openUrl('GET', uri);
      if (clientRange != null && clientRange.isNotEmpty) {
        req.headers.set('Range', clientRange);
      }
      req.headers.set('User-Agent', userAgent);
      req.headers.set('Referer', 'https://www.youtube.com/');
      return await req.close();
    }

    var upstreamResp = await fetchFromUrl(item.directUrl);

    // Automatic 403 Forbidden / 410 Gone Self-Healing Retry:
    // If GoogleVideo expired or rejected the URL, evict cache, re-extract fresh manifest, and retry once.
    if (upstreamResp.statusCode == HttpStatus.forbidden || upstreamResp.statusCode == HttpStatus.gone) {
      print('⚠️ [WTT_SERVER] Upstream returned ${upstreamResp.statusCode} for $videoId:$itag. Evicting cache and re-extracting...');
      _streamCache.remove(cacheKey);
      _manifestCache.remove(videoId);

      final freshManifest = await _getOrExtractManifest(videoId);
      final formats = (freshManifest['formats'] as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      final now = DateTime.now();
      CachedStream? freshItem;
      for (final f in formats) {
        final fId = f['format_id']?.toString() ?? '';
        final url = f['url']?.toString() ?? '';
        if (fId.isNotEmpty && url.isNotEmpty) {
          final cs = CachedStream(url, now.add(const Duration(hours: 5)));
          _streamCache['$videoId:$fId'] = cs;
          if (fId == itag) freshItem = cs;
        }
      }

      if (freshItem != null && freshItem.directUrl.isNotEmpty) {
        upstreamResp = await fetchFromUrl(freshItem.directUrl);
        print('🔄 [WTT_SERVER] Auto-recovery retry returned HTTP ${upstreamResp.statusCode}');
      }
    }

    // Copy upstream headers
    req.response.statusCode = upstreamResp.statusCode;
    for (final h in ['content-range', 'content-length', 'content-type', 'accept-ranges']) {
      final val = upstreamResp.headers.value(h);
      if (val != null && val.isNotEmpty) {
        req.response.headers.set(h, val);
      }
    }

    await req.response.addStream(upstreamResp);
    await req.response.close();
  }

  Future<Map<String, dynamic>> _getOrExtractManifest(String videoId) async {
    final cached = _manifestCache[videoId];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.data;
    }

    if (manifestExtractorOverride != null) {
      final data = await manifestExtractorOverride!(videoId);
      _manifestCache[videoId] = CachedManifest(data, DateTime.now().add(const Duration(hours: 5)));
      return data;
    }

    final data = await _runYtDlpManifest(videoId);
    _manifestCache[videoId] = CachedManifest(data, DateTime.now().add(const Duration(hours: 5)));
    return data;
  }

  Future<Map<String, dynamic>> _runYtDlpManifest(String videoId) async {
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

    // Check cookie refreshing via ytdlp-rookie
    if (cookiesPath != null && cookiesPath!.isNotEmpty) {
      final rookiePath = _resolveBinary('ytdlp-rookie', [
        '$home/bin/ytdlp-rookie',
        '$home/Build/wtt-youtube-organizer/bin/ytdlp-rookie',
      ]);
      final cookieFile = File(cookiesPath!);
      if (!cookieFile.existsSync() || DateTime.now().difference(cookieFile.lastModifiedSync()) > const Duration(minutes: 15)) {
        if (File(rookiePath).existsSync()) {
          try {
            final res = await Process.run(rookiePath, []);
            if (res.exitCode == 0 && (res.stdout as List).isNotEmpty) {
              cookieFile.parent.createSync(recursive: true);
              cookieFile.writeAsBytesSync(res.stdout as List<int>);
            }
          } catch (_) {}
        }
      }
    }

    final args = [
      '--js-runtimes',
      'deno:$denoPath',
      '-j',
      '--no-warnings',
    ];

    if (cookiesPath != null && File(cookiesPath!).existsSync()) {
      args.addAll(['--cookies', cookiesPath!]);
    }

    args.add('https://www.youtube.com/watch?v=$videoId');

    final result = await Process.run(ytdlpPath, args);
    if (result.exitCode != 0) {
      throw Exception('yt-dlp failed with exitCode ${result.exitCode}: ${result.stderr}');
    }

    return jsonDecode(result.stdout as String) as Map<String, dynamic>;
  }

  String _resolveBinary(String name, List<String> fallbacks) {
    for (final f in fallbacks) {
      if (File(f).existsSync()) return f;
    }
    return name;
  }

  List<String> get _binDirs =>
      binDirsOverride ??
      const [
        '/home/geonix/Build/wtt-youtube-organizer/bin',
        'bin',
        '../bin',
      ];

  Future<void> _handleUpdatesFeed(HttpRequest req) async {
    final host = req.headers.value('host') ?? '127.0.0.1:$httpPort';
    final scheme = req.uri.scheme.isNotEmpty ? req.uri.scheme : 'http';
    final baseUrl = '$scheme://$host';

    final binDirs = _binDirs;
    DateTime latestModified = DateTime.fromMillisecondsSinceEpoch(0);
    DateTime serverModified = DateTime.fromMillisecondsSinceEpoch(0);
    final seenNames = <String>{};

    _ApkCandidate? pixel9Candidate;
    _ApkCandidate? tvCandidate;
    _ApkCandidate? universalCandidate;
    _ApkCandidate? serverCandidate;

    for (final dir in binDirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      for (final entity in d.listSync()) {
        if (entity is! File || !entity.path.endsWith('.apk')) continue;
        final name = entity.uri.pathSegments.last;
        if (!seenNames.add(name)) continue;

        final mTime = entity.lastModifiedSync();
        final mtimeEpoch = (mTime.millisecondsSinceEpoch / 1000).round();
        if (mTime.isAfter(latestModified)) latestModified = mTime;

        int? sidecarBuildNum;
        String? sidecarCommit;
        final sidecarFile = File('$dir/.$name.version.json');
        if (sidecarFile.existsSync()) {
          try {
            final stamp = jsonDecode(sidecarFile.readAsStringSync()) as Map<String, dynamic>;
            sidecarBuildNum = int.tryParse(stamp['build_number']?.toString() ?? '');
            sidecarCommit = stamp['git_commit']?.toString();
          } catch (_) {}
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
      }
    }

    _ApkCandidate? pickFresher(_ApkCandidate? primary, _ApkCandidate? fallback) {
      if (primary == null) return fallback;
      if (fallback == null) return primary;
      if (fallback.effectiveEpoch > primary.effectiveEpoch + 5) return fallback;
      return primary;
    }

    final isTv = req.uri.queryParameters['target'] == 'tv';
    final selectedPlayer = isTv
        ? (pickFresher(tvCandidate, universalCandidate) ?? pixel9Candidate)
        : (pickFresher(pixel9Candidate, universalCandidate) ?? tvCandidate);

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

    final buildTimestamp = stampedBuildNum ??
        selectedPlayer?.mtimeEpoch ??
        (latestModified.millisecondsSinceEpoch / 1000).round();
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
        ? 'v1.0.0 (Built $serverFormatted$serverCommitStr)'
        : 'v1.0.0+$serverBuildTimestamp$serverCommitStr';

    final createdAtDt = selectedPlayer?.mtime ?? latestModified;
    final notesDate = playerFormatted.isNotEmpty ? '$playerFormatted • ' : '';

    final payload = {
      'version': '1.0.0+$buildTimestamp',
      'version_name': '1.0.0',
      'build_number': '$buildTimestamp',
      'git_commit': stampedCommit ?? '',
      'download_url': selectedPlayer?.downloadUrl ?? '$baseUrl/download/wtt-organizer-pixel9.apk',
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
    final clean = filename.replaceAll('..', '').replaceAll('/', '');
    final binDirs = _binDirs;
    File? targetFile;
    for (final dir in binDirs) {
      final f = File('$dir/$clean');
      if (f.existsSync()) {
        targetFile = f;
        break;
      }
    }

    if (targetFile == null) {
      req.response.statusCode = HttpStatus.notFound;
      req.response.write('File $clean not found');
      await req.response.close();
      return;
    }

    if (clean.endsWith('.apk')) {
      req.response.headers.contentType = ContentType('application', 'vnd.android.package-archive');
    } else {
      req.response.headers.contentType = ContentType.binary;
    }
    req.response.headers.set('Content-Disposition', 'attachment; filename="$clean"');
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