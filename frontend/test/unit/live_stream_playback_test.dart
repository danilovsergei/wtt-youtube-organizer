import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/playback_progress_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/video/video_player_desktop.dart';
import 'package:flutter_app/video/ytdlp/linux_ytdlp.dart';

void main() {
  group('Live Stream Playback Logic', () {
    test('computeEffectiveStartSq uses explicit startSq, falls back to offset/5 when live, null for VOD', () {
      expect(computeEffectiveStartSq(isLive: false, startSq: 500, offsetSeconds: 2500), isNull);
      expect(computeEffectiveStartSq(isLive: true, startSq: 500, offsetSeconds: 2500), equals(500));
      expect(computeEffectiveStartSq(isLive: true, startSq: null, offsetSeconds: 2505), equals(501));
      expect(computeEffectiveStartSq(isLive: true, startSq: null, offsetSeconds: 0), isNull);
    });

    test('computeStreamOpenStartSeconds avoids double-offset on virtual /hls/ start_sq playlists', () {
      const hlsUrl = 'http://127.0.0.1:8080/hls/live123/312.m3u8?start_sq=500';
      const vodUrl = 'http://127.0.0.1:8080/stream/vod123?itag=137';

      // Initial start of match at 2500s: virtual playlist starts at 0, VOD starts at 2500
      expect(
        computeStreamOpenStartSeconds(
          streamUrl: hlsUrl,
          matchOffsetSeconds: 2500,
          resumeOffsetSeconds: 2500,
        ),
        equals(0),
      );
      expect(
        computeStreamOpenStartSeconds(
          streamUrl: vodUrl,
          matchOffsetSeconds: 2500,
          resumeOffsetSeconds: 2500,
        ),
        equals(2500),
      );

      // Resuming 120s into match: virtual playlist seeks to +120s relative to start_sq
      expect(
        computeStreamOpenStartSeconds(
          streamUrl: hlsUrl,
          matchOffsetSeconds: 2500,
          resumeOffsetSeconds: 2620,
        ),
        equals(120),
      );
    });

    test('LinuxYtDlpService.parseManifest includes live HLS audio 234 when acodec is none', () {
      final meta = LinuxYtDlpService.parseManifest({
        'id': 'live_away',
        'is_live': true,
        'live_status': 'is_live',
        'formats': [
          {
            'format_id': '234',
            'url': 'https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/234/index.m3u8',
            'vcodec': 'none',
            'acodec': 'none',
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
      });

      expect(meta.isLive, isTrue);
      expect(meta.videoStreams.first.url, contains('/itag/312/'));
      expect(meta.audioUrl, contains('/itag/234/'));
    });

    test('ProxyDiscoveryService.resolveViaStreamProxy passes start_sq and parses isLive', () async {
      Uri? capturedUri;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        capturedUri = req.uri;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'youtubeId': 'P6YRH5tB9Dg',
          'isLive': true,
          'videoStreams': [
            {'height': 1080, 'url': 'http://127.0.0.1:${server.port}/hls/P6YRH5tB9Dg/312.m3u8?start_sq=500'},
          ],
          'audioUrl': 'http://127.0.0.1:${server.port}/hls/P6YRH5tB9Dg/234.m3u8?start_sq=500',
          'httpHeaders': {'User-Agent': 'TestAgent'},
        }));
        await req.response.close();
      });

      try {
        final meta = await ProxyDiscoveryService.instance.resolveViaStreamProxy(
          'P6YRH5tB9Dg',
          hostOverride: '127.0.0.1:${server.port}',
          startSq: 500,
        );
        expect(capturedUri?.queryParameters['start_sq'], equals('500'));
        expect(meta.isLive, isTrue);
        expect(meta.videoStreams.first.url, contains('/hls/P6YRH5tB9Dg/312.m3u8?start_sq=500'));
      } finally {
        await server.close(force: true);
      }
    });

    test('computeDemuxerLavfOptions sets live_start_index=0 for virtual /hls/ start_sq playlists and clears otherwise', () {
      expect(
        computeDemuxerLavfOptions('http://192.168.31.49:8080/hls/P6YRH5tB9Dg/312.m3u8?start_sq=1700'),
        equals('live_start_index=0'),
      );
      expect(
        computeDemuxerLavfOptions('http://127.0.0.1:8080/hls/live123/312.m3u8?start_sq=0'),
        equals('live_start_index=0'),
      );
      expect(
        computeDemuxerLavfOptions('http://127.0.0.1:8080/stream/vod123?itag=137'),
        equals(''),
      );
      expect(
        computeDemuxerLavfOptions('https://manifest.googlevideo.com/api/manifest/hls_playlist/itag/312/index.m3u8'),
        equals(''),
      );
    });

    test('isVirtualDvrPlaylistUrl handles audio HLS DVR URLs and ignores /hls/ without start_sq=', () {
      expect(
        isVirtualDvrPlaylistUrl('http://192.168.31.49:8080/hls/P6YRH5tB9Dg/234.m3u8?start_sq=1700'),
        isTrue,
      );
      expect(
        isVirtualDvrPlaylistUrl('http://192.168.31.49:8080/hls/P6YRH5tB9Dg/312.m3u8'),
        isFalse,
      );
      expect(
        isVirtualDvrPlaylistUrl('http://192.168.31.49:8080/stream/vod123?itag=137'),
        isFalse,
      );
    });

    test('getProgressRatio returns null when watchedInMatch <= 0 on live match with null duration', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_prog_ratio_');
      PlaybackProgressService.instance.resetForTesting();
      PlaybackProgressService.instance.customStoragePath = '${tempDir.path}/progress.json';
      addTearDown(() async {
        PlaybackProgressService.instance.resetForTesting();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      await PlaybackProgressService.instance.saveProgress(
        matchId: 'live_m_zero',
        positionSeconds: 8500,
        defaultOffsetSeconds: 8500,
        matchDurationSeconds: null,
        youtubeId: 'P6YRH5tB9Dg',
      );

      expect(
        PlaybackProgressService.instance.getProgressRatio(
          matchId: 'live_m_zero',
          defaultOffsetSeconds: 8500,
          matchDurationSeconds: null,
          youtubeId: 'P6YRH5tB9Dg',
        ),
        isNull,
      );

      await PlaybackProgressService.instance.saveProgress(
        matchId: 'live_m_zero',
        positionSeconds: 8560,
        defaultOffsetSeconds: 8500,
        matchDurationSeconds: null,
        youtubeId: 'P6YRH5tB9Dg',
      );

      expect(
        PlaybackProgressService.instance.getProgressRatio(
          matchId: 'live_m_zero',
          defaultOffsetSeconds: 8500,
          matchDurationSeconds: null,
          youtubeId: 'P6YRH5tB9Dg',
        ),
        equals(0.5),
      );
    });

    test('isProxyOrManifestStreamUrl detects /dash_hls/, /hls/, /stream/, and googlevideo manifests', () {
      expect(isProxyOrManifestStreamUrl('http://192.168.31.49:8080/dash_hls/P6YRH5tB9Dg/303.m3u8'), isTrue);
      expect(isProxyOrManifestStreamUrl('http://192.168.31.49:8080/hls/P6YRH5tB9Dg/312.m3u8?start_sq=500'), isTrue);
      expect(isProxyOrManifestStreamUrl('http://192.168.31.49:8080/stream/abc?itag=137'), isTrue);
      expect(isProxyOrManifestStreamUrl('https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8'), isTrue);
      expect(isProxyOrManifestStreamUrl('https://rr1.googlevideo.com/videoplayback?itag=137'), isFalse);
    });
  });
}
