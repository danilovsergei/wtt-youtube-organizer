import 'package:flutter/foundation.dart';

/// Supported Android MPV video rendering pipelines.
enum AndroidPlaybackPipeline {
  directSurface(
    id: 'direct_surface',
    vo: 'mediacodec_embed',
    hwdec: 'mediacodec',
    supportsAutomaticFallback: true,
  ),
  gpuCopy(
    id: 'gpu_copy',
    vo: 'gpu',
    hwdec: 'mediacodec-copy',
    supportsAutomaticFallback: false,
  );

  final String id;
  final String vo;
  final String hwdec;
  final bool supportsAutomaticFallback;

  const AndroidPlaybackPipeline({
    required this.id,
    required this.vo,
    required this.hwdec,
    required this.supportsAutomaticFallback,
  });

  /// Detects libmpv errors that indicate `vo=mediacodec_embed` / zero-copy `mediacodec`
  /// cannot render the current stream on this device and should fall back to GPU copy.
  static bool isDirectSurfaceFailureLog(String prefix, String text) {
    final p = prefix.trim().toLowerCase();
    final t = text.trim().toLowerCase();
    if (t.isEmpty) return false;

    if (t.contains('error opening/initializing the selected video_out (--vo) device') ||
        t.contains('could not initialize video chain') ||
        t.contains('using software decoding.') ||
        t.contains('software decoding fallback is disabled')) {
      return true;
    }

    if (p == 'vo/mediacodec_embed' && (t.contains('failed') || t.contains('error'))) {
      return true;
    }

    return false;
  }

  /// Builds display labels for the player diagnostics pill from live MPV properties,
  /// falling back to the configured pipeline when MPV has not reported values yet.
  static DiagnosticsBadgeInfo formatDiagnosticsBadge({
    required AndroidPlaybackPipeline configuredPipeline,
    String? hwdecCurrent,
    String? currentVo,
    String? videoCodec,
    int? droppedFrames,
    bool isAndroid = true,
  }) {
    final normalizedCodec = _normalizeCodecLabel(videoCodec);
    final rawHwdec = hwdecCurrent?.trim() ?? '';
    final String decoderLabel;
    if (rawHwdec == 'no') {
      decoderLabel = 'SW';
    } else if (rawHwdec.isNotEmpty) {
      decoderLabel = 'HW: $rawHwdec';
    } else {
      decoderLabel = isAndroid ? 'HW: ${configuredPipeline.hwdec}' : 'HW: auto';
    }

    final rawVo = currentVo?.trim() ?? '';
    final voLabel = rawVo.isNotEmpty
        ? 'vo: $rawVo'
        : 'vo: ${isAndroid ? configuredPipeline.vo : 'gpu'}';

    final drops = (droppedFrames != null && droppedFrames > 0) ? droppedFrames : 0;
    return DiagnosticsBadgeInfo(
      codecLabel: normalizedCodec,
      decoderLabel: decoderLabel,
      voLabel: voLabel,
      dropsLabel: '$drops drops',
    );
  }

  static String _normalizeCodecLabel(String? videoCodec) {
    final raw = videoCodec?.trim().toLowerCase() ?? '';
    if (raw.isEmpty) return 'H264';
    if (raw.contains('vp9')) return 'VP9';
    if (raw.contains('av1') || raw.contains('av01')) return 'AV1';
    if (raw.contains('hevc') || raw.contains('h265') || raw.contains('265')) return 'HEVC';
    if (raw.contains('h264') || raw.contains('avc')) return 'H264';
    return raw.split(' ').first.toUpperCase();
  }
}

@immutable
class DiagnosticsBadgeInfo {
  final String codecLabel;
  final String decoderLabel;
  final String voLabel;
  final String dropsLabel;

  const DiagnosticsBadgeInfo({
    required this.codecLabel,
    required this.decoderLabel,
    required this.voLabel,
    required this.dropsLabel,
  });
}

/// Computes a safe display aspect ratio from MPV video metadata, clamping extremes
/// to `[0.25, 4.0]` and defaulting to [fallback] (`16 / 9`) when inputs are missing.
double computeVideoAspectRatio({
  int? width,
  int? height,
  int? displayWidth,
  int? displayHeight,
  double? aspect,
  int? rotate,
  double fallback = 16 / 9,
}) {
  double? candidate;

  if (aspect != null && aspect.isFinite && aspect > 0) {
    candidate = aspect;
  } else if (displayWidth != null && displayHeight != null && displayWidth > 0 && displayHeight > 0) {
    candidate = displayWidth / displayHeight;
  } else if (width != null && height != null && width > 0 && height > 0) {
    final rot = ((rotate ?? 0) % 360 + 360) % 360;
    final swap = rot == 90 || rot == 270;
    candidate = swap ? (height / width) : (width / height);
  }

  if (candidate == null || !candidate.isFinite || candidate <= 0) {
    return fallback;
  }
  return candidate.clamp(0.25, 4.0).toDouble();
}
