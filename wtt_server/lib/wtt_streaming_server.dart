import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);

  final Map<String, CachedStream> _streamCache = {};
  final Map<String, CachedManifest> _manifestCache = {};

  WttStreamingServer({
    this.httpPort = 8080,
    this.udpPort = 8081,
    this.cookiesPath,
    String? instanceId,
    String? hostname,
    this.manifestExtractorOverride,
  })  : instanceId = instanceId ?? _generateInstanceId(),
        hostname = hostname ?? Platform.localHostname;

  static String _generateInstanceId() {
    final rand = Random();
    final bytes = List<int>.generate(8, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<void> start() async {
    // 1. Start HTTP Server
    _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, httpPort);
    _httpServer!.listen(_handleHttpRequest);
    print('🚀 [WTT_SERVER] HTTP stream proxy listening on http://0.0.0.0:$httpPort');

    // 2. Start UDP Discovery & Broadcast
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen(_handleUdpPacket);
      print('📡 [WTT_SERVER] UDP discovery listener active on port $udpPort');

      // Periodic broadcast beacon every 3s
      _beaconTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        _broadcastDiscoveryBeacon();
      });
    } catch (e) {
      print('⚠️ [WTT_SERVER] Failed to bind UDP discovery port $udpPort: $e');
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
    try {
      if (path == '/health') {
        await _handleHealth(req);
      } else if (path.startsWith('/api/manifest/')) {
        final videoId = path.substring('/api/manifest/'.length).trim();
        await _handleManifest(req, videoId);
      } else if (path.startsWith('/api/resolve/')) {
        final videoId = path.substring('/api/resolve/'.length).trim();
        await _handleResolve(req, videoId);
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

    // 2. Select best audio (Priority 1: HLS 234; Priority 2: DASH 140 / 251)
    Map<String, dynamic>? bestAudio;
    for (final f in formats) {
      final vcodec = f['vcodec']?.toString() ?? 'none';
      final acodec = f['acodec']?.toString() ?? 'none';
      final fId = f['format_id']?.toString() ?? '';
      final abr = (f['abr'] as num?)?.toDouble() ?? 0.0;

      if (vcodec == 'none' && acodec != 'none' && !fId.contains('drc')) {
        if (bestAudio == null) {
          bestAudio = f;
        } else if (fId == '234') {
          bestAudio = f;
        } else if (bestAudio['format_id'] != '234' && abr > ((bestAudio['abr'] as num?)?.toDouble() ?? 0.0)) {
          bestAudio = f;
        }
      }
    }

    // 3. Select best video stream per resolution, prioritizing HLS (312, 301)
    final Map<int, Map<String, dynamic>> heightMap = {};
    for (final f in formats) {
      final height = (f['height'] as num?)?.toInt() ?? 0;
      final url = f['url']?.toString() ?? '';
      final fId = f['format_id']?.toString() ?? '';
      final protocol = f['protocol']?.toString() ?? '';

      if (height <= 0 || url.isEmpty || fId.startsWith('sb')) continue;

      final isHls = protocol.contains('m3u8') || url.contains('manifest.googlevideo.com');
      final existing = heightMap[height];

      if (existing == null) {
        heightMap[height] = f;
      } else {
        final existingUrl = existing['url']?.toString() ?? '';
        final existingProtocol = existing['protocol']?.toString() ?? '';
        final existingIsHls = existingProtocol.contains('m3u8') || existingUrl.contains('manifest.googlevideo.com');

        if (isHls && !existingIsHls) {
          heightMap[height] = f;
        } else if (isHls && existingIsHls && (fId == '301' || fId == '312')) {
          heightMap[height] = f;
        }
      }
    }

    final sortedHeights = heightMap.keys.toList()..sort((a, b) => b.compareTo(a));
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

    final upstreamUri = Uri.parse(item.directUrl);
    final upstreamReq = await _httpClient.openUrl('GET', upstreamUri);

    // Forward Range header for video seeking/scrubbing
    final clientRange = req.headers.value('range');
    if (clientRange != null && clientRange.isNotEmpty) {
      upstreamReq.headers.set('Range', clientRange);
    }
    upstreamReq.headers.set(
      'User-Agent',
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    );

    final upstreamResp = await upstreamReq.close();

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
}
