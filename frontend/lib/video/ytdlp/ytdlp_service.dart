import 'dart:io';
import 'ytdlp_models.dart';
import 'remote_streaming_service.dart';
import 'linux_ytdlp.dart';

export 'ytdlp_models.dart';
export 'remote_streaming_service.dart';

abstract class YtDlpService {
  /// Extracts available video/audio stream metadata for a given YouTube ID or URL.
  Future<VideoStreamMetadata> getVideoStreamMetadata(String youtubeId);

  /// Resolves available video resolutions (e.g. [1080, 720, 480]).
  Future<List<int>> getVideoResolutions(String youtubeId) async {
    final metadata = await getVideoStreamMetadata(youtubeId);
    return metadata.availableResolutions;
  }

  /// Active singleton/service instance.
  /// On Android (Play Store build), resolves streams exclusively via WTT Streaming Server.
  /// On Desktop, uses [LinuxYtDlpService] for local fallback when away from home.
  static YtDlpService instance = Platform.isAndroid
      ? RemoteStreamingService()
      : LinuxYtDlpService();
}
