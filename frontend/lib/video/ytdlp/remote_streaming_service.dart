import 'dart:io';
import 'ytdlp_models.dart';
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
  Future<VideoStreamMetadata> getVideoStreamMetadata(String youtubeId) async {
    // 1. Check if streaming server is already verified and active
    if (await discoveryService.isProxyActiveAndAvailable()) {
      return await discoveryService.resolveFromProxy(youtubeId);
    }

    // 2. Scan and auto-discover on LAN
    await discoveryService.discoverServer();
    if (await discoveryService.isProxyActiveAndAvailable()) {
      return await discoveryService.resolveFromProxy(youtubeId);
    }

    // 3. Check if local phone companion server (127.0.0.1:8080) is running
    if (await discoveryService.isLocalhostServerRunning()) {
      return await discoveryService.resolveViaStreamProxy(youtubeId, hostOverride: '127.0.0.1:8080');
    }

    // 4. No server reachable -> throw dedicated exception for UI overlay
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