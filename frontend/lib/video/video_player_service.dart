import 'package:flutter/material.dart';
import 'video_player_desktop.dart'
    if (dart.library.js_interop) 'video_player_web.dart'
    as impl;

abstract class VideoPlayerWidget extends StatefulWidget {
  final ValueNotifier<bool>? resizingNotifier;
  final String? matchId;
  final String? youtubeId;
  final String imageUrl;
  final int offsetSeconds;
  final int? matchDurationSeconds;
  final bool isLive;
  final int? startSq;
  final void Function() onDoubleTap;
  final bool autoPlay;
  final bool isFullscreen;
  final bool isBrowserFullscreen;
  final VoidCallback? onBack;
  final void Function(Duration position)? onSeek;

  const VideoPlayerWidget({
    super.key,
    this.resizingNotifier,
    required this.matchId,
    required this.youtubeId,
    required this.imageUrl,
    required this.offsetSeconds,
    this.matchDurationSeconds,
    this.isLive = false,
    this.startSq,
    required this.onDoubleTap,
    this.autoPlay = true,
    this.isFullscreen = false,
    this.isBrowserFullscreen = false,
    this.onBack,
    this.onSeek,
  });

  factory VideoPlayerWidget.create({
    Key? key,
    ValueNotifier<bool>? resizingNotifier,
    required String? matchId,
    required String? youtubeId,
    required String imageUrl,
    required int offsetSeconds,
    int? matchDurationSeconds,
    bool isLive = false,
    int? startSq,
    required void Function() onDoubleTap,
    bool autoPlay = true,
    bool isFullscreen = false,
    bool isBrowserFullscreen = false,
    VoidCallback? onBack,
    void Function(Duration position)? onSeek,
    bool useIframePlayer = false,
  }) {
    return impl.createVideoPlayer(
      key: key,
      resizingNotifier: resizingNotifier,
      matchId: matchId,
      youtubeId: youtubeId,
      imageUrl: imageUrl,
      offsetSeconds: offsetSeconds,
      matchDurationSeconds: matchDurationSeconds,
      isLive: isLive,
      startSq: startSq,
      onDoubleTap: onDoubleTap,
      autoPlay: autoPlay,
      isFullscreen: isFullscreen,
      isBrowserFullscreen: isBrowserFullscreen,
      onBack: onBack,
      onSeek: onSeek,
      useIframePlayer: useIframePlayer,
    );
  }
}
