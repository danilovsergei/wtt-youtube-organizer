import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native_surface_view/native_surface_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativeSurfaceView MethodChannel Contract Tests', () {
    testWidgets('deduplicates onSurfaceCreated + getWid, awaits async onSurfaceDestroyed, and safely ignores post-dispose getWid', (
      WidgetTester tester,
    ) async {
      const platformViewsChannel = MethodChannel('flutter/platform_views');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      int? createdViewId;
      Completer<dynamic>? pendingGetWid;
      const syncGetWidResult = 4242;

      messenger.setMockMethodCallHandler(platformViewsChannel, (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['id'] as int;
          createdViewId = id;
          messenger.setMockMethodCallHandler(MethodChannel('wtt_native_surface_$id'), (surfaceCall) async {
            if (surfaceCall.method == 'getWid') {
              final activeCompleter = pendingGetWid;
              if (activeCompleter != null) return activeCompleter.future;
              return syncGetWidResult;
            }
            return null;
          });
          return 0;
        }
        if (call.method == 'resize') {
          final args = call.arguments as Map;
          return <String, double>{
            'width': (args['width'] as num).toDouble(),
            'height': (args['height'] as num).toDouble(),
          };
        }
        return null;
      });

      NativeSurfaceView.isAndroidOverride = true;
      addTearDown(() {
        NativeSurfaceView.isAndroidOverride = null;
        messenger.setMockMethodCallHandler(platformViewsChannel, null);
        if (createdViewId != null) {
          messenger.setMockMethodCallHandler(MethodChannel('wtt_native_surface_$createdViewId'), null);
        }
      });

      final createdWids = <int>[];
      Completer<void> destroyCompleter = Completer<void>();

      Widget buildApp(bool show) => MaterialApp(
            home: show
                ? NativeSurfaceView(
                    onSurfaceCreated: createdWids.add,
                    onSurfaceDestroyed: () => destroyCompleter.future,
                  )
                : const SizedBox.shrink(),
          );

      // 1. Mount view -> getWid returns 4242 once
      await tester.pumpWidget(buildApp(true));
      await tester.pump();
      expect(createdViewId, isNotNull);
      expect(createdWids, [4242]);

      // 2. Native invokes duplicate onSurfaceCreated(4242) -> deduplicated
      const codec = StandardMethodCodec();
      final channelName = 'wtt_native_surface_$createdViewId';
      await messenger.handlePlatformMessage(
        channelName,
        codec.encodeMethodCall(const MethodCall('onSurfaceCreated', {'wid': 4242})),
        (_) {},
      );
      expect(createdWids, [4242]);

      // 3. onSurfaceDestroyed resets wid and awaits async callback before replying to platform
      var platformReplyReceived = false;
      final destroyFuture = messenger.handlePlatformMessage(
        channelName,
        codec.encodeMethodCall(const MethodCall('onSurfaceDestroyed')),
        (_) {
          platformReplyReceived = true;
        },
      );
      await tester.pump();
      expect(platformReplyReceived, isFalse, reason: 'MethodChannel must wait for async onSurfaceDestroyed teardown');

      destroyCompleter.complete();
      await destroyFuture;
      await tester.pump();
      expect(platformReplyReceived, isTrue);

      // 4. Re-creating surface with 5151 works cleanly after destroy
      await messenger.handlePlatformMessage(
        channelName,
        codec.encodeMethodCall(const MethodCall('onSurfaceCreated', {'wid': 5151})),
        (_) {},
      );
      expect(createdWids, [4242, 5151]);

      // 5. Mount a second view with an in-flight getWid, dispose before getWid completes -> no exception, no callback
      createdViewId = null;
      final inFlightGetWid = Completer<dynamic>();
      pendingGetWid = inFlightGetWid;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(buildApp(true));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      inFlightGetWid.complete(9999);
      await tester.pump();
      expect(createdWids, [4242, 5151]);
      expect(tester.takeException(), isNull);
    });
  });
}
