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
  });
}
