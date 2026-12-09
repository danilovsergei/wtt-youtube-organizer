import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';

void main() {
  group('HTTP 403 Forbidden Recovery & Proxy Stream Relay Tests', () {
    late HttpServer server;
    late int port;
    late ProxyDiscoveryService discovery;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      discovery = ProxyDiscoveryService.instance;
      discovery.setServerForTest(
        host: '127.0.0.1',
        port: port,
        verified: true,
      );
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('resolveViaStreamProxy requests /api/resolve/ and parses stream endpoints', () async {
      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/api/resolve/test_vid_403') {
          request.response.statusCode = 200;
          request.response.write(jsonEncode({
            'videoStreams': [
              {
                'height': 1080,
                'url': 'http://127.0.0.1:$port/stream/test_vid_403?itag=299',
              },
              {
                'height': 720,
                'url': 'http://127.0.0.1:$port/stream/test_vid_403?itag=136',
              },
            ],
            'audioUrl': 'http://127.0.0.1:$port/stream/test_vid_403?itag=140',
            'httpHeaders': {
              'User-Agent': 'Mozilla/5.0 Mock',
            },
          }));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final metadata = await discovery.resolveViaStreamProxy('test_vid_403');

      expect(metadata.videoStreams.length, 2);
      expect(metadata.videoStreams[0].height, 1080);
      expect(metadata.videoStreams[0].url, 'http://127.0.0.1:$port/stream/test_vid_403?itag=299');
      expect(metadata.videoStreams[1].height, 720);
      expect(metadata.videoStreams[1].url, 'http://127.0.0.1:$port/stream/test_vid_403?itag=136');
      expect(metadata.audioUrl, 'http://127.0.0.1:$port/stream/test_vid_403?itag=140');
      expect(metadata.httpHeaders['User-Agent'], 'Mozilla/5.0 Mock');
    });

    test('resolveViaStreamProxy throws when proxy returns non-200 status', () async {
      server.listen((HttpRequest request) async {
        request.response.statusCode = 502;
        request.response.write('Bad Gateway');
        await request.response.close();
      });

      expect(
        () => discovery.resolveViaStreamProxy('failing_vid'),
        throwsException,
      );
    });
  });
}
