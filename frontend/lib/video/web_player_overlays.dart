import 'package:flutter/material.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

class WebBackButton extends StatelessWidget {
  final bool isCompact;
  final VoidCallback onTap;
  final bool wrapPointerInterceptor;

  const WebBackButton({
    super.key,
    required this.isCompact,
    required this.onTap,
    this.wrapPointerInterceptor = false,
  });

  @override
  Widget build(BuildContext context) {
    final button = Material(
      color: Colors.black.withValues(alpha: 0.72),
      shape: const StadiumBorder(side: BorderSide(color: Colors.white24)),
      child: Tooltip(
        message: 'Back to matches',
        child: InkWell(
          key: const Key('web_back_button'),
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: isCompact ? 36 : 40,
              minHeight: isCompact ? 36 : 38,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isCompact ? 8 : 12,
                vertical: isCompact ? 6 : 7,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.arrow_back_rounded,
                    color: Colors.white,
                    size: isCompact ? 18 : 20,
                  ),
                  if (!isCompact) ...[
                    const SizedBox(width: 6),
                    const Text(
                      'Back',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Positioned(
      top: isCompact ? 8 : 16,
      left: isCompact ? 12 : 20,
      child: wrapPointerInterceptor
          ? PointerInterceptor(child: button)
          : button,
    );
  }
}

class WebQualityPill extends StatelessWidget {
  final bool isCompact;
  final String qualityLabel;
  final VoidCallback onTap;

  const WebQualityPill({
    super.key,
    required this.isCompact,
    required this.qualityLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF00E676);
    return Positioned(
      top: isCompact ? 8 : 16,
      right: isCompact ? 12 : 20,
      child: Material(
        color: Colors.black.withValues(alpha: 0.78),
        shape: StadiumBorder(
          side: BorderSide(color: accent.withValues(alpha: 0.5), width: 1.5),
        ),
        child: Tooltip(
          message: 'Click to change video quality in YouTube menu',
          child: InkWell(
            key: const Key('player_diagnostics_badge'),
            customBorder: const StadiumBorder(),
            mouseCursor: SystemMouseCursors.click,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accent,
                    ),
                    child: SizedBox(width: 8, height: 8),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    qualityLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '•',
                    style: TextStyle(color: Colors.grey[500], fontSize: 12),
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'HTML5',
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(
                    Icons.tune_rounded,
                    color: Colors.white70,
                    size: 14,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WebYoutubeUnlockBanner extends StatelessWidget {
  final bool isCompact;
  final String qualityLabel;
  final bool hasBackButton;
  final VoidCallback onDone;

  const WebYoutubeUnlockBanner({
    super.key,
    required this.isCompact,
    required this.qualityLabel,
    this.hasBackButton = false,
    required this.onDone,
  });

  @override
  Widget build(BuildContext context) {
    final leftBound = hasBackButton
        ? (isCompact ? 56.0 : 132.0)
        : (isCompact ? 8.0 : 16.0);
    return Positioned(
      top: isCompact ? 6 : 12,
      left: leftBound,
      // Keep clear of YouTube's top-right Volume / CC / Settings gear cluster.
      right: isCompact ? 116 : 168,
      child: Align(
        alignment: Alignment.topRight,
        child: PointerInterceptor(
          child: Container(
            key: const Key('web_youtube_unlock_banner'),
            padding: EdgeInsets.symmetric(
              horizontal: isCompact ? 8 : 12,
              vertical: isCompact ? 5 : 6,
            ),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: const Color(0xFF0D7FF2).withValues(alpha: 0.8),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isCompact) ...[
                  Flexible(
                    child: Text(
                      '$qualityLabel • Pick quality in YouTube ⚙, then click',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Tooltip(
                  message: 'Click Done to return to match player',
                  child: ElevatedButton.icon(
                    key: const Key('web_youtube_controls_done_button'),
                    onPressed: onDone,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0D7FF2),
                      foregroundColor: Colors.white,
                      overlayColor: Colors.white.withValues(alpha: 0.16),
                      elevation: 0,
                      padding: EdgeInsets.symmetric(
                        horizontal: isCompact ? 10 : 12,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      enabledMouseCursor: SystemMouseCursors.click,
                    ),
                    icon: const Icon(Icons.check_rounded, size: 15),
                    label: const Text(
                      'Done',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class WebPlayerErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final bool wrapPointerInterceptor;

  const WebPlayerErrorBanner({
    super.key,
    required this.message,
    required this.onRetry,
    this.wrapPointerInterceptor = false,
  });

  @override
  Widget build(BuildContext context) {
    final banner = Container(
      key: const Key('web_player_error_banner'),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEF5350)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            key: const Key('web_retry_button'),
            onPressed: onRetry,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0D7FF2),
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('Retry'),
          ),
        ],
      ),
    );

    return Center(
      child: wrapPointerInterceptor
          ? PointerInterceptor(child: banner)
          : banner,
    );
  }
}
