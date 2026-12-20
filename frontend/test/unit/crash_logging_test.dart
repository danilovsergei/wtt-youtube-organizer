import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/log_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Persistent Crash & Session Logging Tests', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('wtt_log_test_');
      LogService.instance.resetForTesting();
    });

    tearDown(() {
      LogService.instance.resetForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('wtt/settings'), null);
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('initialize() rotates current_session.log to previous_session.log and flushes pre-init logs', () async {
      final currentFile = File('${tempDir.path}/${LogService.currentSessionFileName}');
      currentFile.writeAsStringSync('old line 1\nold line 2\n');

      // Log an early boot message before disk logger is initialized
      LogService.instance.log('[BOOT] Early startup log');

      await LogService.instance.initialize(logDirectory: tempDir);
      await LogService.instance.flushDiskLogs();

      final prevFile = File('${tempDir.path}/${LogService.previousSessionFileName}');
      expect(prevFile.existsSync(), isTrue);
      expect(prevFile.readAsStringSync(), equals('old line 1\nold line 2\n'));

      final newCurrent = currentFile.readAsStringSync();
      expect(newCurrent, contains('WTT Session Started'));
      expect(newCurrent, contains('[BOOT] Early startup log'));
    });

    test('rotation caps previous_session.log at maxSessionFileBytes preserving newest tail lines on newline boundary', () async {
      final currentFile = File('${tempDir.path}/${LogService.currentSessionFileName}');
      final bigBuffer = StringBuffer();
      for (int i = 0; i < 8000; i++) {
        bigBuffer.writeln('LINE_${i.toString().padLeft(5, '0')}_PADDING_DATA_1234567890_ABCDEF');
      }
      currentFile.writeAsStringSync(bigBuffer.toString());
      expect(currentFile.lengthSync(), greaterThan(LogService.maxSessionFileBytes));

      await LogService.instance.initialize(logDirectory: tempDir);
      await LogService.instance.flushDiskLogs();

      final prevFile = File('${tempDir.path}/${LogService.previousSessionFileName}');
      expect(prevFile.existsSync(), isTrue);
      expect(prevFile.lengthSync(), lessThanOrEqualTo(LogService.maxSessionFileBytes));

      final prevText = prevFile.readAsStringSync();
      expect(prevText, contains('LINE_07999_'));
      expect(prevText, isNot(contains('LINE_00000_')));
      // Starts cleanly on a full line (no torn prefix)
      final nonMarkerLines = prevText.split('\n').where((l) => l.isNotEmpty && !l.startsWith('... [truncated')).toList();
      expect(nonMarkerLines.first, startsWith('LINE_'));
    });

    test('continuous logging appends to current_session.log and trims in-place past maxSessionFileBytes', () async {
      await LogService.instance.initialize(logDirectory: tempDir);

      final bigChunk = 'X' * 1024;
      for (int i = 0; i < 300; i++) {
        LogService.instance.log('STREAM_$i $bigChunk');
      }
      await LogService.instance.flushDiskLogs();

      final currentFile = File('${tempDir.path}/${LogService.currentSessionFileName}');
      expect(currentFile.existsSync(), isTrue);
      expect(currentFile.lengthSync(), lessThanOrEqualTo(LogService.maxSessionFileBytes));

      final text = currentFile.readAsStringSync();
      expect(text, contains('STREAM_299 '));
      expect(text, isNot(contains('STREAM_0 ')));
    });

    test('recordCrashSync() writes last_crash.log immediately and caps oversized stack traces', () async {
      await LogService.instance.initialize(logDirectory: tempDir);

      final hugeStackLines = List.generate(1200, (i) => '#$i   pkg/file.dart:$i:1').join('\n');
      LogService.instance.recordCrashSync(
        StateError('Simulated fatal failure'),
        StackTrace.fromString(hugeStackLines),
        source: 'UnitTest',
      );

      final crashFile = File('${tempDir.path}/${LogService.lastCrashFileName}');
      expect(crashFile.existsSync(), isTrue);
      expect(crashFile.lengthSync(), lessThanOrEqualTo(LogService.maxCrashFileBytes));

      final content = crashFile.readAsStringSync();
      expect(content, contains('Source: UnitTest'));
      expect(content, contains('Bad state: Simulated fatal failure'));
      expect(content, contains('#0   pkg/file.dart:0:1'));
    });

    test('installGlobalErrorHandlers() captures FlutterError and PlatformDispatcher errors to last_crash.log while delegating', () async {
      await LogService.instance.initialize(logDirectory: tempDir);

      final originalFlutterOnError = FlutterError.onError;
      final originalPlatformOnError = PlatformDispatcher.instance.onError;
      var forwardedFlutterErrors = 0;
      var forwardedPlatformErrors = 0;

      FlutterError.onError = (details) {
        forwardedFlutterErrors++;
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        forwardedPlatformErrors++;
        return true;
      };

      addTearDown(() {
        FlutterError.onError = originalFlutterOnError;
        PlatformDispatcher.instance.onError = originalPlatformOnError;
      });

      LogService.instance.installGlobalErrorHandlers();

      FlutterError.onError!(
        FlutterErrorDetails(
          exception: ArgumentError('Bad widget prop'),
          stack: StackTrace.current,
          context: ErrorDescription('during widget build'),
        ),
      );

      final crashFile = File('${tempDir.path}/${LogService.lastCrashFileName}');
      expect(crashFile.existsSync(), isTrue);
      expect(crashFile.readAsStringSync(), contains('Invalid argument(s): Bad widget prop'));
      expect(forwardedFlutterErrors, 1);

      final handled = PlatformDispatcher.instance.onError!(
        UnsupportedError('Async zone uncaught'),
        StackTrace.current,
      );
      expect(handled, isTrue);
      expect(crashFile.readAsStringSync(), contains('Unsupported operation: Async zone uncaught'));
      expect(forwardedPlatformErrors, 1);
    });

    test('exportFormattedLogsWithServerLogs() includes Android ApplicationExitInfo, last_crash.log, previous_session.log tail, and server logs', () async {
      File('${tempDir.path}/${LogService.previousSessionFileName}')
          .writeAsStringSync('[23:59:58.000] [WTT_PLAYER] Opening stream HLS 312\n[23:59:59.100] [MPV] Playing ok\n');
      File('${tempDir.path}/${LogService.lastCrashFileName}')
          .writeAsStringSync('Source: AndroidJVM\nThread: main\njava.lang.IllegalStateException: surface lost\n');

      await LogService.instance.initialize(logDirectory: tempDir);
      LogService.instance.log('[APP] Reopened after crash');

      LogService.instance.isAndroidOverride = true;
      const settingsChannel = MethodChannel('wtt/settings');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(settingsChannel, (call) async {
        if (call.method == 'getHistoricalExitReasons') {
          return <Map<String, dynamic>>[
            {
              'timestampMs': 1765675941727,
              'pid': 10050,
              'reasonCode': 5,
              'reason': 'CRASH_NATIVE',
              'status': 11,
              'importance': 100,
              'pssKb': 524288,
              'rssKb': 589824,
              'description': 'crash',
              'traceSnippet': 'backtrace:\n  #00 pc 00123 libGLESv2_powervr.so',
            },
            {
              'timestampMs': 1765675000000,
              'pid': 11683,
              'reasonCode': 6,
              'reason': 'ANR',
              'status': 0,
              'importance': 100,
              'pssKb': 479232,
              'rssKb': 363520,
              'description': 'Input dispatching timed out',
              'traceSnippet': '"main" prio=5 Blocked in pthread_cond_wait',
            },
          ];
        }
        return null;
      });

      LogService.instance.serverLogsProvider = () async => ['[SERVER] Served /stream/abc itag=312'];

      final report = await LogService.instance.exportFormattedLogsWithServerLogs();

      expect(report, contains('Android Process Exit History (ApplicationExitInfo)'));
      expect(report, contains('CRASH_NATIVE'));
      expect(report, contains('11 (SIGSEGV)'));
      expect(report, contains('512 MB'));
      expect(report, contains('libGLESv2_powervr.so'));
      expect(report, contains('Input dispatching timed out'));

      expect(report, contains('Last Recorded Crash (last_crash.log)'));
      expect(report, contains('IllegalStateException: surface lost'));

      expect(report, contains('Previous Session Log Tail (previous_session.log)'));
      expect(report, contains('[WTT_PLAYER] Opening stream HLS 312'));

      expect(report, contains('[APP] Reopened after crash'));
      expect(report, contains('Streaming Server Live Activity Logs'));
      expect(report, contains('[SERVER] Served /stream/abc itag=312'));
    });

    test('exportFormattedLogsWithServerLogs() omits empty crash/previous/exit sections cleanly', () async {
      await LogService.instance.initialize(logDirectory: tempDir);
      LogService.instance.log('[APP] Clean startup');
      LogService.instance.exitReasonsProvider = () async => <Map<String, dynamic>>[];

      final report = await LogService.instance.exportFormattedLogsWithServerLogs();

      expect(report, contains('[APP] Clean startup'));
      expect(report, isNot(contains('Android Process Exit History')));
      expect(report, isNot(contains('Last Recorded Crash')));
      expect(report, isNot(contains('Previous Session Log Tail')));
    });

    test('Android Kotlin contract: MainActivity exposes getHistoricalExitReasons and JVM uncaught exception handler', () {
      final mainActivityPath = File('android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt').existsSync()
          ? 'android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt'
          : 'frontend/android/app/src/main/kotlin/com/example/flutter_app/MainActivity.kt';

      final mainKt = File(mainActivityPath).readAsStringSync();
      expect(mainKt, contains('getHistoricalExitReasons'));
      expect(mainKt, contains('getHistoricalProcessExitReasons'));
      expect(mainKt, contains('setDefaultUncaughtExceptionHandler'));
      expect(mainKt, contains('last_crash.log'));
      expect(mainKt, contains('traceInputStream'));
      expect(mainKt, contains('BackgroundMode.transparent'));
      expect(mainKt, contains('getFlutterShellArgs'));
    });
  });
}
