import 'ytdlp_service.dart';
import '../../services/proxy_discovery_service.dart';

class StreamingServerUnavailableException implements Exception {
  final String message;
  const StreamingServerUnavailableException([this.message = 'No WTT Streaming Server detected']);
  @override
  String toString() => message;
}


/// [RemoteStreamingService] resolves stream metadata exclusively through
/// a local or remote WTT Streaming Server (Desktop, NAS, or Server APK).
/// This eliminates any bundling of yt-dlp or Python, making the player
/// 100% compliant with Google Play Store policies.
class RemoteStreamingService implements YtDlpService {
  final ProxyDiscoveryService discoveryService;

  RemoteStreamingService({ProxyDiscoveryService? discoveryService})
      : discoveryService = discoveryService ?? ProxyDiscoveryService.instance;

  @override
  Future<VideoStreamMetadata> getVideoStreamMetadata(String youtubeId) =>
      getVideoStreamMetadataForMatch(youtubeId);

  Future<VideoStreamMetadata> getVideoStreamMetadataForMatch(String youtubeId, {int? startSq}) async {
    final status = await discoveryService.ensureBestServer();
    if (status == StreamingServerAvailability.connectedLan) {
      return await discoveryService.resolveFromProxy(youtubeId, startSq: startSq);
    }
    if (status == StreamingServerAvailability.connectedLocalhost) {
      return await discoveryService.resolveViaStreamProxy(
        youtubeId,
        hostOverride: '127.0.0.1:${discoveryService.effectiveLocalPort}',
        startSq: startSq,
      );
    }

    throw const StreamingServerUnavailableException(
      'WTT Streaming Server is not running or not detected on your network.',
    );
  }

  @override
  Future<List<int>> getVideoResolutions(String youtubeId) async {
    final metadata = await getVideoStreamMetadata(youtubeId);
    return metadata.availableResolutions;
  }
}