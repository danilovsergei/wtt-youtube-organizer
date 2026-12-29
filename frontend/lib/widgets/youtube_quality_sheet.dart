import 'package:flutter/material.dart';

import '../video/web_youtube_bridge.dart';
import 'tv_focusable.dart';

/// Opens a dark modal bottom sheet letting the user pick a preferred YouTube
/// resolution directly (with an `Open YouTube Controls` fallback).
Future<void> showYoutubeQualitySheet(
  BuildContext context, {
  required String currentQualityLabel,
  required String preferredQuality,
  required List<String> availableQualities,
  required ValueChanged<String> onSelectQuality,
  required VoidCallback onOpenYoutubeControls,
}) {
  final maxHeight = MediaQuery.sizeOf(context).height * 0.85;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1E293B),
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: maxHeight),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => YoutubeQualitySheet(
      currentQualityLabel: currentQualityLabel,
      preferredQuality: preferredQuality,
      availableQualities: availableQualities,
      onSelectQuality: (quality) {
        Navigator.of(sheetContext).pop();
        onSelectQuality(quality);
      },
      onOpenYoutubeControls: () {
        Navigator.of(sheetContext).pop();
        onOpenYoutubeControls();
      },
    ),
  );
}

class YoutubeQualitySheet extends StatelessWidget {
  final String currentQualityLabel;
  final String preferredQuality;
  final List<String> availableQualities;
  final ValueChanged<String> onSelectQuality;
  final VoidCallback onOpenYoutubeControls;

  const YoutubeQualitySheet({
    super.key,
    required this.currentQualityLabel,
    required this.preferredQuality,
    required this.availableQualities,
    required this.onSelectQuality,
    required this.onOpenYoutubeControls,
  });

  Widget _buildOption({
    required Key key,
    required String label,
    String? subtitle,
    required bool selected,
    required bool autoFocus,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Semantics(
        selected: selected,
        inMutuallyExclusiveGroup: true,
        button: true,
        child: TvFocusable(
          key: key,
          autoFocus: autoFocus,
          onTap: onTap,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          borderRadius: BorderRadius.circular(8),
          child: Row(
            children: [
              ExcludeSemantics(
                child: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  color: selected
                      ? const Color(0xFF38BDF8)
                      : const Color(0xFFCBD5E1),
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 1),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: Color(0xFFCBD5E1),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final normalizedPref = preferredQuality.trim().toLowerCase();
    final isBestSelected = normalizedPref.isEmpty || normalizedPref == 'best';
    final isAutoSelected = normalizedPref == 'auto';
    final hasMatchedResolution = availableQualities.contains(normalizedPref);
    final autoFocusBest =
        isBestSelected || (!isAutoSelected && !hasMatchedResolution);

    return SafeArea(
      key: const Key('youtube_quality_sheet'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              spacing: 10,
              runSpacing: 6,
              children: [
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.tune_rounded,
                      color: Color(0xFF38BDF8),
                      size: 20,
                    ),
                    SizedBox(width: 10),
                    Text(
                      'Video Quality',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFF38BDF8),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    'Playing $currentQualityLabel',
                    style: const TextStyle(
                      color: Color(0xFF7DD3FC),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _buildOption(
              key: const Key('quality_option_best'),
              label: 'Best available',
              subtitle: 'Automatically selects highest resolution',
              selected: isBestSelected,
              autoFocus: autoFocusBest,
              onTap: () => onSelectQuality('best'),
            ),
            _buildOption(
              key: const Key('quality_option_auto'),
              label: 'Auto (YouTube)',
              subtitle: 'Let YouTube adjust quality dynamically',
              selected: isAutoSelected,
              autoFocus: isAutoSelected,
              onTap: () => onSelectQuality('auto'),
            ),
            if (availableQualities.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Text(
                  'Resolutions appear once playback starts.',
                  style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12),
                ),
              )
            else
              for (final code in availableQualities)
                _buildOption(
                  key: Key('quality_option_$code'),
                  label: formatYoutubeQuality(code),
                  selected: normalizedPref == code,
                  autoFocus: normalizedPref == code,
                  onTap: () => onSelectQuality(code),
                ),
            const Divider(color: Color(0xFF334155), height: 20),
            TvFocusable(
              key: const Key('quality_sheet_youtube_controls_button'),
              onTap: onOpenYoutubeControls,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              borderRadius: BorderRadius.circular(8),
              child: const Row(
                children: [
                  Icon(
                    Icons.settings_rounded,
                    color: Color(0xFFCBD5E1),
                    size: 18,
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Open YouTube Controls',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 1),
                        Text(
                          'Built-in gear menu & captions (reloads player)',
                          style: TextStyle(
                            color: Color(0xFFCBD5E1),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.arrow_forward_ios_rounded,
                    color: Color(0xFFCBD5E1),
                    size: 13,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
