import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:wtt_server/wtt_streaming_server.dart';

void main() {
  group('WttStreamingServer Tests', () {
    late WttStreamingServer server;
    late HttpServer mockUpstream;
    final int testHttpPort = 18080;
    final int testUdpPort = 18081;

    setUp(() async {
      // 1. Setup mock upstream server representing GoogleVideo CDN
      mockUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockUpstream.listen((req) {
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('content-range', 'bytes 0-4/100');
        req.response.headers.set('content-length', '5');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.add([1, 2, 3, 4, 5]);
        req.response.close();
      });

      // 2. Setup WttStreamingServer with mock manifest extractor
      server = WttStreamingServer(
        httpPort: testHttpPort,
        udpPort: testUdpPort,
        instanceId: 'test_inst_123',
        hostname: 'test-host',
        manifestExtractorOverride: (videoId) async {
          return {
            'id': videoId,
            'title': 'Test Match Video',
            'formats': [
              {
                'format_id': '234',
                'url': 'http://${mockUpstream.address.address}:${mockUpstream.port}/hls_audio',
                'vcodec': 'none',
                'acodec': 'mp4a.40.2',
                'abr': 128.0,
                'protocol': 'm3u8',
              },
              {
                'format_id': '312',
                'url': 'http://${mockUpstream.address.address}:${mockUpstream.port}/hls_video',
                'vcodec': 'avc1.64002a',
                'acodec': 'none',
                'height': 1080,
                'protocol': 'm3u8',
              },
              {
                'format_id': '299',
                'url': 'http://${mockUpstream.address.address}:${mockUpstream.port}/dash_video',
                'vcodec': 'avc1.64002a',
                'acodec': 'none',
                'height': 1080,
                'protocol': 'https',
              },
              {
                'format_id': '140',
                'url': 'http://${mockUpstream.address.address}:${mockUpstream.port}/dash_audio',
                'vcodec': 'none',
                'acodec': 'mp4a.40.2',
                'abr': 128.0,
                'protocol': 'https',
              },
            ],
          };
        },
      );

      await server.start();
    });

    tearDown(() async {
      await server.stop();
      await mockUpstream.close(force: true);
    });

    test('GET /health returns valid service health payload', () async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$testHttpPort/health'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      client.close();

      expect(resp.statusCode, equals(HttpStatus.ok));
      final json = jsonDecode(body) as Map<String, dynamic>;
      expect(json['status'], equals('ok'));
      expect(json['service'], equals('wtt-stream-proxy'));
      expect(json['instance_id'], equals('test_inst_123'));
      expect(json['hostname'], equals('test-host'));
      expect(json['http_port'], equals(testHttpPort));
    });

    test('GET /api/manifest/:id returns manifest data', () async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$testHttpPort/api/manifest/test_vid'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      client.close();

      expect(resp.statusCode, equals(HttpStatus.ok));
      final json = jsonDecode(body) as Map<String, dynamic>;
      expect(json['id'], equals('test_vid'));
      expect(json['formats'], isNotEmpty);
    });

    test('GET /api/resolve/:id resolves prioritized formats and proxy URLs', () async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$testHttpPort/api/resolve/test_vid'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      client.close();

      expect(resp.statusCode, equals(HttpStatus.ok));
      final json = jsonDecode(body) as Map<String, dynamic>;
      expect(json['youtubeId'], equals('test_vid'));
      expect(json['videoStreams'], isNotEmpty);

      // Best audio is HLS 234 direct URL (or proxy)
      expect(json['audioUrl'], contains('hls_audio'));

      // Top video is 1080p
      final streams = json['videoStreams'] as List<dynamic>;
      expect(streams.first['height'], equals(1080));
    });

    test('GET /stream/:id proxies byte ranges to upstream', () async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$testHttpPort/stream/test_vid?itag=299'));
      req.headers.set('range', 'bytes=0-4');
      final resp = await req.close();

      expect(resp.statusCode, equals(HttpStatus.partialContent));
      expect(resp.headers.value('content-range'), equals('bytes 0-4/100'));
      expect(resp.headers.value('content-length'), equals('5'));

      final bytes = await resp.fold<List<int>>([], (prev, elem) => prev..addAll(elem));
      expect(bytes, equals([1, 2, 3, 4, 5]));
      client.close();
    });

    test('UDP discovery responds to ping', () async {
      final socket = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      final ping = utf8.encode('WTT_PROXY_DISCOVERY_PING');
      final completer = Completer<String>();

      socket.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = socket.receive();
          if (dg != null && !completer.isCompleted) {
            completer.complete(utf8.decode(dg.data));
          }
        }
      });

      socket.send(ping, InternetAddress.loopbackIPv4, testUdpPort);

      final replyStr = await completer.future.timeout(const Duration(seconds: 2));
      final replyJson = jsonDecode(replyStr) as Map<String, dynamic>;

      expect(replyJson['service'], equals('wtt-stream-proxy'));
      expect(replyJson['instance_id'], equals('test_inst_123'));
      expect(replyJson['http_port'], equals(testHttpPort));

      socket.close();
    });

    test('format 299 is blocked by StreamPolicy in /api/resolve', () async {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$testHttpPort/api/resolve/test_vid'));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      client.close();

      final json = jsonDecode(body) as Map<String, dynamic>;
      final streams = json['videoStreams'] as List<dynamic>;
      // HLS format 312 should be chosen over blocked DASH format 299
      expect(streams.first['url'], contains('hls_video'));
      expect(streams.first['url'], isNot(contains('itag=299')));
    });

    test('automatic 403 self-healing retry on /stream/ when upstream expires', () async {
      int requestCount = 0;
      final retryUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      retryUpstream.listen((req) {
        requestCount++;
        if (requestCount == 1) {
          // First attempt returns 403 Forbidden
          req.response.statusCode = HttpStatus.forbidden;
          req.response.write('Forbidden');
          req.response.close();
        } else {
          // Second attempt (retry with fresh URL) succeeds
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-range', 'bytes 0-4/100');
          req.response.headers.set('content-length', '5');
          req.response.add([9, 8, 7, 6, 5]);
          req.response.close();
        }
      });

      final retryServer = WttStreamingServer(
        httpPort: 18092,
        udpPort: 18093,
        manifestExtractorOverride: (_) async => {
          'id': 'retry_vid',
          'formats': [
            {
              'format_id': '137',
              'url': 'http://${retryUpstream.address.address}:${retryUpstream.port}/retry_stream',
              'vcodec': 'avc1',
              'height': 1080,
            }
          ]
        },
      );
      await retryServer.start();

      final client = HttpClient();
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:18092/stream/retry_vid?itag=137'));
      req.headers.set('range', 'bytes=0-4');
      final resp = await req.close();

      expect(resp.statusCode, equals(HttpStatus.partialContent), reason: 'Server must transparently self-heal 403 to 206 Partial Content');
      final bytes = await resp.fold<List<int>>([], (prev, elem) => prev..addAll(elem));
      expect(bytes, equals([9, 8, 7, 6, 5]));
      expect(requestCount, equals(2), reason: 'Server must have issued a retry to upstream');

      client.close();
      await retryServer.stop();
      await retryUpstream.close(force: true);
    });

    test('GET /api/updates/latest serves newer universal APK when pixel9 APK is stale (prevents update loop)', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_updates_stale_');
      final feedServer = WttStreamingServer(
        httpPort: 18094,
        udpPort: 18095,
        binDirsOverride: [tempDir.path],
      );
      try {
        final now = DateTime.now();
        final staleTime = now.subtract(const Duration(days: 1));
        final nowEpoch = (now.millisecondsSinceEpoch / 1000).round();

        final pixel9File = File('${tempDir.path}/wtt-organizer-pixel9.apk')..writeAsBytesSync([1, 2, 3]);
        pixel9File.setLastModifiedSync(staleTime);

        final universalFile = File('${tempDir.path}/wtt-organizer-release.apk')..writeAsBytesSync([4, 5, 6]);
        universalFile.setLastModifiedSync(now);

        File('${tempDir.path}/.build_version.json').writeAsStringSync(jsonEncode({
          'build_number': '$nowEpoch',
          'git_commit': 'abc1234',
          'timestamp': nowEpoch,
        }));

        await feedServer.start();

        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18094/api/updates/latest'));
        final resp = await req.close();
        final body = await resp.transform(utf8.decoder).join();
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        final json = jsonDecode(body) as Map<String, dynamic>;
        expect(json['download_url'], endsWith('/download/wtt-organizer-release.apk'));
        expect(json['build_number'], equals('$nowEpoch'));
        expect(json['git_commit'], equals('abc1234'));
      } finally {
        await feedServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    test('GET /api/updates/latest uses per-APK version sidecar and prefers fresh pixel9 for phone and universal over stale tv for target=tv', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_updates_sidecar_');
      final feedServer = WttStreamingServer(
        httpPort: 18096,
        udpPort: 18097,
        binDirsOverride: [tempDir.path],
      );
      try {
        final now = DateTime.now();
        final staleTvTime = now.subtract(const Duration(days: 2));
        final universalTime = now.subtract(const Duration(minutes: 10));

        final tvFile = File('${tempDir.path}/wtt-organizer-tv.apk')..writeAsBytesSync([1]);
        tvFile.setLastModifiedSync(staleTvTime);

        final universalFile = File('${tempDir.path}/wtt-organizer-release.apk')..writeAsBytesSync([2]);
        universalFile.setLastModifiedSync(universalTime);
        File('${tempDir.path}/.wtt-organizer-release.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797062000',
          'git_commit': 'rel1111',
          'timestamp': 1797062000,
          'apk': 'wtt-organizer-release.apk',
        }));

        final pixel9File = File('${tempDir.path}/wtt-organizer-pixel9.apk')..writeAsBytesSync([3]);
        pixel9File.setLastModifiedSync(now);
        File('${tempDir.path}/.wtt-organizer-pixel9.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797062999',
          'git_commit': 'pix2222',
          'timestamp': 1797062999,
          'apk': 'wtt-organizer-pixel9.apk',
        }));

        await feedServer.start();

        final client = HttpClient();

        final phoneReq = await client.getUrl(Uri.parse('http://127.0.0.1:18096/api/updates/latest'));
        final phoneResp = await phoneReq.close();
        final phoneJson = jsonDecode(await phoneResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(phoneResp.statusCode, equals(HttpStatus.ok));
        expect(phoneJson['download_url'], endsWith('/download/wtt-organizer-pixel9.apk'));
        expect(phoneJson['build_number'], equals('1797062999'));
        expect(phoneJson['git_commit'], equals('pix2222'));

        final tvReq = await client.getUrl(Uri.parse('http://127.0.0.1:18096/api/updates/latest?target=tv'));
        final tvResp = await tvReq.close();
        final tvJson = jsonDecode(await tvResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(tvResp.statusCode, equals(HttpStatus.ok));
        expect(tvJson['download_url'], endsWith('/download/wtt-organizer-release.apk'));
        expect(tvJson['build_number'], equals('1797062000'));
        expect(tvJson['git_commit'], equals('rel1111'));

        client.close();
      } finally {
        await feedServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    test('GET /api/updates/latest ignores emulator/debug APKs and prefers server sidecar over .server_build_version.json', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_updates_ignore_');
      final feedServer = WttStreamingServer(
        httpPort: 18098,
        udpPort: 18099,
        binDirsOverride: [tempDir.path],
      );
      try {
        final now = DateTime.now();
        final earlier = now.subtract(const Duration(minutes: 10));

        final pixel9File = File('${tempDir.path}/wtt-organizer-pixel9.apk')..writeAsBytesSync([1]);
        pixel9File.setLastModifiedSync(earlier);
        File('${tempDir.path}/.wtt-organizer-pixel9.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797062500',
          'git_commit': 'pix1111',
          'timestamp': 1797062500,
          'apk': 'wtt-organizer-pixel9.apk',
        }));

        // Newer emulator & debug APKs must NEVER be served to phones/TVs
        final emuFile = File('${tempDir.path}/wtt-organizer-emulator.apk')..writeAsBytesSync([2]);
        emuFile.setLastModifiedSync(now);
        final dbgFile = File('${tempDir.path}/wtt-organizer.apk')..writeAsBytesSync([3]);
        dbgFile.setLastModifiedSync(now);

        final srvFile = File('${tempDir.path}/wtt-server.apk')..writeAsBytesSync([4]);
        srvFile.setLastModifiedSync(now);
        File('${tempDir.path}/.server_build_version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797000001',
          'git_commit': 'old0000',
        }));
        File('${tempDir.path}/.wtt-server.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797063333',
          'git_commit': 'srv3333',
        }));

        await feedServer.start();

        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18098/api/updates/latest'));
        final resp = await req.close();
        final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        expect(json['download_url'], endsWith('/download/wtt-organizer-pixel9.apk'));
        expect(json['build_number'], equals('1797062500'));
        expect(json['server_build_number'], equals('1797063333'));
      } finally {
        await feedServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });
  });
}
