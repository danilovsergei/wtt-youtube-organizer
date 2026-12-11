import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:flutter_app/video/video_player_service.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:flutter_app/video/ytdlp/remote_streaming_service.dart';
import 'package:flutter_app/services/settings_service.dart';

class _FailingStreamingService implements YtDlpService {
  @override
  Future<VideoStreamMetadata> getVideoStreamMetadata(String youtubeId) async {
    throw const StreamingServerUnavailableException(
      'WTT Streaming Server is not running or not detected on your network.',
    );
  }

  @override
  Future<List<int>> getVideoResolutions(String youtubeId) async => [];
}

void main() {
  setUpAll(() {
    MediaKit.ensureInitialized();
  });

  setUp(() {
    SettingsService.instance.customSettingsPath =
        '/tmp/test_settings_${DateTime.now().millisecondsSinceEpoch}.json';
    ProxyDiscoveryService.instance.setAutoDiscoveryEnabled(false);
  });

  testWidgets('Video player displays server setup overlay when streaming server is unavailable', (tester) async {
    YtDlpService.instance = _FailingStreamingService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoPlayerWidget.create(
            matchId: 'match_server_test_1',
            youtubeId: 'test_vid_1',
            imageUrl: '',
            offsetSeconds: 10,
            autoPlay: true,
            onDoubleTap: () {},
          ),
        ),
      ),
    );

    // Pump and settle to allow async checkServerStatus to resolve
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));

    expect(find.byKey(const Key('server_setup_overlay')), findsOneWidget);
    expect(find.text('Streaming Server Required'), findsOneWidget);
    expect(find.textContaining('Install Companion Server'), findsOneWidget);
    expect(find.textContaining('Retry Home Wi-Fi Detection'), findsOneWidget);
  });
}
