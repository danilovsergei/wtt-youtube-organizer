import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/log_service.dart';
import 'package:flutter_app/widgets/diagnostics_screen.dart';

void main() {
  group('LogService Unit Tests', () {
    setUp(() {
      LogService.instance.clear();
    });

    test('log() records entries and formats timestamp', () {
      LogService.instance.log('Test message 1');
      LogService.instance.log('Test message 2');

      final logs = LogService.instance.logs;
      expect(logs.length, equals(2));
      expect(logs[0].message, equals('Test message 1'));
      expect(logs[1].message, equals('Test message 2'));
      expect(
        logs[0].formattedTime,
        matches(RegExp(r'^\d{2}:\d{2}:\d{2}\.\d{3}')),
      );
    });

    test('clear() flushes all entries', () {
      LogService.instance.log('Entry to clear');
      expect(LogService.instance.logs.length, equals(1));

      LogService.instance.clear();
      expect(LogService.instance.logs, isEmpty);
    });

    test('exportFormattedLogs() includes system metadata header', () {
      LogService.instance.log('Sample log entry');
      final export = LogService.instance.exportFormattedLogs();

      expect(export, contains('WTT Organizer Diagnostics Report'));
      expect(export, contains('OS:'));
      expect(export, contains('Sample log entry'));
    });

    test('Log buffer caps at maxEntries (ring buffer behavior)', () {
      for (int i = 0; i < LogService.maxEntries + 50; i++) {
        LogService.instance.log('Message $i');
      }

      final logs = LogService.instance.logs;
      expect(logs.length, equals(LogService.maxEntries));
      // First 50 should have been dropped
      expect(logs.first.message, equals('Message 50'));
      expect(
        logs.last.message,
        equals('Message ${LogService.maxEntries + 49}'),
      );
    });

    test('platform helpers return web and native labels', () {
      expect(LogService.platformLabelFor(isWeb: true), equals('web'));
      expect(
        LogService.platformSummaryFor(isWeb: true),
        equals('web (browser)'),
      );
      expect(LogService.platformLabelFor(isWeb: false), isNot(equals('web')));
      expect(
        LogService.platformSummaryFor(isWeb: false),
        isNot(equals('web (browser)')),
      );
    });
  });

  group('DiagnosticsScreen', () {
    void mockClipboard(WidgetTester tester, void Function(String?) onCopy) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            onCopy((call.arguments as Map)['text'] as String?);
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
    }

    setUp(LogService.instance.clear);
    tearDown(LogService.instance.clear);

    testWidgets(
      'Web shows primary Copy Logs button with Copied! state and own SnackBar',
      (WidgetTester tester) async {
        String? copiedText;
        mockClipboard(tester, (text) => copiedText = text);

        LogService.instance.log('[WTT_WEB_PLAYER] web diagnostics entry');
        // Pump without an external Scaffold to match production MaterialPageRoute.
        await tester.pumpWidget(
          const MaterialApp(home: DiagnosticsScreen(isWeb: true)),
        );
        await tester.pump();

        expect(find.text('WEB'), findsOneWidget);
        expect(find.text('Share Link'), findsNothing);
        expect(find.byKey(const Key('share_logs_button')), findsNothing);
        expect(find.byKey(const Key('copy_logs_button')), findsOneWidget);
        expect(find.text('Copy Logs'), findsOneWidget);

        await tester.tap(find.byKey(const Key('copy_logs_button')));
        await tester.pump();

        expect(copiedText, contains('[WTT_WEB_PLAYER] web diagnostics entry'));
        expect(find.text('Copied!'), findsOneWidget);
        expect(find.byIcon(Icons.check), findsOneWidget);
        expect(find.text('Logs copied to clipboard'), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        expect(find.text('Copy Logs'), findsOneWidget);
        expect(find.byIcon(Icons.copy), findsOneWidget);
      },
    );

    testWidgets('Native shows Share Link and Copy Logs icon button', (
      WidgetTester tester,
    ) async {
      String? copiedText;
      mockClipboard(tester, (text) => copiedText = text);

      LogService.instance.log('[WTT_PLAYER] native diagnostics entry');
      await tester.pumpWidget(
        const MaterialApp(home: DiagnosticsScreen(isWeb: false)),
      );
      await tester.pump();

      expect(find.byKey(const Key('share_logs_button')), findsOneWidget);
      expect(find.text('Share Link'), findsOneWidget);
      expect(find.byKey(const Key('copy_logs_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('copy_logs_button')));
      await tester.pump();

      expect(copiedText, contains('[WTT_PLAYER] native diagnostics entry'));
      expect(find.text('Logs copied to clipboard'), findsOneWidget);
    });

    testWidgets(
      'Web diagnostics shows All, Player, Errors chips, hides A/V Sync and MPV, and filters Player logs',
      (WidgetTester tester) async {
        LogService.instance.log('[WTT_WEB_PLAYER] web player event');
        LogService.instance.log('[WTT_PLAYER] native player event');
        LogService.instance.log('[SYNC] unrelated sync event');

        await tester.pumpWidget(
          const MaterialApp(home: DiagnosticsScreen(isWeb: true)),
        );
        await tester.pump();

        expect(find.text('All'), findsOneWidget);
        expect(find.text('Player'), findsOneWidget);
        expect(find.text('Errors'), findsOneWidget);
        expect(find.text('A/V Sync'), findsNothing);
        expect(find.text('MPV'), findsNothing);

        await tester.tap(find.text('Player'));
        await tester.pump();

        expect(
          find.textContaining('[WTT_WEB_PLAYER] web player event'),
          findsOneWidget,
        );
        expect(
          find.textContaining('[WTT_PLAYER] native player event'),
          findsOneWidget,
        );
        expect(
          find.textContaining('[SYNC] unrelated sync event'),
          findsNothing,
        );
      },
    );

    testWidgets('Native diagnostics keeps All, A/V Sync, MPV, Errors chips', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: DiagnosticsScreen(isWeb: false)),
      );
      await tester.pump();

      expect(find.text('All'), findsOneWidget);
      expect(find.text('A/V Sync'), findsOneWidget);
      expect(find.text('MPV'), findsOneWidget);
      expect(find.text('Errors'), findsOneWidget);
      expect(find.text('Player'), findsNothing);
    });
  });
}
