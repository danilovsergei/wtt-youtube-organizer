import 'package:flutter/material.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

const Color kWebPlayerBrandBlue = Color(0xFF0D7FF2);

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
  final String? tooltip;
  final VoidCallback onTap;

  const WebQualityPill({
    super.key,
    required this.isCompact,
    required this.qualityLabel,
    this.tooltip,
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
        child: Semantics(
          button: true,
          label: 'Video quality: $qualityLabel',
          child: Tooltip(
            message:
                tooltip ??
                'Show YouTube controls (reloads player; may reset quality)',
            child: InkWell(
              key: const Key('player_diagnostics_badge'),
              customBorder: const StadiumBorder(),
              mouseCursor: SystemMouseCursors.click,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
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
      ),
    );
  }
}

class WebYoutubeUnlockBanner extends StatelessWidget {
  final bool isCompact;
  final String qualityLabel;
  final bool hasBackButton;
  final String? promptText;
  final String? compactPromptText;
  final String? doneTooltip;
  final VoidCallback onDone;

  const WebYoutubeUnlockBanner({
    super.key,
    required this.isCompact,
    required this.qualityLabel,
    this.hasBackButton = false,
    this.promptText,
    this.compactPromptText,
    this.doneTooltip,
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
                color: kWebPlayerBrandBlue.withValues(alpha: 0.8),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isCompact) ...[
                  Flexible(
                    child: Text(
                      promptText ??
                          '$qualityLabel • Pick quality in YouTube ⚙ • Done reloads (may reset)',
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
                ] else if (compactPromptText != null || promptText == null) ...[
                  Flexible(
                    child: Text(
                      compactPromptText ?? 'Done reloads',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Tooltip(
                  message:
                      doneTooltip ??
                      (promptText != null
                          ? 'Click Done to return to error banner'
                          : 'Click Done to hide YouTube controls (reloads player)'),
                  child: ElevatedButton.icon(
                    key: const Key('web_youtube_controls_done_button'),
                    onPressed: onDone,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0B69D4),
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
  final String title;
  final String? hint;
  final bool isCompact;
  final VoidCallback onRetry;
  final VoidCallback? onShowYoutube;
  final VoidCallback? onOpenYoutube;

  const WebPlayerErrorBanner({
    super.key,
    required this.title,
    this.hint,
    required this.isCompact,
    required this.onRetry,
    this.onShowYoutube,
    this.onOpenYoutube,
  });

  @override
  Widget build(BuildContext context) {
    final compactPadding = EdgeInsets.symmetric(
      horizontal: isCompact ? 8 : 14,
      vertical: isCompact ? 6 : 8,
    );
    final compactMinSize = Size(0, isCompact ? 30 : 34);
    final labelStyle = TextStyle(fontSize: isCompact ? 11 : 12);

    final banner = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Container(
        key: const Key('web_player_error_banner'),
        margin: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 24),
        padding: isCompact
            ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.90),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFEF5350)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  color: const Color(0xFFEF5350),
                  size: isCompact ? 15 : 18,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: isCompact ? 12 : 14,
                    ),
                  ),
                ),
              ],
            ),
            if (!isCompact && hint != null && hint!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                hint!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ],
            SizedBox(height: isCompact ? 8 : 12),
            Wrap(
              spacing: isCompact ? 6 : 8,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                ElevatedButton.icon(
                  key: const Key('web_retry_button'),
                  onPressed: onRetry,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0B69D4),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: compactPadding,
                    minimumSize: compactMinSize,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(Icons.refresh_rounded, size: isCompact ? 14 : 16),
                  label: Text('Retry', style: labelStyle),
                ),
                if (onShowYoutube != null)
                  Tooltip(
                    message: 'Show YouTube player',
                    child: OutlinedButton.icon(
                      key: const Key('web_error_show_youtube_button'),
                      onPressed: onShowYoutube,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white38),
                        padding: compactPadding,
                        minimumSize: compactMinSize,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(
                        Icons.visibility_rounded,
                        size: isCompact ? 14 : 16,
                      ),
                      label: Text(
                        isCompact ? 'YouTube' : 'Show YouTube',
                        style: labelStyle,
                      ),
                    ),
                  ),
                if (onOpenYoutube != null)
                  Tooltip(
                    message: 'Open match on YouTube',
                    child: OutlinedButton.icon(
                      key: const Key('web_error_open_youtube_button'),
                      onPressed: onOpenYoutube,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white38),
                        padding: compactPadding,
                        minimumSize: compactMinSize,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(
                        Icons.open_in_new_rounded,
                        size: isCompact ? 14 : 16,
                      ),
                      label: Text(
                        isCompact ? 'Open' : 'Open on YouTube',
                        style: labelStyle,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );

    return Center(child: banner);
  }
}

class WebPlayerStatusHint extends StatelessWidget {
  final String message;
  final bool isCompact;

  const WebPlayerStatusHint({
    super.key,
    required this.message,
    required this.isCompact,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('web_player_status_hint'),
      constraints: BoxConstraints(maxWidth: isCompact ? 320 : 440),
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 10 : 12,
        vertical: isCompact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white38),
      ),
      child: Text(
        message,
        textAlign: TextAlign.center,
        maxLines: isCompact ? 2 : 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Colors.white, fontSize: isCompact ? 11 : 12),
      ),
    );
  }
}

class WebCenterPlayControl extends StatelessWidget {
  final bool isCompact;
  final bool showSpinner;
  final bool isPlaying;
  final bool isEnded;
  final String? statusHint;
  final VoidCallback onTap;

  const WebCenterPlayControl({
    super.key,
    required this.isCompact,
    required this.showSpinner,
    required this.isPlaying,
    required this.isEnded,
    required this.statusHint,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (showSpinner) {
      return const Center(
        child: CircularProgressIndicator(
          key: Key('web_buffering_indicator'),
          color: kWebPlayerBrandBlue,
        ),
      );
    }
    final playLabel = isEnded ? 'Replay' : (isPlaying ? 'Pause' : 'Play');
    final playIcon = isEnded
        ? Icons.replay_rounded
        : (isPlaying ? Icons.pause : Icons.play_arrow);
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Preserve both keys on the unified button for existing widget tests.
        Semantics(
          key: const Key('web_center_play_button'),
          button: true,
          label: playLabel,
          child: Tooltip(
            message: playLabel,
            excludeFromSemantics: true,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: Colors.white.withValues(alpha: 0.55),
                    blurRadius: 16,
                    spreadRadius: 3,
                  ),
                ],
              ),
              child: Material(
                color: kWebPlayerBrandBlue,
                shape: CircleBorder(
                  side: BorderSide(
                    color: Colors.white,
                    width: isCompact ? 2.5 : 3.5,
                  ),
                ),
                child: InkWell(
                  key: const Key('web_play_pause_button'),
                  customBorder: const CircleBorder(),
                  splashColor: Colors.white.withValues(alpha: 0.24),
                  hoverColor: Colors.white.withValues(alpha: 0.14),
                  focusColor: Colors.white.withValues(alpha: 0.22),
                  onTap: onTap,
                  child: Padding(
                    padding: EdgeInsets.all(isCompact ? 10 : 18),
                    child: Icon(
                      playIcon,
                      color: Colors.white,
                      size: isCompact ? 32 : 44,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (statusHint != null) ...[
          SizedBox(height: isCompact ? 6 : 10),
          WebPlayerStatusHint(message: statusHint!, isCompact: isCompact),
        ],
      ],
    );
    if (!isCompact) {
      return Center(child: content);
    }
    // Keep the center button and status hint clear of the top pills (~44px)
    // and the bottom progress card (~81px) on compact embedded viewports.
    return Positioned(
      top: 42,
      bottom: 82,
      left: 12,
      right: 12,
      child: Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: content),
      ),
    );
  }
}

class WebBottomControlsBar extends StatelessWidget {
  final bool isCompact;
  final bool isMuted;
  final bool inFullscreen;
  final Widget progressBar;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleFullscreen;

  const WebBottomControlsBar({
    super.key,
    required this.isCompact,
    required this.isMuted,
    required this.inFullscreen,
    required this.progressBar,
    required this.onToggleMute,
    required this.onToggleFullscreen,
  });

  Widget _buildIconPillButton({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: const BorderSide(color: Colors.white24),
    );
    final inkShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: IconButton(
        key: key,
        tooltip: tooltip,
        onPressed: onPressed,
        hoverColor: Colors.white.withValues(alpha: 0.16),
        focusColor: Colors.white.withValues(alpha: 0.22),
        splashColor: Colors.white.withValues(alpha: 0.24),
        style: IconButton.styleFrom(
          shape: inkShape,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        constraints: BoxConstraints(
          minWidth: isCompact ? 36 : 42,
          minHeight: isCompact ? 36 : 42,
        ),
        padding: EdgeInsets.all(isCompact ? 6 : 8),
        icon: Icon(icon, color: Colors.white, size: isCompact ? 20 : 24),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Absorb taps on gaps between controls so they do not toggle playback.
        onTap: () {},
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              stops: const [0.0, 0.55, 1.0],
              colors: [
                Colors.black.withValues(alpha: 0.92),
                Colors.black.withValues(alpha: 0.55),
                Colors.transparent,
              ],
            ),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 8 : 24,
            vertical: isCompact ? 6 : 16,
          ),
          child: Row(
            children: [
              Expanded(child: progressBar),
              SizedBox(width: isCompact ? 6 : 10),
              _buildIconPillButton(
                key: const Key('web_mute_button'),
                tooltip: isMuted ? 'Unmute' : 'Mute',
                icon: isMuted
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                onPressed: onToggleMute,
              ),
              SizedBox(width: isCompact ? 6 : 10),
              _buildIconPillButton(
                key: const Key('web_fullscreen_button'),
                tooltip: inFullscreen ? 'Exit fullscreen' : 'Enter fullscreen',
                icon: inFullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded,
                onPressed: onToggleFullscreen,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
