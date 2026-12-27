import 'proxy_discovery_service.dart';
import 'settings_service.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:collection';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class LogEntry {
  final DateTime timestamp;
  final String message;

  const LogEntry({
    required this.timestamp,
    required this.message,
  });

  String get formattedTime {
    final h = timestamp.hour.toString().padLeft(2, '0');
    final m = timestamp.minute.toString().padLeft(2, '0');
    final s = timestamp.second.toString().padLeft(2, '0');
    final ms = timestamp.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  @override
  String toString() => '[$formattedTime] $message';
}

class LogService extends ChangeNotifier {
  static final LogService instance = LogService._();
  LogService._();

  static const int maxEntries = 1000;
  static const int maxSessionFileBytes = 250 * 1024;
  static const int maxPreviousSessionExportBytes = 64 * 1024;
  static const int maxCrashFileBytes = 32 * 1024;
  static const String currentSessionFileName = 'current_session.log';
  static const String previousSessionFileName = 'previous_session.log';
  static const String lastCrashFileName = 'last_crash.log';
  static const MethodChannel _settingsChannel = MethodChannel('wtt/settings');

  final DoubleLinkedQueue<LogEntry> _logs = DoubleLinkedQueue<LogEntry>();

  File? _currentSessionFile;
  File? _previousSessionFile;
  File? _lastCrashFile;
  bool _initialized = false;
  bool _globalHandlersInstalled = false;
  bool _recordingCrash = false;
  int _currentSessionBytes = 0;
  final List<String> _pendingDiskLines = <String>[];
  bool _flushScheduled = false;
  Future<void> _writeChain = Future<void>.value();

  @visibleForTesting
  bool? isAndroidOverride;

  @visibleForTesting
  Future<List<Map<String, dynamic>>> Function()? exitReasonsProvider;

  @visibleForTesting
  Future<List<String>> Function()? serverLogsProvider;

  List<LogEntry> get logs => _logs.toList();

  @visibleForTesting
  void resetForTesting() {
    _logs.clear();
    _currentSessionFile = null;
    _previousSessionFile = null;
    _lastCrashFile = null;
    _initialized = false;
    _globalHandlersInstalled = false;
    _recordingCrash = false;
    _currentSessionBytes = 0;
    _pendingDiskLines.clear();
    _flushScheduled = false;
    _writeChain = Future<void>.value();
    isAndroidOverride = null;
    exitReasonsProvider = null;
    serverLogsProvider = null;
  }

  static String platformLabelFor({required bool isWeb}) =>
      isWeb ? 'web' : Platform.operatingSystem;

  static String platformSummaryFor({required bool isWeb}) => isWeb
      ? 'web (browser)'
      : '${Platform.operatingSystem} (${Platform.operatingSystemVersion})';

  /// Initializes rolling on-disk session logs, rotating the prior session file cleanly.
  Future<void> initialize({Directory? logDirectory}) async {
    if (kIsWeb && logDirectory == null) return;
    if (_initialized && logDirectory == null) return;

    await _writeChain;

    try {
      final dir = logDirectory ?? Directory(await SettingsService.instance.getFilesDirPath());
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      _currentSessionFile = File('${dir.path}/$currentSessionFileName');
      _previousSessionFile = File('${dir.path}/$previousSessionFileName');
      _lastCrashFile = File('${dir.path}/$lastCrashFileName');

      final currentFile = _currentSessionFile!;
      if (currentFile.existsSync() && currentFile.lengthSync() > 0) {
        final rotated = _readTailUtf8(currentFile, maxSessionFileBytes);
        _previousSessionFile!.writeAsStringSync(rotated, flush: true);
      }

      final header = StringBuffer()
        ..writeln('=== WTT Session Started: ${DateTime.now().toUtc().toIso8601String()} ===')
        ..writeln('=== OS: ${platformSummaryFor(isWeb: kIsWeb)} ===');
      for (final earlyEntry in _logs) {
        header.writeln(earlyEntry.toString());
      }
      _pendingDiskLines.clear();

      final initialText = header.toString();
      currentFile.writeAsStringSync(initialText, flush: true);
      _currentSessionBytes = currentFile.lengthSync();
      _initialized = true;
    } catch (_) {
      // Never block app startup if filesystem logging is unavailable
    }
  }

  /// Installs global Dart/Flutter uncaught error handlers that persist crashes to last_crash.log.
  void installGlobalErrorHandlers() {
    if (_globalHandlersInstalled) return;
    _globalHandlersInstalled = true;

    final previousFlutterOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      recordCrashSync(
        details.exception,
        details.stack,
        source: 'FlutterError (${details.context ?? "framework"})',
      );
      if (previousFlutterOnError != null) {
        previousFlutterOnError(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    final previousPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      recordCrashSync(error, stack, source: 'PlatformDispatcher');
      return previousPlatformOnError?.call(error, stack) ?? false;
    };
  }

  /// Synchronously persists an uncaught error and stack trace to last_crash.log.
  void recordCrashSync(Object error, StackTrace? stack, {String source = 'Dart'}) {
    if (_recordingCrash) return;
    _recordingCrash = true;
    try {
      final crashFile = _lastCrashFile;
      if (crashFile != null) {
        final raw = StringBuffer()
          ..writeln('Timestamp: ${DateTime.now().toUtc().toIso8601String()}')
          ..writeln('Source: $source')
          ..writeln('OS: ${platformSummaryFor(isWeb: kIsWeb)}')
          ..writeln('Error: $error')
          ..writeln('StackTrace:')
          ..writeln(stack?.toString() ?? '<none>');
        final capped = _capPrefixUtf8(raw.toString(), maxCrashFileBytes);
        crashFile.writeAsStringSync(capped, flush: true);
      }
      log('[CRASH] ($source) $error');
    } catch (_) {
      // Best-effort crash capture must never throw during an active error handler
    } finally {
      _recordingCrash = false;
    }
  }

  void log(String message) {
    final entry = LogEntry(
      timestamp: DateTime.now(),
      message: message,
    );
    _logs.addLast(entry);
    while (_logs.length > maxEntries) {
      _logs.removeFirst();
    }
    // Print directly to console for visibility in flatpak run and CLI sessions
    print(entry.toString());
    if (_currentSessionFile != null) {
      _pendingDiskLines.add(entry.toString());
      _scheduleDiskFlush();
    }
    notifyListeners();
  }

  void _scheduleDiskFlush() {
    if (_flushScheduled || _currentSessionFile == null) return;
    _flushScheduled = true;
    scheduleMicrotask(() {
      _flushScheduled = false;
      _writeChain = _writeChain.then((_) => _drainDiskQueue()).catchError((_) {});
    });
  }

  void _drainDiskQueue() {
    final file = _currentSessionFile;
    if (file == null || _pendingDiskLines.isEmpty) return;

    final batch = '${_pendingDiskLines.join('\n')}\n';
    _pendingDiskLines.clear();
    try {
      file.writeAsStringSync(batch, mode: FileMode.append, flush: true);
      _currentSessionBytes += utf8.encode(batch).length;
      if (_currentSessionBytes > maxSessionFileBytes) {
        final trimmed = _readTailUtf8(file, maxSessionFileBytes ~/ 2);
        file.writeAsStringSync(trimmed, flush: true);
        _currentSessionBytes = file.lengthSync();
      }
    } catch (_) {}
  }

  /// Flushes any queued session log writes to disk.
  Future<void> flushDiskLogs() async {
    if (_pendingDiskLines.isNotEmpty) {
      _writeChain = _writeChain.then((_) => _drainDiskQueue()).catchError((_) {});
    }
    await _writeChain;
  }

  /// Queries Android ActivityManager historical process exit reasons (API 30+).
  Future<List<Map<String, dynamic>>> fetchAndroidExitReasons({int maxCount = 5}) async {
    if (exitReasonsProvider != null) {
      try {
        return await exitReasonsProvider!();
      } catch (_) {
        return const <Map<String, dynamic>>[];
      }
    }
    final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
    if (!isAndroid) return const <Map<String, dynamic>>[];

    try {
      final raw = await _settingsChannel
          .invokeMethod<List<dynamic>>('getHistoricalExitReasons', {'maxCount': maxCount})
          .timeout(const Duration(seconds: 2));
      if (raw == null) return const <Map<String, dynamic>>[];
      return raw
          .whereType<Map>()
          .map((item) => item.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return const <Map<String, dynamic>>[];
    }
  }

  static String _readTailUtf8(File file, int maxBytes) {
    final length = file.lengthSync();
    if (length <= 0) return '';
    if (length <= maxBytes) {
      return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    }

    const markerPrefix = '... [truncated older log entries]\n';
    final markerByteCount = utf8.encode(markerPrefix).length;
    final tailBudget = (maxBytes - markerByteCount).clamp(0, maxBytes);

    final raf = file.openSync(mode: FileMode.read);
    late Uint8List bytes;
    try {
      raf.setPositionSync(length - tailBudget);
      bytes = raf.readSync(tailBudget);
    } finally {
      raf.closeSync();
    }

    var start = 0;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    var decoded = utf8.decode(
      start == 0 ? bytes : bytes.sublist(start),
      allowMalformed: true,
    );
    final firstNewline = decoded.indexOf('\n');
    if (firstNewline != -1 && firstNewline + 1 < decoded.length) {
      decoded = decoded.substring(firstNewline + 1);
    }
    return '$markerPrefix$decoded';
  }

  static String _capPrefixUtf8(String text, int maxBytes) {
    final bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    const suffix = '\n... [truncated]';
    final suffixBytes = utf8.encode(suffix).length;
    var end = (maxBytes - suffixBytes).clamp(0, bytes.length);
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return '${utf8.decode(bytes.sublist(0, end), allowMalformed: true)}$suffix';
  }

  static String _formatExitStatus(String reason, int status) {
    if (status <= 0) return '$status';
    if (reason == 'CRASH_NATIVE' || reason == 'SIGNALED') {
      const sigNames = <int, String>{
        4: 'SIGILL',
        6: 'SIGABRT',
        7: 'SIGBUS',
        8: 'SIGFPE',
        9: 'SIGKILL',
        11: 'SIGSEGV',
        15: 'SIGTERM',
      };
      final name = sigNames[status];
      if (name != null) return '$status ($name)';
    }
    return '$status';
  }

  static String _formatMbFromKb(dynamic kbValue) {
    if (kbValue is! num || kbValue <= 0) return '0 MB';
    return '${(kbValue / 1024).round()} MB';
  }

  void clear() {
    _logs.clear();
    notifyListeners();
  }

  void _writeReportHeader(StringBuffer buffer) {
    buffer.writeln('==================================================');
    buffer.writeln('📋 WTT Organizer Diagnostics Report');
    buffer.writeln('📅 Generated: ${DateTime.now().toUtc().toIso8601String()}');
    buffer.writeln('💻 OS: ${platformSummaryFor(isWeb: kIsWeb)}');
    buffer.writeln('🔢 Total Log Entries: ${_logs.length}');
    buffer.writeln('==================================================');
  }

  String exportFormattedLogs() {
    final buffer = StringBuffer();
    _writeReportHeader(buffer);
    buffer.writeln();

    for (final entry in _logs) {
      buffer.writeln(entry.toString());
    }
    return buffer.toString();
  }

  Future<String> exportFormattedLogsWithServerLogs() async {
    await flushDiskLogs().timeout(const Duration(milliseconds: 500), onTimeout: () {});

    final buffer = StringBuffer();
    _writeReportHeader(buffer);

    final exitReasons = await fetchAndroidExitReasons(maxCount: 5);
    if (exitReasons.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('==================================================');
      buffer.writeln('💥 Android Process Exit History (ApplicationExitInfo)');
      buffer.writeln('==================================================');
      for (final item in exitReasons) {
        final tsMs = item['timestampMs'];
        final ts = tsMs is num
            ? DateTime.fromMillisecondsSinceEpoch(tsMs.toInt(), isUtc: true).toIso8601String()
            : 'unknown';
        final reason = item['reason']?.toString() ?? 'UNKNOWN';
        final statusInt = (item['status'] is num) ? (item['status'] as num).toInt() : 0;
        final pid = item['pid'] ?? '?';
        final imp = item['importance'] ?? '?';
        final pss = _formatMbFromKb(item['pssKb']);
        final rss = _formatMbFromKb(item['rssKb']);
        final desc = item['description']?.toString().trim() ?? '';
        final trace = item['traceSnippet']?.toString().trim() ?? '';
        buffer.writeln(
          '• $ts | pid=$pid | reason=$reason | status=${_formatExitStatus(reason, statusInt)} | importance=$imp | pss=$pss | rss=$rss',
        );
        if (desc.isNotEmpty) {
          buffer.writeln('  desc: $desc');
        }
        if (trace.isNotEmpty) {
          buffer.writeln('  trace:');
          for (final line in trace.split('\n')) {
            buffer.writeln('    $line');
          }
        }
      }
    }

    try {
      final crashFile = _lastCrashFile;
      if (crashFile != null && crashFile.existsSync()) {
        final crashText = crashFile.readAsStringSync().trim();
        if (crashText.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('==================================================');
          buffer.writeln('🔥 Last Recorded Crash ($lastCrashFileName)');
          buffer.writeln('==================================================');
          buffer.writeln(crashText);
        }
      }
    } catch (_) {}

    try {
      final prevFile = _previousSessionFile;
      if (prevFile != null && prevFile.existsSync()) {
        final prevText = _readTailUtf8(prevFile, maxPreviousSessionExportBytes).trim();
        if (prevText.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('==================================================');
          buffer.writeln('📜 Previous Session Log Tail ($previousSessionFileName)');
          buffer.writeln('==================================================');
          buffer.writeln(prevText);
        }
      }
    } catch (_) {}

    buffer.writeln();
    buffer.writeln('==================================================');
    buffer.writeln('📋 Current Session Logs (${_logs.length} entries)');
    buffer.writeln('==================================================');
    for (final entry in _logs) {
      buffer.writeln(entry.toString());
    }

    if (!kIsWeb || serverLogsProvider != null) {
      try {
        List<String> serverLogs = const <String>[];
        var serverLabel = '${ProxyDiscoveryService.instance.serverHost ?? '127.0.0.1'}:${ProxyDiscoveryService.instance.serverHttpPort}';
        if (serverLogsProvider != null) {
          serverLogs = await serverLogsProvider!();
          serverLabel = 'mock';
        } else {
          final uri = Uri.parse('http://$serverLabel/api/logs');
          final resp = await http.get(uri).timeout(const Duration(milliseconds: 1500));
          if (resp.statusCode == 200) {
            final json = jsonDecode(resp.body) as Map<String, dynamic>;
            serverLogs = (json['logs'] as List<dynamic>?)?.cast<String>() ?? [];
          }
        }
        if (serverLogs.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('==================================================');
          buffer.writeln('📡 Streaming Server Live Activity Logs ($serverLabel)');
          buffer.writeln('==================================================');
          for (final l in serverLogs) {
            buffer.writeln(l);
          }
        }
      } catch (_) {}
    }

    return buffer.toString();
  }

  Future<String> uploadLogs({String? title}) async {
    final content = await exportFormattedLogsWithServerLogs();
    try {
      final response = await http.post(
        Uri.parse('https://dpaste.org/api/'),
        body: {
          'content': content,
          'title': title ?? 'WTT Organizer Logs (${platformLabelFor(isWeb: kIsWeb)})',
          'expiry_days': '7',
          'syntax': 'text',
        },
      ).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        return response.body.trim();
      } else {
        throw Exception('Failed to upload logs (HTTP ${response.statusCode}): ${response.body}');
      }
    } catch (e) {
      throw Exception('Error uploading logs: $e');
    }
  }

  Future<void> copyToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }
}
