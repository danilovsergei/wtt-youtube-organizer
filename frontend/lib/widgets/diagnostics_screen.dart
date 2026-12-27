import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../services/log_service.dart';
import 'tv_focusable.dart';

class DiagnosticsScreen extends StatefulWidget {
  final VoidCallback? onClose;
  final bool isWeb;

  const DiagnosticsScreen({super.key, this.onClose, this.isWeb = kIsWeb});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  final ScrollController _scrollController = ScrollController();
  final bool _autoScroll = true;
  bool _isUploading = false;
  bool _justCopied = false;
  Timer? _copiedResetTimer;
  String? _filterQuery;
  String _activeFilter = 'All';

  @override
  void initState() {
    super.initState();
    LogService.instance.addListener(_onLogsUpdated);
  }

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    LogService.instance.removeListener(_onLogsUpdated);
    _scrollController.dispose();
    super.dispose();
  }

  void _onLogsUpdated() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {});
        if (_autoScroll && _scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
      return;
    }
    setState(() {});
    if (_autoScroll && _scrollController.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _handleCopyLogs() async {
    try {
      final text = LogService.instance.exportFormattedLogs();
      await LogService.instance.copyToClipboard(text);
      if (mounted) {
        _copiedResetTimer?.cancel();
        setState(() => _justCopied = true);
        _copiedResetTimer = Timer(const Duration(seconds: 2), () {
          if (mounted) setState(() => _justCopied = false);
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Logs copied to clipboard'),
              duration: Duration(seconds: 2),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Failed to copy logs: $e'),
              backgroundColor: Colors.red[800],
            ),
          );
      }
    }
  }

  Future<void> _handleUpload() async {
    setState(() => _isUploading = true);
    try {
      final url = await LogService.instance.uploadLogs();
      if (!mounted) return;
      setState(() => _isUploading = false);
      _showShareDialog(url);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Upload failed: $e'),
          backgroundColor: Colors.red[800],
        ),
      );
    }
  }

  void _showShareDialog(String url) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF141F2B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFF223649), width: 1.5),
        ),
        title: Row(
          children: const [
            Icon(Icons.share, color: Color(0xFF0D7FF2)),
            SizedBox(width: 10),
            Text(
              'Logs Uploaded Successfully',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Share this link or scan the QR code to view logs (valid for 7 days):',
                style: TextStyle(color: Colors.grey, fontSize: 13),
              ),
              const SizedBox(height: 16),
              // QR Code for easy TV-to-Phone scanning
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: QrImageView(
                  data: url,
                  version: QrVersions.auto,
                  size: 180.0,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D1319),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF223649)),
                ),
                child: SelectableText(
                  url,
                  style: const TextStyle(
                    color: Color(0xFF0D7FF2),
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy Link'),
            onPressed: () async {
              try {
                await LogService.instance.copyToClipboard(url);
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      const SnackBar(
                        content: Text('Link copied to clipboard!'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  Navigator.of(context).pop();
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        content: Text('Failed to copy link: $e'),
                        backgroundColor: Colors.red[800],
                      ),
                    );
                }
              }
            },
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0D7FF2),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Color _getLogColor(String msg) {
    if (msg.contains('EXCEPTION') ||
        msg.contains('error') ||
        msg.contains('Failed')) {
      return const Color(0xFFFF5252);
    }
    if (msg.contains('[AV_SYNC]')) {
      return const Color(0xFF00E5FF);
    }
    if (msg.contains('[MPV]')) {
      return const Color(0xFF69F0AE);
    }
    if (msg.contains('[WTT_PLAYER]') || msg.contains('[WTT_WEB_PLAYER]')) {
      return const Color(0xFFFFD740);
    }
    return Colors.white70;
  }

  @override
  Widget build(BuildContext context) {
    final allLogs = LogService.instance.logs;
    final filteredLogs = allLogs.where((entry) {
      if (_activeFilter == 'Player' &&
          !(entry.message.contains('[WTT_WEB_PLAYER]') ||
              entry.message.contains('[WTT_PLAYER]'))) {
        return false;
      }
      if (_activeFilter == 'MPV' &&
          !(entry.message.contains('[MPV]') ||
              entry.message.contains('[WTT_WEB_PLAYER]'))) {
        return false;
      }
      if (_activeFilter == 'A/V Sync' && !entry.message.contains('[AV_SYNC]')) {
        return false;
      }
      if (_activeFilter == 'Errors' &&
          !(entry.message.contains('error') ||
              entry.message.contains('EXCEPTION') ||
              entry.message.contains('Failed'))) {
        return false;
      }
      if (_filterQuery != null && _filterQuery!.isNotEmpty) {
        return entry.message.toLowerCase().contains(
          _filterQuery!.toLowerCase(),
        );
      }
      return true;
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFF090D12),
      body: SafeArea(
        child: Column(
          children: [
            // Header Bar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: const BoxDecoration(
                color: Color(0xFF141F2B),
                border: Border(bottom: BorderSide(color: Color(0xFF223649))),
              ),
              child: Row(
                children: [
                  const Icon(Icons.terminal, color: Color(0xFF0D7FF2)),
                  const SizedBox(width: 8),
                  const Text(
                    'Diagnostics & Logs',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  // Device Badge
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF223649),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      LogService.platformLabelFor(
                        isWeb: widget.isWeb,
                      ).toUpperCase(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.close, color: Colors.white),
                    tooltip: 'Close',
                    onPressed: () {
                      if (widget.onClose != null) {
                        widget.onClose!();
                      } else if (Navigator.of(context).canPop()) {
                        Navigator.of(context).pop();
                      }
                    },
                  ),
                ],
              ),
            ),

            // Toolbar / Filter Bar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: const Color(0xFF0D1319),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: widget.isWeb
                            ? [
                                _buildFilterChip('All'),
                                const SizedBox(width: 6),
                                _buildFilterChip('Player'),
                                const SizedBox(width: 6),
                                _buildFilterChip('Errors'),
                              ]
                            : [
                                _buildFilterChip('All'),
                                const SizedBox(width: 6),
                                _buildFilterChip('A/V Sync'),
                                const SizedBox(width: 6),
                                _buildFilterChip('MPV'),
                                const SizedBox(width: 6),
                                _buildFilterChip('Errors'),
                              ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (widget.isWeb)
                    ElevatedButton.icon(
                      key: const Key('copy_logs_button'),
                      onPressed: _handleCopyLogs,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _justCopied
                            ? const Color(0xFF2E7D32)
                            : const Color(0xFF0D7FF2),
                        foregroundColor: Colors.white,
                        overlayColor: Colors.white.withValues(alpha: 0.16),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        enabledMouseCursor: SystemMouseCursors.click,
                      ),
                      icon: Icon(
                        _justCopied ? Icons.check : Icons.copy,
                        size: 16,
                      ),
                      label: Text(
                        _justCopied ? 'Copied!' : 'Copy Logs',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    )
                  else ...[
                    IconButton(
                      key: const Key('copy_logs_button'),
                      icon: Icon(
                        _justCopied ? Icons.check : Icons.copy,
                        color: _justCopied
                            ? const Color(0xFF69F0AE)
                            : Colors.white70,
                        size: 18,
                      ),
                      tooltip: _justCopied ? 'Copied!' : 'Copy Logs',
                      onPressed: _handleCopyLogs,
                    ),
                    const SizedBox(width: 6),
                    // Upload & Share Button
                    TvFocusable(
                      key: const Key('share_logs_button'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () {
                        if (!_isUploading) {
                          _handleUpload();
                        }
                      },
                      child: Material(
                        color: const Color(0xFF0D7FF2),
                        borderRadius: BorderRadius.circular(8),
                        child: InkWell(
                          canRequestFocus: false,
                          borderRadius: BorderRadius.circular(8),
                          mouseCursor: SystemMouseCursors.click,
                          onTap: _isUploading ? null : _handleUpload,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: _isUploading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.cloud_upload,
                                        color: Colors.white,
                                        size: 16,
                                      ),
                                      SizedBox(width: 6),
                                      Text(
                                        'Share Link',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  // Clear Button
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline,
                      color: Colors.grey,
                      size: 20,
                    ),
                    tooltip: 'Clear Logs',
                    onPressed: () => LogService.instance.clear(),
                  ),
                ],
              ),
            ),

            // Console Logs Output
            Expanded(
              child: Container(
                margin: const EdgeInsets.all(8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF223649)),
                ),
                child: filteredLogs.isEmpty
                    ? const Center(
                        child: Text(
                          'No logs recorded yet. Play a match to capture logs.',
                          style: TextStyle(color: Colors.grey, fontSize: 14),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        itemCount: filteredLogs.length,
                        itemBuilder: (context, index) {
                          final entry = filteredLogs[index];
                          return SelectableText.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '[${entry.formattedTime}] ',
                                  style: TextStyle(
                                    color: Colors.grey[600],
                                    fontSize: 12,
                                  ),
                                ),
                                TextSpan(
                                  text: entry.message,
                                  style: TextStyle(
                                    color: _getLogColor(entry.message),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                            style: widget.isWeb
                                ? const TextStyle(
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  )
                                : const TextStyle(fontFamily: 'monospace'),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterChip(String label) {
    final isSelected = _activeFilter == label;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: () => setState(() => _activeFilter = label),
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: isSelected
                ? const Color(0xFF0D7FF2)
                : const Color(0xFF1E2D3D),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? Colors.white : Colors.grey[400],
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }
}
