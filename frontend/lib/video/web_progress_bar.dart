import 'package:flutter/material.dart';

String formatMatchDuration(Duration d) {
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60);
  final seconds = d.inSeconds.remainder(60);
  if (hours > 0) {
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

class WebMatchProgressBar extends StatefulWidget {
  static const Duration _stepDuration = Duration(seconds: 10);

  final Duration displayPosition;
  final Duration totalDuration;
  final Duration matchOffset;
  final bool showLiveBadge;
  final bool isCompact;
  final bool isDragging;
  final ValueChanged<Duration> onSeekPreview;
  final ValueChanged<Duration> onSeekCommit;
  final VoidCallback onSeekCancel;

  const WebMatchProgressBar({
    super.key,
    required this.displayPosition,
    required this.totalDuration,
    required this.matchOffset,
    required this.showLiveBadge,
    required this.isCompact,
    required this.isDragging,
    required this.onSeekPreview,
    required this.onSeekCommit,
    required this.onSeekCancel,
  });

  @override
  State<WebMatchProgressBar> createState() => _WebMatchProgressBarState();
}

class _WebMatchProgressBarState extends State<WebMatchProgressBar> {
  // Flutter's DragGestureRecognizer invokes onHorizontalDragEnd (not onCancel)
  // when a PointerCancelEvent arrives after a drag is accepted. Track cancel via
  // an inner Listener (which receives the event first) so we discard the seek.
  bool _dragCancelled = false;
  Duration? _dragTarget;

  @override
  void didUpdateWidget(covariant WebMatchProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDragging && !widget.isDragging) {
      _dragTarget = null;
      _dragCancelled = false;
    }
  }

  Duration _targetFromFraction(double fraction, int totalMs) {
    final targetFraction = fraction.clamp(0.0, 1.0);
    final elapsed = Duration(milliseconds: (totalMs * targetFraction).round());
    return widget.matchOffset + elapsed;
  }

  void _handleFractionGesture(
    double localDx,
    double barWidth,
    int totalMs, {
    required bool commit,
  }) {
    if (barWidth <= 0 || totalMs <= 0) return;
    final fraction = localDx / barWidth;
    if (!fraction.isFinite) return;
    final target = _targetFromFraction(fraction, totalMs);
    if (commit) {
      _dragTarget = null;
      widget.onSeekCommit(target);
    } else {
      _dragTarget = target;
      widget.onSeekPreview(target);
    }
  }

  Duration _clampDisplay(Duration d) {
    if (d < Duration.zero) {
      return Duration.zero;
    }
    if (widget.totalDuration > Duration.zero && d > widget.totalDuration) {
      return widget.totalDuration;
    }
    return d;
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.totalDuration.inMilliseconds;
    final hasDuration = totalMs > 0;
    final currentMs = widget.displayPosition.inMilliseconds.clamp(
      0,
      hasDuration ? totalMs : 1,
    );
    final progress = hasDuration ? (currentMs / totalMs).clamp(0.0, 1.0) : 0.0;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: widget.isCompact ? 10 : 14,
        vertical: widget.isCompact ? 6 : 8,
      ),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                key: const Key('progress_elapsed_time_text'),
                hasDuration
                    ? formatMatchDuration(widget.displayPosition)
                    : '--:--',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              if (widget.showLiveBadge)
                Container(
                  key: const Key('player_live_badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFC62828),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'LIVE',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.6,
                    ),
                  ),
                )
              else
                Text(
                  key: const Key('progress_total_time_text'),
                  hasDuration
                      ? formatMatchDuration(widget.totalDuration)
                      : '--:--',
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, barConstraints) {
              final barWidth = barConstraints.maxWidth.isFinite
                  ? barConstraints.maxWidth
                  : 0.0;
              final dotDiameter = widget.isDragging ? 18.0 : 14.0;
              final trackHeight = widget.isDragging ? 8.0 : 5.0;
              final maxDotX = barWidth > 0 ? barWidth : 0.0;
              final dotX = (progress * maxDotX).clamp(0.0, maxDotX);
              final maxLeft = barWidth > dotDiameter
                  ? barWidth - dotDiameter
                  : 0.0;

              final nextDisplay = _clampDisplay(
                widget.displayPosition + WebMatchProgressBar._stepDuration,
              );
              final prevDisplay = _clampDisplay(
                widget.displayPosition - WebMatchProgressBar._stepDuration,
              );

              return Semantics(
                slider: true,
                label: 'Match progress',
                value: hasDuration
                    ? formatMatchDuration(widget.displayPosition)
                    : 'Unknown',
                increasedValue: hasDuration
                    ? formatMatchDuration(nextDisplay)
                    : null,
                decreasedValue: hasDuration
                    ? formatMatchDuration(prevDisplay)
                    : null,
                onIncrease: hasDuration
                    ? () =>
                          widget.onSeekCommit(widget.matchOffset + nextDisplay)
                    : null,
                onDecrease: hasDuration
                    ? () =>
                          widget.onSeekCommit(widget.matchOffset + prevDisplay)
                    : null,
                child: GestureDetector(
                  key: const Key('draggable_progress_bar'),
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: hasDuration
                      ? (details) {
                          _dragCancelled = false;
                          _handleFractionGesture(
                            details.localPosition.dx,
                            barWidth,
                            totalMs,
                            commit: false,
                          );
                        }
                      : null,
                  onHorizontalDragUpdate: hasDuration
                      ? (details) => _handleFractionGesture(
                          details.localPosition.dx,
                          barWidth,
                          totalMs,
                          commit: false,
                        )
                      : null,
                  onHorizontalDragEnd: hasDuration
                      ? (_) {
                          final target =
                              _dragTarget ??
                              (widget.matchOffset + widget.displayPosition);
                          _dragTarget = null;
                          if (_dragCancelled) {
                            _dragCancelled = false;
                            return;
                          }
                          widget.onSeekCommit(target);
                        }
                      : null,
                  onHorizontalDragCancel: hasDuration
                      ? () {
                          _dragTarget = null;
                          widget.onSeekCancel();
                        }
                      : null,
                  onTapUp: hasDuration
                      ? (details) => _handleFractionGesture(
                          details.localPosition.dx,
                          barWidth,
                          totalMs,
                          commit: true,
                        )
                      : null,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (_) {
                      _dragCancelled = false;
                      _dragTarget = null;
                    },
                    onPointerCancel: (_) {
                      if (!hasDuration ||
                          (!widget.isDragging && _dragTarget == null)) {
                        return;
                      }
                      _dragCancelled = true;
                      _dragTarget = null;
                      widget.onSeekCancel();
                    },
                    child: MouseRegion(
                      cursor: hasDuration
                          ? SystemMouseCursors.click
                          : SystemMouseCursors.basic,
                      child: Container(
                        height: widget.isCompact ? 32 : 28,
                        alignment: Alignment.center,
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.centerLeft,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(
                                trackHeight / 2,
                              ),
                              child: SizedBox(
                                width: maxDotX,
                                height: trackHeight,
                                child: LinearProgressIndicator(
                                  value: progress,
                                  minHeight: trackHeight,
                                  backgroundColor: Colors.white.withValues(
                                    alpha: 0.38,
                                  ),
                                  valueColor:
                                      const AlwaysStoppedAnimation<Color>(
                                        Color(0xFF0D7FF2),
                                      ),
                                ),
                              ),
                            ),
                            if (hasDuration)
                              Positioned(
                                key: const Key('progress_bar_scrubber_dot'),
                                left: (dotX - dotDiameter / 2).clamp(
                                  0.0,
                                  maxLeft,
                                ),
                                child: Container(
                                  width: dotDiameter,
                                  height: dotDiameter,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color: const Color(
                                          0xFF0D7FF2,
                                        ).withValues(alpha: 0.8),
                                        blurRadius: widget.isDragging ? 12 : 8,
                                        spreadRadius: widget.isDragging
                                            ? 3
                                            : 1.5,
                                      ),
                                      const BoxShadow(
                                        color: Colors.black45,
                                        blurRadius: 4,
                                        offset: Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
