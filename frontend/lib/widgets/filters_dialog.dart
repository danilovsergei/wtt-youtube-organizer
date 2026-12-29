import 'package:flutter/material.dart';

import '../main.dart';
import 'tv_focusable.dart';

/// Builds a concise single-line summary of the active match and tournament filters.
String buildFilterSummary(FilterController controller) {
  final String matchPart;
  if (controller.showSingles && controller.showDoubles) {
    matchPart = 'Singles & Doubles';
  } else if (controller.showSingles) {
    matchPart = 'Singles';
  } else if (controller.showDoubles) {
    matchPart = 'Doubles';
  } else {
    matchPart = 'No matches';
  }

  final String typePart;
  if (controller.selectedTypes.isEmpty) {
    typePart = 'All senior';
  } else if (controller.selectedTypes.length == 1) {
    typePart = controller.selectedTypes.first.label;
  } else {
    typePart = '${controller.selectedTypes.length} types';
  }

  return '$matchPart • $typePart';
}

/// Opens a vertical, D-pad friendly filters dialog for match and tournament types.
Future<void> showWttFiltersDialog(BuildContext context) {
  final isWideTvLayout = isWideDesktopOrTvSize(MediaQuery.sizeOf(context));
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) {
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFF334155), width: 1.2),
        ),
        titlePadding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 8),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        title: const Row(
          children: [
            Icon(Icons.tune_rounded, color: Color(0xFF38BDF8), size: 22),
            SizedBox(width: 10),
            Text(
              'Filters',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: _FiltersDialogContent(isWideTvLayout: isWideTvLayout),
        actions: [
          ListenableBuilder(
            listenable: filterController,
            builder: (context, _) {
              final hasCustom = filterController.hasCustomFilters;
              return Row(
                children: [
                  Expanded(
                    child: TvFocusable(
                      key: const Key('filters_dialog_reset_button'),
                      semanticsLabel: 'Reset filters',
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      borderRadius: BorderRadius.circular(8),
                      normalBackgroundColor: hasCustom
                          ? const Color(0xFF182634)
                          : const Color(0xFF0F172A),
                      normalBorderColor: const Color(0xFF334155),
                      focusedBorderColor: Colors.white,
                      onTap: filterController.resetFilters,
                      child: Center(
                        child: Text(
                          'Reset',
                          style: TextStyle(
                            color: hasCustom
                                ? const Color(0xFFE2E8F0)
                                : const Color(0xFF94A3B8),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TvFocusable(
                      key: const Key('filters_dialog_done_button'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      borderRadius: BorderRadius.circular(8),
                      // #0B6DD6 gives 5.03:1 contrast against #FFFFFF (WCAG AA).
                      normalBackgroundColor: const Color(0xFF0B6DD6),
                      normalBorderColor: const Color(0xFF0B6DD6),
                      focusedBackgroundColor: const Color(0xFF0B6DD6),
                      focusedBorderColor: Colors.white,
                      onTap: () => Navigator.of(dialogCtx).pop(),
                      child: const Center(
                        child: Text(
                          'Done',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      );
    },
  );
}

class _FiltersDialogContent extends StatefulWidget {
  final bool isWideTvLayout;

  const _FiltersDialogContent({required this.isWideTvLayout});

  @override
  State<_FiltersDialogContent> createState() => _FiltersDialogContentState();
}

class _FiltersDialogContentState extends State<_FiltersDialogContent> {
  late final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420, minWidth: 280),
      child: ListenableBuilder(
        listenable: filterController,
        builder: (context, _) {
          final noMatchTypeSelected =
              !filterController.showSingles && !filterController.showDoubles;
          return Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.only(right: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildSectionHeader('MATCH TYPE'),
                  const SizedBox(height: 4),
                  _FilterToggleRow(
                    key: const Key('filter_row_singles'),
                    label: 'Singles',
                    selected: filterController.showSingles,
                    autoFocus: widget.isWideTvLayout,
                    onTap: filterController.toggleShowSingles,
                  ),
                  const SizedBox(height: 4),
                  _FilterToggleRow(
                    key: const Key('filter_row_doubles'),
                    label: 'Doubles',
                    selected: filterController.showDoubles,
                    onTap: filterController.toggleShowDoubles,
                  ),
                  if (noMatchTypeSelected)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                      child: Row(
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 15,
                            color: Color(0xFFFBBF24),
                          ),
                          SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Select Singles or Doubles to see matches',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFBBF24),
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 10),
                  _buildSectionHeader('TOURNAMENT TYPE'),
                  const SizedBox(height: 2),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      'All senior events shown when none selected',
                      style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
                    ),
                  ),
                  const SizedBox(height: 6),
                  ...TournamentType.values.map(
                    (type) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _FilterToggleRow(
                        key: Key('filter_row_type_${type.name}'),
                        label: type.label,
                        selected: filterController.selectedTypes.contains(type),
                        onTap: () => filterController.toggleType(type),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

Widget _buildSectionHeader(String title) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Text(
      title,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.bold,
        color: Color(0xFF94A3B8),
        letterSpacing: 1.0,
      ),
    ),
  );
}

class _FilterToggleRow extends StatelessWidget {
  final String label;
  final bool selected;
  final bool autoFocus;
  final VoidCallback onTap;

  const _FilterToggleRow({
    super.key,
    required this.label,
    required this.selected,
    this.autoFocus = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      autoFocus: autoFocus,
      isChecked: selected,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      borderRadius: BorderRadius.circular(8),
      normalBackgroundColor: selected
          ? const Color(0xFF0B6DD6).withValues(alpha: 0.2)
          : const Color(0xFF0F172A),
      normalBorderColor: selected
          ? const Color(0xFF38BDF8).withValues(alpha: 0.6)
          : const Color(0xFF334155),
      focusedBorderColor: Colors.white,
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : const Color(0xFFCBD5E1),
                fontSize: 14,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
          Icon(
            selected
                ? Icons.check_box_rounded
                : Icons.check_box_outline_blank_rounded,
            color: selected ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
            size: 20,
          ),
        ],
      ),
    );
  }
}
