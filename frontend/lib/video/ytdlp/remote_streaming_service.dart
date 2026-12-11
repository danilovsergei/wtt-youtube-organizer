import 'dart:io';
import 'ytdlp_models.dart';
import 'ytdlp_service.dart';
import '../../services/proxy_discovery_service.dart';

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

    // 3. No server reachable
    throw const SocketException(
      'No WTT Streaming Server found on your local network.\n\n'
      'Please run the WTT Streaming Server on your PC/NAS, or install the Server APK from GitHub.',
    );
  }

  @override
  Future<List<int>> getVideoResolutions(String youtubeId) async {
    final metadata = await getVideoStreamMetadata(youtubeId);
    return metadata.availableResolutions;
  }
}
