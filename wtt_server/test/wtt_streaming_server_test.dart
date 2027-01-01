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
        final universalTs = (universalTime.millisecondsSinceEpoch / 1000).round();
        final pixel9Ts = (now.millisecondsSinceEpoch / 1000).round();

        final tvFile = File('${tempDir.path}/wtt-organizer-tv.apk')..writeAsBytesSync([1]);
        tvFile.setLastModifiedSync(staleTvTime);

        final universalFile = File('${tempDir.path}/wtt-organizer-release.apk')..writeAsBytesSync([2]);
        universalFile.setLastModifiedSync(universalTime);
        File('${tempDir.path}/.wtt-organizer-release.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '$universalTs',
          'git_commit': 'rel1111',
          'timestamp': universalTs,
          'apk': 'wtt-organizer-release.apk',
        }));

        final pixel9File = File('${tempDir.path}/wtt-organizer-pixel9.apk')..writeAsBytesSync([3]);
        pixel9File.setLastModifiedSync(now);
        File('${tempDir.path}/.wtt-organizer-pixel9.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '$pixel9Ts',
          'git_commit': 'pix2222',
          'timestamp': pixel9Ts,
          'apk': 'wtt-organizer-pixel9.apk',
        }));

        await feedServer.start();

        final client = HttpClient();

        final defaultReq = await client.getUrl(Uri.parse('http://127.0.0.1:18096/api/updates/latest'));
        final defaultResp = await defaultReq.close();
        final defaultJson = jsonDecode(await defaultResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(defaultResp.statusCode, equals(HttpStatus.ok));
        expect(defaultJson['download_url'], endsWith('/download/wtt-organizer-release.apk'));
        expect(defaultJson['build_number'], equals('$universalTs'));
        expect(defaultJson['git_commit'], equals('rel1111'));

        final arm64Req = await client.getUrl(Uri.parse('http://127.0.0.1:18096/api/updates/latest?abi=arm64-v8a'));
        final arm64Resp = await arm64Req.close();
        final arm64Json = jsonDecode(await arm64Resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(arm64Resp.statusCode, equals(HttpStatus.ok));
        expect(arm64Json['download_url'], endsWith('/download/wtt-organizer-pixel9.apk'));
        expect(arm64Json['build_number'], equals('$pixel9Ts'));
        expect(arm64Json['git_commit'], equals('pix2222'));

        final tvReq = await client.getUrl(Uri.parse('http://127.0.0.1:18096/api/updates/latest?target=tv'));
        final tvResp = await tvReq.close();
        final tvJson = jsonDecode(await tvResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(tvResp.statusCode, equals(HttpStatus.ok));
        expect(tvJson['download_url'], endsWith('/download/wtt-organizer-release.apk'));
        expect(tvJson['build_number'], equals('$universalTs'));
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

    test('GET /api/updates/latest never serves Play-flavor or debug-variant APKs to GitHub clients', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_updates_play_');
      final feedServer = WttStreamingServer(
        httpPort: 18132,
        udpPort: 18133,
        binDirsOverride: [tempDir.path],
      );
      try {
        final now = DateTime.now();
        final earlier = now.subtract(const Duration(minutes: 10));

        final releaseFile = File('${tempDir.path}/wtt-organizer-release.apk')..writeAsBytesSync([1]);
        releaseFile.setLastModifiedSync(earlier);
        File('${tempDir.path}/.wtt-organizer-release.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797062400',
          'git_commit': 'gh0001',
          'flavor': 'github',
          'timestamp': 1797062400,
          'apk': 'wtt-organizer-release.apk',
        }));

        final pixel9File = File('${tempDir.path}/wtt-organizer-pixel9.apk')..writeAsBytesSync([2]);
        pixel9File.setLastModifiedSync(earlier);
        File('${tempDir.path}/.wtt-organizer-pixel9.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797062500',
          'git_commit': 'gh0002',
          'flavor': 'github',
          'timestamp': 1797062500,
          'apk': 'wtt-organizer-pixel9.apk',
        }));

        for (final entry in const [
          ('wtt-organizer-play.apk', 'play'),
          ('wtt-organizer-play-pixel9.apk', 'play'),
          ('wtt-organizer-play-tv.apk', 'play'),
          ('wtt-organizer-pixel9-debug.apk', 'github'),
        ]) {
          final f = File('${tempDir.path}/${entry.$1}')..writeAsBytesSync([9]);
          f.setLastModifiedSync(now);
          File('${tempDir.path}/.${entry.$1}.version.json').writeAsStringSync(jsonEncode({
            'build_number': '1799999999',
            'git_commit': 'bad999',
            'flavor': entry.$2,
            'timestamp': 1799999999,
            'apk': entry.$1,
          }));
        }

        await feedServer.start();
        final client = HttpClient();
        try {
          for (final c in const [
            ('', 'wtt-organizer-release.apk'),
            ('?abi=arm64-v8a', 'wtt-organizer-pixel9.apk'),
            ('?target=tv', 'wtt-organizer-release.apk'),
          ]) {
            final req = await client.getUrl(Uri.parse('http://127.0.0.1:18132/api/updates/latest${c.$1}'));
            final resp = await req.close();
            final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
            expect(resp.statusCode, equals(HttpStatus.ok));
            expect(json['download_url'], endsWith('/download/${c.$2}'));
            expect(json['download_url'], isNot(contains('-play')));
            expect(json['download_url'], isNot(contains('debug')));
          }
        } finally {
          client.close();
        }
      } finally {
        await feedServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    test('WttStreamingServer.buildYtDlpArgs omits --cookies when cookiesPath is null and includes --cookies when provided', () {
      final cookieless = WttStreamingServer.buildYtDlpArgs(
        'abc123',
        denoPath: '/bin/deno',
      );
      expect(cookieless, isNot(contains('--cookies')));
      expect(cookieless, containsAllInOrder(['--js-runtimes', 'deno:/bin/deno']));
      expect(cookieless.last, equals('https://www.youtube.com/watch?v=abc123'));

      final withCookies = WttStreamingServer.buildYtDlpArgs(
        'abc123',
        denoPath: '/bin/deno',
        cookiesPath: '/tmp/c.txt',
      );
      expect(withCookies, containsAllInOrder(['--cookies', '/tmp/c.txt']));
      expect(withCookies.last, equals('https://www.youtube.com/watch?v=abc123'));
    });

    test('GET /stream/ retries same newly-extracted URL on transient 403 without re-extracting manifest', () async {
      int requestCount = 0;
      int extractCount = 0;
      final transientUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      transientUpstream.listen((req) async {
        requestCount++;
        if (requestCount <= 2) {
          req.response.statusCode = HttpStatus.forbidden;
          req.response.write('Forbidden');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-range', 'bytes 0-2/100');
          req.response.headers.set('content-length', '3');
          req.response.add([7, 7, 7]);
          await req.response.close();
        }
      });

      final transientServer = WttStreamingServer(
        httpPort: 18100,
        udpPort: 18101,
        transientRetryDelay: const Duration(milliseconds: 10),
        manifestExtractorOverride: (_) async {
          extractCount++;
          return {
            'id': 'transient_vid',
            'formats': [
              {
                'format_id': '303',
                'url': 'http://${transientUpstream.address.address}:${transientUpstream.port}/stream_v$extractCount',
                'vcodec': 'vp9',
                'height': 1080,
              }
            ],
          };
        },
      );
      await transientServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18100/stream/transient_vid?itag=303'));
        req.headers.set('range', 'bytes=0-2');
        final resp = await req.close();
        final bytes = await resp.fold<List<int>>([], (prev, elem) => prev..addAll(elem));
        client.close();

        expect(resp.statusCode, equals(HttpStatus.partialContent));
        expect(bytes, equals([7, 7, 7]));
        expect(requestCount, equals(3));
        expect(extractCount, equals(1));
      } finally {
        await transientServer.stop();
        await transientUpstream.close(force: true);
      }
    });

    test('GET /stream/ evicts cache and re-extracts manifest on 410 Gone (and persistent 403)', () async {
      int extractCount = 0;
      final goneUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      goneUpstream.listen((req) async {
        if (req.uri.path == '/v1') {
          req.response.statusCode = HttpStatus.gone;
          req.response.write('Gone');
          await req.response.close();
        } else if (req.uri.path == '/v2') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-range', 'bytes 0-1/100');
          req.response.headers.set('content-length', '2');
          req.response.add([4, 2]);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final goneServer = WttStreamingServer(
        httpPort: 18102,
        udpPort: 18103,
        transientRetryDelay: const Duration(milliseconds: 10),
        manifestExtractorOverride: (_) async {
          extractCount++;
          return {
            'id': 'gone_vid',
            'formats': [
              {
                'format_id': '137',
                'url': 'http://${goneUpstream.address.address}:${goneUpstream.port}/v$extractCount',
                'vcodec': 'avc1',
                'height': 1080,
              }
            ],
          };
        },
      );
      await goneServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18102/stream/gone_vid?itag=137'));
        req.headers.set('range', 'bytes=0-1');
        final resp = await req.close();
        final bytes = await resp.fold<List<int>>([], (prev, elem) => prev..addAll(elem));
        client.close();

        expect(resp.statusCode, equals(HttpStatus.partialContent));
        expect(bytes, equals([4, 2]));
        expect(extractCount, equals(2));
      } finally {
        await goneServer.stop();
        await goneUpstream.close(force: true);
      }
    });

    test('GET /stream/ evicts cache and re-extracts manifest on persistent 403', () async {
      int extractCount = 0;
      final persistUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      persistUpstream.listen((req) async {
        if (req.uri.path == '/v1') {
          req.response.statusCode = HttpStatus.forbidden;
          req.response.write('Forbidden');
          await req.response.close();
        } else if (req.uri.path == '/v2') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-range', 'bytes 0-1/100');
          req.response.headers.set('content-length', '2');
          req.response.add([8, 9]);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final persistServer = WttStreamingServer(
        httpPort: 18104,
        udpPort: 18105,
        transientRetryDelay: const Duration(milliseconds: 10),
        manifestExtractorOverride: (_) async {
          extractCount++;
          return {
            'id': 'persist_403_vid',
            'formats': [
              {
                'format_id': '303',
                'url': 'http://${persistUpstream.address.address}:${persistUpstream.port}/v$extractCount',
                'vcodec': 'vp9',
                'height': 1080,
              }
            ],
          };
        },
      );
      await persistServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18104/stream/persist_403_vid?itag=303'));
        req.headers.set('range', 'bytes=0-1');
        final resp = await req.close();
        final bytes = await resp.fold<List<int>>([], (prev, elem) => prev..addAll(elem));
        client.close();

        expect(resp.statusCode, equals(HttpStatus.partialContent));
        expect(bytes, equals([8, 9]));
        expect(extractCount, equals(2));
      } finally {
        await persistServer.stop();
        await persistUpstream.close(force: true);
      }
    });

    test('GET /api/manifest/ falls back to cookies only when cookieless extraction fails', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_cookies_fb_');
      final cookieFile = File('${tempDir.path}/cookies.txt')..writeAsStringSync('# Netscape HTTP Cookie File\n');
      final calls = <List<String>>[];

      final fbServer = WttStreamingServer(
        httpPort: 18106,
        udpPort: 18107,
        cookiesPath: cookieFile.path,
        processRunnerOverride: (exe, args) async {
          calls.add(args);
          if (!args.contains('--cookies')) {
            return ProcessResult(1, 1, '', 'Sign in to confirm');
          }
          return ProcessResult(
            2,
            0,
            jsonEncode({
              'id': 'cookie_vid',
              'formats': [
                {'format_id': '303', 'url': 'http://127.0.0.1/v', 'height': 1080}
              ],
            }),
            '',
          );
        },
      );
      await fbServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18106/api/manifest/cookie_vid'));
        final resp = await req.close();
        final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        expect(json['id'], equals('cookie_vid'));
        expect(calls.length, equals(2));
        expect(calls[0], isNot(contains('--cookies')));
        expect(calls[1], containsAllInOrder(['--cookies', cookieFile.path]));
      } finally {
        await fbServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    test('GET /api/resolve/ prefers 312 (avc1) over 617 (vp09) and pairs HLS 234 even when acodec is null and 233 precedes 234', () async {
      final hlsPolicyServer = WttStreamingServer(
        httpPort: 18108,
        udpPort: 18109,
        manifestExtractorOverride: (_) async => {
          'id': 'visionos_vid',
          'formats': [
            {
              'format_id': '233',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/233/index.m3u8',
              'vcodec': 'none',
              'acodec': null,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '234',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/234/index.m3u8',
              'vcodec': 'none',
              'acodec': null,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '140',
              'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
              'vcodec': 'none',
              'acodec': 'mp4a.40.2',
              'abr': 129.0,
              'protocol': 'https',
            },
            {
              'format_id': '312',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/312/index.m3u8',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '617',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/617/index.m3u8',
              'vcodec': 'vp09.00.41.08',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
          ],
        },
      );
      await hlsPolicyServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18108/api/resolve/visionos_vid'));
        final resp = await req.close();
        final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        final streams = json['videoStreams'] as List<dynamic>;
        expect(streams.first['height'], equals(1080));
        expect(streams.first['url'], contains('/itag/312/'));
        expect(json['audioUrl'], contains('/itag/234/'));
      } finally {
        await hlsPolicyServer.stop();
      }
    });

    test('GET /api/resolve/:id?refresh=1 evicts manifest cache and re-extracts', () async {
      int extractCount = 0;
      final refreshServer = WttStreamingServer(
        httpPort: 18110,
        udpPort: 18111,
        manifestExtractorOverride: (_) async {
          extractCount++;
          return {
            'id': 'refresh_vid',
            'formats': [
              {
                'format_id': '312',
                'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/v/$extractCount/itag/312/index.m3u8',
                'vcodec': 'avc1.64002A',
                'acodec': 'none',
                'height': 1080,
                'protocol': 'm3u8_native',
              },
            ],
          };
        },
      );
      await refreshServer.start();
      try {
        final client = HttpClient();

        final req1 = await client.getUrl(Uri.parse('http://127.0.0.1:18110/api/resolve/refresh_vid'));
        final json1 = jsonDecode(await (await req1.close()).transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(extractCount, equals(1));
        expect((json1['videoStreams'] as List).first['url'], contains('/v/1/'));

        final req2 = await client.getUrl(Uri.parse('http://127.0.0.1:18110/api/resolve/refresh_vid?refresh=1'));
        final json2 = jsonDecode(await (await req2.close()).transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(extractCount, equals(2));
        expect((json2['videoStreams'] as List).first['url'], contains('/v/2/'));

        client.close();
      } finally {
        await refreshServer.stop();
      }
    });

    test('GET /api/resolve/ returns isLive and virtual /hls/ URLs with start_sq for live manifests', () async {
      final liveResolveServer = WttStreamingServer(
        httpPort: 18112,
        udpPort: 18113,
        manifestExtractorOverride: (_) async => {
          'id': 'live_vid',
          'is_live': true,
          'live_status': 'is_live',
          'formats': [
            {
              'format_id': '234',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/234/index.m3u8',
              'vcodec': 'none',
              'acodec': null,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '312',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/312/index.m3u8',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
          ],
        },
      );
      await liveResolveServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18112/api/resolve/live_vid?start_sq=500'));
        final resp = await req.close();
        final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        expect(json['isLive'], isTrue);
        final streams = json['videoStreams'] as List<dynamic>;
        expect(streams.first['url'], contains('/hls/live_vid/312.m3u8?start_sq=500'));
        expect(json['audioUrl'], contains('/hls/live_vid/234.m3u8?start_sq=500'));
      } finally {
        await liveResolveServer.stop();
      }
    });

    test('GET /hls/:id/:itag.m3u8 synthesizes full DVR EVENT playlist with Range probe (never HEAD) and clamps expired sq', () async {
      final probeMethods = <String>[];
      final probedSqs = <int>[];
      late HttpServer upstream;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.path == '/m3u8/312') {
          final hostUrl = 'http://${upstream.address.address}:${upstream.port}';
          final playlist = [
            '#EXTM3U',
            '#EXT-X-VERSION:3',
            '#EXT-X-TARGETDURATION:5',
            '#EXT-X-MEDIA-SEQUENCE:1687',
            for (int sq = 1687; sq <= 1690; sq++) ...[
              '#EXTINF:5.0,',
              '$hostUrl/seg/312/sq/$sq/dur/5.000/file/seg.ts',
            ],
          ].join('\n');
          req.response.statusCode = HttpStatus.ok;
          req.response.write(playlist);
          await req.response.close();
          return;
        }
        if (req.uri.path.contains('/seg/312/sq/')) {
          probeMethods.add(req.method);
          final m = RegExp(r'/sq/(\d+)/').firstMatch(req.uri.path);
          final sq = int.parse(m!.group(1)!);
          probedSqs.add(sq);
          if (sq >= 500) {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.add([0x47, 0x40, 0x00, 0x10]);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final hlsServer = WttStreamingServer(
        httpPort: 18114,
        udpPort: 18115,
        manifestExtractorOverride: (_) async => {
          'id': 'live_dvr_vid',
          'is_live': true,
          'live_status': 'is_live',
          'formats': [
            {
              'format_id': '312',
              'url': 'http://${upstream.address.address}:${upstream.port}/m3u8/312',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
          ],
        },
      );
      await hlsServer.start();
      try {
        final client = HttpClient();

        // 1. start_sq=500 -> should synthesize 500..1690 as EVENT playlist with TIME-OFFSET=0
        final req1 = await client.getUrl(Uri.parse('http://127.0.0.1:18114/hls/live_dvr_vid/312.m3u8?start_sq=500'));
        final resp1 = await req1.close();
        final body1 = await resp1.transform(utf8.decoder).join();
        expect(resp1.statusCode, equals(HttpStatus.ok));
        expect(probeMethods, everyElement(equals('GET')));
        expect(body1, contains('#EXT-X-PLAYLIST-TYPE:EVENT'));
        expect(body1, contains('#EXT-X-MEDIA-SEQUENCE:500'));
        expect(body1, contains('#EXT-X-START:TIME-OFFSET=0,PRECISE=YES'));
        expect(body1, contains('/sq/500/'));
        expect(body1, contains('/sq/1690/'));
        expect(body1, isNot(contains('#EXT-X-ENDLIST')));

        // 2. Expired start_sq=10 -> binary-searches and clamps cleanly to sq=500
        probedSqs.clear();
        final req2 = await client.getUrl(Uri.parse('http://127.0.0.1:18114/hls/live_dvr_vid/312.m3u8?start_sq=10'));
        final resp2 = await req2.close();
        final body2 = await resp2.transform(utf8.decoder).join();
        expect(resp2.statusCode, equals(HttpStatus.ok));
        expect(body2, contains('#EXT-X-MEDIA-SEQUENCE:500'));
        expect(body2, isNot(contains('/sq/10/')));
        expect(body2, contains('/sq/500/'));

        // Repeated request for start_sq=10 should hit cached earliest sq with 0 extra segment probes
        final probesAfterClamp = probedSqs.length;
        expect(probesAfterClamp, greaterThan(0));
        final req2Repeat = await client.getUrl(Uri.parse('http://127.0.0.1:18114/hls/live_dvr_vid/312.m3u8?start_sq=10'));
        await (await req2Repeat.close()).drain();
        expect(probedSqs.length, equals(probesAfterClamp));

        // 3. No start_sq -> live edge playlist (1687..1690) without ENDLIST
        final req3 = await client.getUrl(Uri.parse('http://127.0.0.1:18114/hls/live_dvr_vid/312.m3u8'));
        final resp3 = await req3.close();
        final body3 = await resp3.transform(utf8.decoder).join();
        expect(resp3.statusCode, equals(HttpStatus.ok));
        expect(body3, contains('#EXT-X-MEDIA-SEQUENCE:1687'));
        expect(body3, isNot(contains('/sq/500/')));
        expect(body3, isNot(contains('#EXT-X-ENDLIST')));

        client.close();
      } finally {
        await hlsServer.stop();
        await upstream.close(force: true);
      }
    });

    test('GET /hls/:id/:itag shares clamped earliest valid sq across video and audio to preserve AV sync', () async {
      late HttpServer upstream;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      int availableFrom = 500;
      upstream.listen((req) async {
        if (req.uri.path == '/m3u8/312' || req.uri.path == '/m3u8/234') {
          final itag = req.uri.path.split('/').last;
          final hostUrl = 'http://${upstream.address.address}:${upstream.port}';
          final playlist = [
            '#EXTM3U',
            '#EXT-X-VERSION:3',
            '#EXT-X-TARGETDURATION:5',
            '#EXT-X-MEDIA-SEQUENCE:1687',
            for (int sq = 1687; sq <= 1688; sq++) ...[
              '#EXTINF:5.0,',
              '$hostUrl/seg/$itag/sq/$sq/file/seg.ts',
            ],
          ].join('\n');
          req.response.statusCode = HttpStatus.ok;
          req.response.write(playlist);
          await req.response.close();
          return;
        }
        if (req.uri.path.contains('/sq/')) {
          final m = RegExp(r'/sq/(\d+)/').firstMatch(req.uri.path);
          final sq = int.parse(m!.group(1)!);
          if (sq >= availableFrom) {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.add([1, 2, 3]);
          } else {
            req.response.statusCode = HttpStatus.notFound;
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final syncServer = WttStreamingServer(
        httpPort: 18116,
        udpPort: 18117,
        manifestExtractorOverride: (_) async => {
          'id': 'sync_dvr_vid',
          'is_live': true,
          'live_status': 'is_live',
          'formats': [
            {
              'format_id': '234',
              'url': 'http://${upstream.address.address}:${upstream.port}/m3u8/234',
              'vcodec': 'none',
              'acodec': null,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '312',
              'url': 'http://${upstream.address.address}:${upstream.port}/m3u8/312',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
          ],
        },
      );
      await syncServer.start();
      try {
        final client = HttpClient();

        final vReq = await client.getUrl(Uri.parse('http://127.0.0.1:18116/hls/sync_dvr_vid/312.m3u8?start_sq=10'));
        final vBody = await (await vReq.close()).transform(utf8.decoder).join();
        // Simulate DVR advancing 1 segment before audio playlist is fetched
        availableFrom = 501;
        final aReq = await client.getUrl(Uri.parse('http://127.0.0.1:18116/hls/sync_dvr_vid/234.m3u8?start_sq=10'));
        final aBody = await (await aReq.close()).transform(utf8.decoder).join();
        client.close();

        expect(vBody, contains('#EXT-X-MEDIA-SEQUENCE:500'));
        expect(aBody, contains('#EXT-X-MEDIA-SEQUENCE:500'));
      } finally {
        await syncServer.stop();
        await upstream.close(force: true);
      }
    });

    test('GET /api/resolve/ with start_sq wraps only HLS formats in /hls/ and keeps DASH formats on /stream/', () async {
      final mixedServer = WttStreamingServer(
        httpPort: 18118,
        udpPort: 18119,
        manifestExtractorOverride: (_) async => {
          'id': 'mixed_live_vid',
          'is_live': true,
          'live_status': 'is_live',
          'formats': [
            {
              'format_id': '140',
              'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
              'vcodec': 'none',
              'acodec': 'mp4a.40.2',
              'abr': 128.0,
              'protocol': 'https',
            },
            {
              'format_id': '312',
              'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/312/index.m3u8',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
            {
              'format_id': '135',
              'url': 'https://rr1.googlevideo.com/videoplayback?itag=135',
              'vcodec': 'avc1.4d401f',
              'acodec': 'none',
              'height': 480,
              'protocol': 'https',
            },
          ],
        },
      );
      await mixedServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18118/api/resolve/mixed_live_vid?start_sq=500'));
        final resp = await req.close();
        final json = jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        final streams = json['videoStreams'] as List<dynamic>;
        final s1080 = streams.firstWhere((s) => s['height'] == 1080);
        final s480 = streams.firstWhere((s) => s['height'] == 480);
        expect(s1080['url'], contains('/hls/mixed_live_vid/312.m3u8?start_sq=500'));
        expect(s480['url'], contains('/stream/mixed_live_vid?itag=135'));
        expect(json['audioUrl'], contains('/stream/mixed_live_vid?itag=140'));
      } finally {
        await mixedServer.stop();
      }
    });

    test('GET /hls/:id/:itag.m3u8 emits EXT-X-PLAYLIST-TYPE:EVENT even when start_sq is clamped upward', () async {
      late HttpServer upstream;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.path == '/m3u8/312') {
          final hostUrl = 'http://${upstream.address.address}:${upstream.port}';
          final playlist = [
            '#EXTM3U',
            '#EXT-X-VERSION:3',
            '#EXT-X-TARGETDURATION:5',
            '#EXT-X-MEDIA-SEQUENCE:1687',
            for (int sq = 1687; sq <= 1688; sq++) ...[
              '#EXTINF:5.0,',
              '$hostUrl/seg/312/sq/$sq/file/seg.ts',
            ],
          ].join('\n');
          req.response.statusCode = HttpStatus.ok;
          req.response.write(playlist);
          await req.response.close();
          return;
        }
        if (req.uri.path.contains('/sq/')) {
          final m = RegExp(r'/sq/(\d+)/').firstMatch(req.uri.path);
          final sq = int.parse(m!.group(1)!);
          req.response.statusCode = sq >= 500 ? HttpStatus.partialContent : HttpStatus.notFound;
          if (sq >= 500) req.response.add([1, 2, 3]);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final clampEventServer = WttStreamingServer(
        httpPort: 18120,
        udpPort: 18121,
        manifestExtractorOverride: (_) async => {
          'id': 'clamp_event_vid',
          'is_live': true,
          'live_status': 'is_live',
          'formats': [
            {
              'format_id': '312',
              'url': 'http://${upstream.address.address}:${upstream.port}/m3u8/312',
              'vcodec': 'avc1.64002A',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'm3u8_native',
            },
          ],
        },
      );
      await clampEventServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18120/hls/clamp_event_vid/312.m3u8?start_sq=10'));
        final resp = await req.close();
        final body = await resp.transform(utf8.decoder).join();
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        expect(body, contains('#EXT-X-MEDIA-SEQUENCE:500'));
        expect(body, contains('#EXT-X-PLAYLIST-TYPE:EVENT'));
      } finally {
        await clampEventServer.stop();
        await upstream.close(force: true);
      }
    });

    test('GET /api/resolve/ rewrites post_live http_dash_segments formats to /dash_hls/ VOD playlists and /dash_seg/ proxies fragments', () async {
      late HttpServer upstream;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final m = RegExp(r'^/frag/(\d+)/(\d+)$').firstMatch(req.uri.path);
        if (m != null) {
          final itag = m.group(1)!;
          final sq = int.parse(m.group(2)!);
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set('content-type', itag == '303' ? 'video/webm' : 'audio/mp4');
          req.response.add([int.parse(itag) & 0xFF, sq]);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final hostUrl = 'http://${upstream.address.address}:${upstream.port}';
      final dashHlsServer = WttStreamingServer(
        httpPort: 18122,
        udpPort: 18123,
        manifestExtractorOverride: (_) async => {
          'id': 'post_live_vid',
          'is_live': false,
          'live_status': 'post_live',
          'formats': [
            {
              'format_id': '140',
              'ext': 'm4a',
              'url': '$hostUrl/frag/140/2',
              'vcodec': 'none',
              'acodec': 'mp4a.40.2',
              'abr': 128.0,
              'protocol': 'http_dash_segments',
              'fragments': [
                {'url': '$hostUrl/frag/140/0', 'duration': 5.0},
                {'url': '$hostUrl/frag/140/1', 'duration': 5.0},
                {'url': '$hostUrl/frag/140/2', 'duration': 4.5},
              ],
            },
            {
              'format_id': '303',
              'ext': 'webm',
              'url': '$hostUrl/frag/303/2',
              'vcodec': 'vp9',
              'acodec': 'none',
              'height': 1080,
              'protocol': 'http_dash_segments',
              'fragments': [
                {'url': '$hostUrl/frag/303/0', 'duration': 5.0},
                {'url': '$hostUrl/frag/303/1', 'duration': 5.0},
                {'url': '$hostUrl/frag/303/2', 'duration': 4.5},
              ],
            },
          ],
        },
      );
      await dashHlsServer.start();
      try {
        final client = HttpClient();
        final rReq = await client.getUrl(Uri.parse('http://127.0.0.1:18122/api/resolve/post_live_vid'));
        final rResp = await rReq.close();
        final rJson = jsonDecode(await rResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(rResp.statusCode, equals(HttpStatus.ok));
        expect((rJson['videoStreams'] as List).first['url'], contains('/dash_hls/post_live_vid/303.m3u8'));
        expect(rJson['audioUrl'], contains('/dash_hls/post_live_vid/140.m3u8'));

        final vPlReq = await client.getUrl(Uri.parse('http://127.0.0.1:18122/dash_hls/post_live_vid/303.m3u8'));
        final vPlBody = await (await vPlReq.close()).transform(utf8.decoder).join();
        expect(vPlBody, contains('#EXT-X-PLAYLIST-TYPE:VOD'));
        expect(vPlBody, contains('#EXT-X-ENDLIST'));
        expect(vPlBody, contains('http://127.0.0.1:18122/dash_seg/post_live_vid/303/0.mkv'));
        expect(vPlBody, contains('http://127.0.0.1:18122/dash_seg/post_live_vid/303/2.mkv'));

        final aPlReq = await client.getUrl(Uri.parse('http://127.0.0.1:18122/dash_hls/post_live_vid/140.m3u8'));
        final aPlBody = await (await aPlReq.close()).transform(utf8.decoder).join();
        expect(aPlBody, contains('http://127.0.0.1:18122/dash_seg/post_live_vid/140/0.m4s'));
        expect(aPlBody, contains('http://127.0.0.1:18122/dash_seg/post_live_vid/140/2.m4s'));

        final segReq = await client.getUrl(Uri.parse('http://127.0.0.1:18122/dash_seg/post_live_vid/303/1.mkv'));
        final segResp = await segReq.close();
        final segBytes = await segResp.fold<List<int>>([], (p, e) => p..addAll(e));
        expect(segResp.statusCode, equals(HttpStatus.ok));
        expect(segBytes, equals([303 & 0xFF, 1]));
        client.close();
      } finally {
        await dashHlsServer.stop();
        await upstream.close(force: true);
      }
    });

    test('GET /dash_seg/ self-heals on HTTP 403/410 by evicting manifest cache and re-extracting', () async {
      int extractCount = 0;
      late HttpServer upstream;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        if (req.uri.path == '/v1/seg') {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
        } else if (req.uri.path == '/v2/seg') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add([9, 8, 7]);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final hostUrl = 'http://${upstream.address.address}:${upstream.port}';
      final healDashServer = WttStreamingServer(
        httpPort: 18124,
        udpPort: 18125,
        manifestExtractorOverride: (_) async {
          extractCount++;
          return {
            'id': 'dash_heal_vid',
            'is_live': false,
            'live_status': 'post_live',
            'formats': [
              {
                'format_id': '303',
                'ext': 'webm',
                'url': '$hostUrl/v$extractCount/seg',
                'vcodec': 'vp9',
                'height': 1080,
                'protocol': 'http_dash_segments',
                'fragments': [
                  {'url': '$hostUrl/v$extractCount/seg', 'duration': 5.0},
                ],
              },
            ],
          };
        },
      );
      await healDashServer.start();
      try {
        final client = HttpClient();
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:18124/dash_seg/dash_heal_vid/303/0.webm'));
        final resp = await req.close();
        final bytes = await resp.fold<List<int>>([], (p, e) => p..addAll(e));
        client.close();

        expect(resp.statusCode, equals(HttpStatus.ok));
        expect(bytes, equals([9, 8, 7]));
        expect(extractCount, equals(2));
      } finally {
        await healDashServer.stop();
        await upstream.close(force: true);
      }
    });

    test('GET /api/updates/latest defaults to universal, serves pixel9 for target=pixel9, and never serves pixel9 for target=tv or armeabi-v7a', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_updates_abi_');
      final feedServer = WttStreamingServer(
        httpPort: 18126,
        udpPort: 18127,
        binDirsOverride: [tempDir.path],
      );
      final client = HttpClient();
      try {
        final now = DateTime.now();

        File('${tempDir.path}/wtt-organizer-release.apk')
          ..writeAsBytesSync([1])
          ..setLastModifiedSync(now);
        File('${tempDir.path}/.wtt-organizer-release.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797065000',
          'git_commit': 'univ500',
        }));

        File('${tempDir.path}/wtt-organizer-pixel9.apk')
          ..writeAsBytesSync([2])
          ..setLastModifiedSync(now);
        File('${tempDir.path}/.wtt-organizer-pixel9.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797065100',
          'git_commit': 'pix510',
        }));

        File('${tempDir.path}/wtt-organizer-tv.apk')
          ..writeAsBytesSync([3])
          ..setLastModifiedSync(now.add(const Duration(seconds: 60)));
        File('${tempDir.path}/.wtt-organizer-tv.apk.version.json').writeAsStringSync(jsonEncode({
          'build_number': '1797065200',
          'git_commit': 'tv520',
        }));

        await feedServer.start();

        Future<Map<String, dynamic>> fetchFeed(String query) async {
          final req = await client.getUrl(Uri.parse('http://127.0.0.1:18126/api/updates/latest$query'));
          final resp = await req.close();
          return jsonDecode(await resp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        }

        final pixJson = await fetchFeed('?target=pixel9');
        expect(pixJson['download_url'], endsWith('/download/wtt-organizer-pixel9.apk'));

        for (final query in [
          '?abi=armeabi-v7a',
          '?abi=armeabi',
          '?abi=x86',
          '?target=pixel9&abi=ARMEABI-V7A',
        ]) {
          final res = await fetchFeed(query);
          expect(
            res['download_url'],
            endsWith('/download/wtt-organizer-release.apk'),
            reason: 'Non-TV 32-bit query $query must select universal release APK even when tv APK is fresher',
          );
        }

        final tvArmv7Json = await fetchFeed('?target=TV&abi=ARMEABI-V7A');
        expect(tvArmv7Json['download_url'], endsWith('/download/wtt-organizer-tv.apk'));

        File('${tempDir.path}/wtt-organizer-tv.apk').deleteSync();

        final tvArm64Json = await fetchFeed('?target=tv&abi=arm64-v8a');
        expect(tvArm64Json['download_url'], endsWith('/download/wtt-organizer-release.apk'));
        expect(tvArm64Json['build_number'], equals('1797065000'));

        // If universal is missing, TV and 32-bit ABIs must NEVER fall back to pixel9 or borrow pixel9's mtime
        File('${tempDir.path}/wtt-organizer-release.apk').deleteSync();
        for (final query in [
          '?target=tv',
          '?target=tv&abi=arm64-v8a',
          '?abi=armeabi-v7a',
          '?target=pixel9&abi=armeabi-v7a',
        ]) {
          final res = await fetchFeed(query);
          expect(res['download_url'], isNot(contains('pixel9')), reason: 'Query $query must not serve pixel9');
          expect(res['build_number'], equals('0'), reason: 'Query $query must not borrow pixel9 mtime');
        }
      } finally {
        client.close();
        await feedServer.stop();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      }
    });

    test('GET /api/updates/latest returns 404 (never 500) on Android or inaccessible/empty bin dir and health/UDP advertise platform and has_updates', () async {
      final unreadableDir = Directory.systemTemp.createTempSync('wtt_unreadable_bin_');
      final emptyDir = Directory.systemTemp.createTempSync('wtt_empty_bin_');
      final apkDir = Directory.systemTemp.createTempSync('wtt_has_apk_bin_');
      File('${apkDir.path}/wtt-organizer-release.apk').writeAsBytesSync([1, 2, 3]);

      await Process.run('chmod', ['000', unreadableDir.path]);

      final androidServer = WttStreamingServer(
        httpPort: 18128,
        udpPort: 18129,
        isAndroidOverride: true,
        binDirsOverride: [unreadableDir.path, emptyDir.path],
      );
      final nonAndroidEmptyServer = WttStreamingServer(
        httpPort: 18132,
        udpPort: 18133,
        isAndroidOverride: false,
        binDirsOverride: [unreadableDir.path, emptyDir.path],
      );
      final workstationServer = WttStreamingServer(
        httpPort: 18130,
        udpPort: 18131,
        isAndroidOverride: false,
        binDirsOverride: [apkDir.path],
      );
      final client = HttpClient();

      try {
        await androidServer.start();
        await nonAndroidEmptyServer.start();
        await workstationServer.start();

        // Android companion and non-Android empty/unreadable bin dir both return 404 JSON instead of 500
        for (final port in [18128, 18132]) {
          final updReq = await client.getUrl(Uri.parse('http://127.0.0.1:$port/api/updates/latest'));
          final updResp = await updReq.close();
          final updBody = await updResp.transform(utf8.decoder).join();
          expect(updResp.statusCode, equals(HttpStatus.notFound), reason: 'port=$port must return 404');
          final updJson = jsonDecode(updBody) as Map<String, dynamic>;
          expect(updJson['error'], isNotEmpty);
        }

        // /health on non-Android empty/unreadable bin dir reports has_updates=false without throwing
        final nonAndroidHealthReq = await client.getUrl(Uri.parse('http://127.0.0.1:18132/health'));
        final nonAndroidHealthResp = await nonAndroidHealthReq.close();
        final nonAndroidHealth =
            jsonDecode(await nonAndroidHealthResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(nonAndroidHealth['has_updates'], isFalse);

        // /health on Android companion reports platform=android, has_updates=false
        final androidHealthReq = await client.getUrl(Uri.parse('http://127.0.0.1:18128/health'));
        final androidHealthResp = await androidHealthReq.close();
        final androidHealth = jsonDecode(await androidHealthResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(androidHealth['platform'], equals('android'));
        expect(androidHealth['has_updates'], isFalse);

        // /health on workstation with APK reports platform != android, has_updates=true
        final wsHealthReq = await client.getUrl(Uri.parse('http://127.0.0.1:18130/health'));
        final wsHealthResp = await wsHealthReq.close();
        final wsHealth = jsonDecode(await wsHealthResp.transform(utf8.decoder).join()) as Map<String, dynamic>;
        expect(wsHealth['platform'], isNot(equals('android')));
        expect(wsHealth['has_updates'], isTrue);

        // UDP ping reply also includes platform and has_updates
        final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
        try {
          final completer = Completer<Map<String, dynamic>>();
          sock.listen((event) {
            if (event == RawSocketEvent.read) {
              final dg = sock.receive();
              if (dg != null && !completer.isCompleted) {
                completer.complete(jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>);
              }
            }
          });
          sock.send(utf8.encode('WTT_PROXY_DISCOVERY_PING'), InternetAddress.loopbackIPv4, 18131);
          final udpJson = await completer.future.timeout(const Duration(seconds: 2));
          expect(udpJson['service'], equals('wtt-stream-proxy'));
          expect(udpJson['platform'], isNot(equals('android')));
          expect(udpJson['has_updates'], isTrue);
        } finally {
          sock.close();
        }
      } finally {
        client.close();
        await androidServer.stop();
        await nonAndroidEmptyServer.stop();
        await workstationServer.stop();
        await Process.run('chmod', ['755', unreadableDir.path]);
        if (unreadableDir.existsSync()) unreadableDir.deleteSync(recursive: true);
        if (emptyDir.existsSync()) emptyDir.deleteSync(recursive: true);
        if (apkDir.existsSync()) apkDir.deleteSync(recursive: true);
      }
    });

    test('resolveDefaultBinDirs respects WTT_BIN_DIR, HOME, and unset HOME', () {
      expect(
        WttStreamingServer.resolveDefaultBinDirs(
          env: {'WTT_BIN_DIR': '/custom/bin', 'HOME': '/home/alice'},
        ),
        equals([
          '/custom/bin',
          '/home/alice/Build/wtt-youtube-organizer/bin',
          'bin',
          '../bin',
        ]),
      );
      expect(
        WttStreamingServer.resolveDefaultBinDirs(env: {'HOME': '/home/alice'}),
        equals([
          '/home/alice/Build/wtt-youtube-organizer/bin',
          'bin',
          '../bin',
        ]),
      );
      expect(
        WttStreamingServer.resolveDefaultBinDirs(env: const {}),
        equals(['bin', '../bin']),
      );
    });
  });

  group('Input validation hardening', () {
    test('isValidVideoId accepts YouTube IDs and rejects invalid inputs', () {
      expect(WttStreamingServer.isValidVideoId('P6YRH5tB9Dg'), isTrue);
      expect(WttStreamingServer.isValidVideoId('-_abc123XYZ'), isTrue);
      expect(WttStreamingServer.isValidVideoId('abc'), isTrue);
      expect(WttStreamingServer.isValidVideoId(''), isFalse);
      expect(WttStreamingServer.isValidVideoId('ab'), isFalse);
      expect(WttStreamingServer.isValidVideoId('bad;rm'), isFalse);
      expect(WttStreamingServer.isValidVideoId('bad..id'), isFalse);
      expect(WttStreamingServer.isValidVideoId('bad id'), isFalse);
      expect(WttStreamingServer.isValidVideoId('bad\$id'), isFalse);
      expect(WttStreamingServer.isValidVideoId('bad/id'), isFalse);
      expect(WttStreamingServer.isValidVideoId('a' * 65), isFalse);
    });

    test('isValidDownloadFilename rejects dotdot, leading dash, hidden files, and uppercase extension', () {
      expect(WttStreamingServer.isValidDownloadFilename('wtt-organizer-release.apk'), isTrue);
      expect(WttStreamingServer.isValidDownloadFilename('foo..bar.apk'), isFalse);
      expect(WttStreamingServer.isValidDownloadFilename('UPPER.APK'), isFalse);
      expect(WttStreamingServer.isValidDownloadFilename('-bad.apk'), isFalse);
      expect(WttStreamingServer.isValidDownloadFilename('.hidden.apk'), isFalse);
    });

    test('/download/ allows only safe .apk filenames and rejects traversal, symlinks, or non-APK files', () async {
      final binDir = Directory.systemTemp.createTempSync('wtt_dl_sec_');
      final outsideDir = Directory.systemTemp.createTempSync('wtt_dl_outside_');
      final outsideSecret = File('${outsideDir.path}/secret.apk')..writeAsStringSync('outside-secret');
      Link('${binDir.path}/escape.apk').createSync(outsideSecret.path);
      final apkBytes = <int>[1, 2, 3, 4, 5];
      File('${binDir.path}/wtt-organizer-release.apk').writeAsBytesSync(apkBytes);
      File('${binDir.path}/.build_version.json').writeAsStringSync('{"secret":1}');
      File('${binDir.path}/wtt-streaming-server').writeAsStringSync('binary');
      final server = WttStreamingServer(
        httpPort: 18140,
        udpPort: 18141,
        binDirsOverride: [binDir.path],
      );
      await server.start();
      final client = HttpClient();
      try {
        for (final bad in [
          '.build_version.json',
          'wtt-streaming-server',
          '..%2Fsecret.apk',
          'sub%5Cevil.apk',
        ]) {
          final req = await client.getUrl(Uri.parse('http://127.0.0.1:18140/download/$bad'));
          final resp = await req.close();
          await resp.drain<void>();
          expect(resp.statusCode, equals(HttpStatus.badRequest), reason: 'Expected 400 for /download/$bad');
        }

        final escapeReq = await client.getUrl(Uri.parse('http://127.0.0.1:18140/download/escape.apk'));
        final escapeResp = await escapeReq.close();
        await escapeResp.drain<void>();
        expect(escapeResp.statusCode, equals(HttpStatus.notFound));

        final okReq = await client.getUrl(Uri.parse('http://127.0.0.1:18140/download/wtt-organizer-release.apk'));
        final okResp = await okReq.close();
        final body = await okResp.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
        expect(okResp.statusCode, equals(HttpStatus.ok));
        expect(okResp.headers.contentType?.mimeType, equals('application/vnd.android.package-archive'));
        expect(body, equals(apkBytes));
      } finally {
        client.close();
        await server.stop();
        if (binDir.existsSync()) binDir.deleteSync(recursive: true);
        if (outsideDir.existsSync()) outsideDir.deleteSync(recursive: true);
      }
    });

    test('videoId endpoints return 400 and never invoke yt-dlp on invalid video IDs', () async {
      var processCalls = 0;
      final server = WttStreamingServer(
        httpPort: 18142,
        udpPort: 18143,
        processRunnerOverride: (exe, args, {environment, includeParentEnvironment = true, runInShell = false, stdoutEncoding, stderrEncoding, workingDirectory}) async {
          processCalls++;
          return ProcessResult(0, 1, '', 'should not be called');
        },
      );
      await server.start();
      final client = HttpClient();
      try {
        for (final path in [
          '/api/resolve/bad;rm',
          '/api/manifest/bad..id',
          '/stream/bad%20id?itag=137',
          '/hls/bad\$id/312.m3u8',
          '/dash_hls/bad!id/303.m3u8',
          '/dash_seg/bad!id/303/0.m4s',
        ]) {
          final req = await client.getUrl(Uri.parse('http://127.0.0.1:18142$path'));
          final resp = await req.close();
          await resp.drain<void>();
          expect(resp.statusCode, equals(HttpStatus.badRequest), reason: 'Expected 400 for $path');
        }
        expect(processCalls, equals(0));
      } finally {
        client.close();
        await server.stop();
      }
    });
  });
}
