import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/device_pairing_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/services/user_database_sync_service.dart';
import 'package:flutter_app/widgets/linked_devices_screen.dart';
import 'package:flutter_app/widgets/tv_focusable.dart';

void main() {
  testWidgets(
    'LinkedDevicesScreen Show Pairing Code succeeds when Cloud Sync is disconnected (no PGRST203)',
    (WidgetTester tester) async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;

      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;

      late Directory tempDir;
      late HttpServer server;
      Map<String, dynamic>? capturedBody;
      bool createResponded = false;
      bool claimResponded = false;

      await tester.runAsync(() async {
        tempDir = Directory.systemTemp.createTempSync('linked_devices_reg_');
        SettingsService.instance.customSettingsPath = '${tempDir.path}/settings.json';
        await UserDatabaseSyncService.instance.disconnect();

        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        DevicePairingService.instance.customRpcBaseUrl =
            'http://127.0.0.1:${server.port}/rest/v1/rpc';

        server.listen((HttpRequest request) async {
          request.response.headers.contentType = ContentType.json;
          if (request.uri.path.endsWith('/create_device_pairing')) {
            final body = await utf8.decodeStream(request);
            final map = jsonDecode(body) as Map<String, dynamic>;
            capturedBody = map;

            if (!map.containsKey('p_creator_payload')) {
              request.response.statusCode = 300;
              request.response.write(jsonEncode({
                'code': 'PGRST203',
                'details': null,
                'hint': 'Try renaming the parameters or the function itself in the database so function overloading can be resolved',
                'message': 'Could not choose the best candidate function between: public.create_device_pairing(p_device_name => text, p_secret_token => text), public.create_device_pairing(p_device_name => text, p_secret_token => text, p_creator_payload => jsonb)',
              }));
            } else {
              expect(map['p_creator_payload'], isNull);
              request.response.write(jsonEncode({
                'session_id': 'sess-widget-1',
                'code': '654321',
                'device_name': 'Android Phone',
                'expires_at': DateTime.now().add(const Duration(minutes: 5)).toIso8601String(),
              }));
            }
            await request.response.close();
            createResponded = true;
            return;
          } else if (request.uri.path.endsWith('/claim_device_pairing')) {
            request.response.write(jsonEncode({'status': 'expired'}));
            await request.response.close();
            claimResponded = true;
            return;
          } else {
            request.response.statusCode = 404;
          }
          await request.response.close();
        });
      });

      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        HttpOverrides.global = previousOverrides;
        DevicePairingService.instance.customRpcBaseUrl = null;
        SettingsService.instance.customSettingsPath = null;
        await tester.runAsync(() async {
          await server.close(force: true);
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: LinkedDevicesScreen(),
        ),
      );

      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final showCodeFinder = find.text('Show Pairing Code');
      expect(showCodeFinder, findsOneWidget);
      final focusableFinder = find.ancestor(
        of: showCodeFinder,
        matching: find.byType(TvFocusable),
      );
      await tester.ensureVisible(focusableFinder);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.runAsync(() async {
        await tester.tap(focusableFinder);
        await tester.pump();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!createResponded && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();

      expect(capturedBody, isNotNull);
      expect(capturedBody!.containsKey('p_creator_payload'), isTrue);
      expect(find.textContaining('Please check your internet connection'), findsNothing);
      expect(find.text('PAIRING CODE'), findsOneWidget);
      expect(find.text('654 - 321'), findsOneWidget);

      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!claimResponded && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'LinkedDevicesScreen surfaces HTTP error details when createPairingSession returns non-200',
    (WidgetTester tester) async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;

      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;

      late Directory tempDir;
      late HttpServer server;
      bool createResponded = false;

      await tester.runAsync(() async {
        tempDir = Directory.systemTemp.createTempSync('linked_devices_err_');
        SettingsService.instance.customSettingsPath = '${tempDir.path}/settings.json';
        await UserDatabaseSyncService.instance.disconnect();

        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        DevicePairingService.instance.customRpcBaseUrl =
            'http://127.0.0.1:${server.port}/rest/v1/rpc';

        server.listen((HttpRequest request) async {
          request.response.headers.contentType = ContentType.json;
          if (request.uri.path.endsWith('/create_device_pairing')) {
            await utf8.decodeStream(request);
            request.response.statusCode = 500;
            request.response.write(jsonEncode({
              'code': '57014',
              'message': 'db overload',
            }));
            await request.response.close();
            createResponded = true;
            return;
          }
          request.response.statusCode = 404;
          await request.response.close();
        });
      });

      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        HttpOverrides.global = previousOverrides;
        DevicePairingService.instance.customRpcBaseUrl = null;
        SettingsService.instance.customSettingsPath = null;
        await tester.runAsync(() async {
          await server.close(force: true);
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: LinkedDevicesScreen(),
        ),
      );

      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final focusableFinder = find.ancestor(
        of: find.text('Show Pairing Code'),
        matching: find.byType(TvFocusable),
      );
      await tester.ensureVisible(focusableFinder);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.runAsync(() async {
        await tester.tap(focusableFinder);
        await tester.pump();
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!createResponded && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('HTTP 500'), findsOneWidget);
      expect(find.textContaining('db overload'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );
}
