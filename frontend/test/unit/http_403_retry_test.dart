import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/video/playback_failure_guard.dart';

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

  group('PlaybackFailureGuard Tests', () {
    test('isHttp403Log detects MPV ffmpeg HTTP 403 Forbidden log lines and ignores normal logs', () {
      expect(
        PlaybackFailureGuard.isHttp403Log('ffmpeg', 'http: HTTP error 403 Forbidden'),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.isHttp403Log('ffmpeg', 'https: HTTP error 403 Forbidden'),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.isHttp403Log('cplayer', 'Opening done'),
        isFalse,
      );
    });

    test('shouldTrigger403Retry correlates MPV Failed to open error with recent 403 log', () {
      final now = DateTime(2026, 12, 12, 20, 5, 45);
      expect(
        PlaybackFailureGuard.shouldTrigger403Retry(
          error: 'Failed to open http://192.168.31.49:8080/stream/2hyj56z10ew?itag=303.',
          lastHttp403LogAt: now.subtract(const Duration(seconds: 1)),
          now: now,
        ),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.shouldTrigger403Retry(
          error: 'Failed to open http://192.168.31.49:8080/stream/2hyj56z10ew?itag=303.',
          lastHttp403LogAt: now.subtract(const Duration(seconds: 10)),
          now: now,
        ),
        isFalse,
      );
      expect(
        PlaybackFailureGuard.shouldTrigger403Retry(
          error: 'Failed to open http://192.168.31.49:8080/stream/2hyj56z10ew?itag=303.',
          lastHttp403LogAt: null,
          now: now,
        ),
        isFalse,
      );
      expect(
        PlaybackFailureGuard.shouldTrigger403Retry(
          error: 'HTTP 403 Forbidden',
          lastHttp403LogAt: null,
          now: now,
        ),
        isTrue,
      );
    });

    test('didLoadFailWithoutPlayback catches silent stuck-at-0 state and allows valid playback', () {
      expect(
        PlaybackFailureGuard.didLoadFailWithoutPlayback(
          hadOpenFailure: false,
          duration: Duration.zero,
          position: Duration.zero,
          hasVideoTrack: false,
        ),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.didLoadFailWithoutPlayback(
          hadOpenFailure: true,
          duration: const Duration(seconds: 60),
          position: Duration.zero,
          hasVideoTrack: true,
        ),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.didLoadFailWithoutPlayback(
          hadOpenFailure: false,
          duration: const Duration(seconds: 60),
          position: Duration.zero,
          hasVideoTrack: true,
        ),
        isFalse,
      );
    });

    test('isFatalOpenError detects Failed to open and loading failed messages', () {
      expect(
        PlaybackFailureGuard.isFatalOpenError('Failed to open http://127.0.0.1:8080/stream/v?itag=303.'),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.isFatalOpenError('finished playback, loading failed (reason 4)'),
        isTrue,
      );
      expect(
        PlaybackFailureGuard.isFatalOpenError('Opening done'),
        isFalse,
      );
    });

    test('403 detection ignores digits inside URLs', () {
      final now = DateTime(2026, 12, 12, 20, 5, 45);
      expect(
        PlaybackFailureGuard.isHttp403Log(
          'ffmpeg',
          "Opening 'https://example.com/403_vid?clen=403&itag=303'",
        ),
        isFalse,
      );
      expect(
        PlaybackFailureGuard.shouldTrigger403Retry(
          error: 'Failed to open http://127.0.0.1:8080/stream/403vid?itag=303.',
          lastHttp403LogAt: null,
          now: now,
        ),
        isFalse,
      );
    });

    test('resolveViaStreamProxy passes refresh=1 when forceRefresh is true', () async {
      final localServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final discovery = ProxyDiscoveryService.instance;
      discovery.setServerForTest(
        host: '127.0.0.1',
        port: localServer.port,
        verified: true,
      );
      Uri? capturedUri;
      localServer.listen((HttpRequest request) async {
        capturedUri = request.uri;
        request.response.headers.contentType = ContentType.json;
        request.response.statusCode = 200;
        request.response.write(jsonEncode({
          'videoStreams': [
            {'height': 1080, 'url': 'https://manifest.googlevideo.com/itag/312/index.m3u8'},
          ],
          'audioUrl': 'https://manifest.googlevideo.com/itag/234/index.m3u8',
          'httpHeaders': {'User-Agent': 'Mozilla/5.0 Mock'},
        }));
        await request.response.close();
      });

      try {
        final metadata = await discovery.resolveViaStreamProxy('test_vid_refresh', forceRefresh: true);
        expect(capturedUri?.path, equals('/api/resolve/test_vid_refresh'));
        expect(capturedUri?.queryParameters['refresh'], equals('1'));
        expect(metadata.videoStreams.first.url, contains('/itag/312/'));
      } finally {
        await localServer.close(force: true);
      }
    });
  });
}
