import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/services/supabase_management_service.dart';
import 'package:flutter_app/services/user_database_sync_service.dart';
import 'package:flutter_app/widgets/cloud_sync_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CloudSyncScreen Web OAuth UI', () {
    late HttpServer mockServer;
    late String mockBaseUrl;
    late Map<String, String> fakeLocalStorage;
    late Map<String, String> fakeSessionStorage;
    late String? navigatedUrl;

    setUp(() async {
      fakeLocalStorage = {};
      fakeSessionStorage = {};
      navigatedUrl = null;

      mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockBaseUrl = 'http://127.0.0.1:${mockServer.port}';

      SettingsService.instance.customSettingsPath = null;
      SettingsService.instance.webStorageOverride = fakeLocalStorage;

      SupabaseManagementService.resetWebOAuthTestingHooks();
      SupabaseManagementService.isWebRuntime = () => true;
      SupabaseManagementService.customApiBase = mockBaseUrl;
      SupabaseManagementService.customWebOAuthProvisionUrl =
          '$mockBaseUrl/functions/v1/supabase-oauth-provision';
      SupabaseManagementService.webOAuthStorageOverride = fakeSessionStorage;
      SupabaseManagementService.webRedirectUriGetter = () =>
          'https://danilovsergei.github.io/wtt-youtube-organizer/';
      SupabaseManagementService.webNavigator = (url) => navigatedUrl = url;

      UserDatabaseSyncService.instance.customCentralKeepaliveUrl =
          '$mockBaseUrl/rest/v1/rpc/register_sync_keepalive';
      await UserDatabaseSyncService.instance.disconnect();
    });

    tearDown(() async {
      await UserDatabaseSyncService.instance.disconnect();
      UserDatabaseSyncService.instance.customCentralKeepaliveUrl = null;
      SupabaseManagementService.customApiBase = null;
      SupabaseManagementService.resetWebOAuthTestingHooks();
      SettingsService.instance.webStorageOverride = null;
      SettingsService.instance.customSettingsPath = null;
      await mockServer.close(force: true);
    });

    Widget buildScreen({WebOAuthCallbackResult? initialResult}) {
      return MaterialApp(
        theme: ThemeData.dark(),
        home: CloudSyncScreen(initialWebOAuthResult: initialResult),
      );
    }

    testWidgets(
      'places 1-Click SSO above pairing card, hides Copy Link/PAT, toggles key visibility, and allows Cancel',
      (tester) async {
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();

        final ssoFinder = find.text('1-Click Sign in with Supabase (SSO)');
        final pairingFinder = find.text('Already using WTT on Phone or PC?');
        expect(ssoFinder, findsOneWidget);
        expect(pairingFinder, findsOneWidget);
        expect(
          tester.getTopLeft(ssoFinder).dy,
          lessThan(tester.getTopLeft(pairingFinder).dy),
        );
        expect(find.text('Copy Link'), findsNothing);
        expect(find.text('Link from Phone or PC (Auto-Setup)'), findsOneWidget);

        final altButton = find.text(
          'Alternative: Connect with Project URL & Anon Key',
        );
        await tester.ensureVisible(altButton);
        await tester.tap(altButton);
        await tester.pumpAndSettle();

        expect(find.text('Hide Project URL & Key Setup'), findsOneWidget);
        expect(find.text('Personal Access Token'), findsNothing);
        expect(find.text('Existing Project URL & Anon Key'), findsOneWidget);

        final toggleKeyButton = find.byTooltip('Show anon key');
        expect(toggleKeyButton, findsOneWidget);
        await tester.ensureVisible(toggleKeyButton);
        await tester.tap(toggleKeyButton);
        await tester.pump();
        expect(find.byTooltip('Hide anon key'), findsOneWidget);

        final signInButton = find.text('Sign in with Supabase');
        await tester.ensureVisible(signInButton);
        await tester.tap(signInButton);
        await tester.pump();

        expect(navigatedUrl, isNotNull);
        expect(navigatedUrl, contains('/oauth/authorize'));
        expect(
          find.textContaining('local authorization listener'),
          findsNothing,
        );
        expect(find.text('Cancel'), findsOneWidget);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Sign in with Supabase'), findsOneWidget);
      },
    );

    testWidgets(
      'automatically completes Web OAuth provisioning from initialWebOAuthResult',
      (tester) async {
        bool provisionCalled = false;

        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);

        await tester.runAsync(() async {
          final provisionDone = Completer<void>();
          final syncDone = Completer<void>();

          void syncListener() {
            if (UserDatabaseSyncService.instance.isConnected &&
                UserDatabaseSyncService.instance.lastSyncTime != null &&
                !syncDone.isCompleted) {
              syncDone.complete();
            }
          }

          UserDatabaseSyncService.instance.addListener(syncListener);
          addTearDown(
            () => UserDatabaseSyncService.instance.removeListener(syncListener),
          );

          mockServer.listen((HttpRequest request) async {
            await request.drain<void>();
            request.response.headers.contentType = ContentType.json;
            if (request.uri.path == '/functions/v1/supabase-oauth-provision') {
              provisionCalled = true;
              request.response.write(
                jsonEncode({
                  'url': mockBaseUrl,
                  'anon_key': 'mock_web_anon_key',
                  'project_ref': 'web_test_ref',
                }),
              );
              await request.response.close();
              if (!provisionDone.isCompleted) {
                provisionDone.complete();
              }
              return;
            }
            if (request.uri.path == '/rest/v1/rpc/register_sync_keepalive') {
              request.response.write(jsonEncode({'ok': true}));
            } else {
              request.response.write(jsonEncode([]));
            }
            await request.response.close();
          });

          await tester.pumpWidget(
            buildScreen(
              initialResult: const WebOAuthCallbackResult(
                code: 'oauth_code_web',
                redirectUri:
                    'https://danilovsergei.github.io/wtt-youtube-organizer/',
              ),
            ),
          );
          await tester.pump();
          await Future.wait([
            provisionDone.future,
            syncDone.future,
          ]).timeout(const Duration(seconds: 5));
        });
        await tester.pumpAndSettle();

        expect(provisionCalled, isTrue);
        expect(UserDatabaseSyncService.instance.isConnected, isTrue);
        expect(UserDatabaseSyncService.instance.projectRef, 'web_test_ref');
        expect(find.text('Connected to Personal Supabase'), findsOneWidget);
        expect(
          fakeLocalStorage['wtt_settings_v1'],
          contains('mock_web_anon_key'),
        );
      },
    );

    testWidgets(
      'displays dismissible error banner immediately on OAuth error and strips Exception prefix',
      (tester) async {
        await tester.pumpWidget(
          buildScreen(
            initialResult: const WebOAuthCallbackResult(
              error: 'Supabase sign-in failed: access_denied',
            ),
          ),
        );
        await tester.pump();
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        expect(
          find.text('Supabase sign-in failed: access_denied'),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.tap(find.byTooltip('Dismiss error'));
        await tester.pumpAndSettle();
        expect(
          find.text('Supabase sign-in failed: access_denied'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'seamlessly completes 202 -> 200 Web OAuth polling without timing out',
      (tester) async {
        SupabaseManagementService.webOAuthPollInterval = Duration.zero;
        int provisionCalls = 0;

        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);

        await tester.runAsync(() async {
          final syncDone = Completer<void>();

          void syncListener() {
            if (UserDatabaseSyncService.instance.isConnected &&
                UserDatabaseSyncService.instance.lastSyncTime != null &&
                !syncDone.isCompleted) {
              syncDone.complete();
            }
          }

          UserDatabaseSyncService.instance.addListener(syncListener);
          addTearDown(
            () => UserDatabaseSyncService.instance.removeListener(syncListener),
          );

          mockServer.listen((HttpRequest request) async {
            await request.drain<void>();
            request.response.headers.contentType = ContentType.json;
            if (request.uri.path == '/functions/v1/supabase-oauth-provision') {
              provisionCalls++;
              if (provisionCalls == 1) {
                request.response.statusCode = 202;
                request.response.write(
                  jsonEncode({
                    'status': 'provisioning',
                    'project_ref': 'web_poll_ref',
                    'resume_token': 'sealed_widget_tok',
                  }),
                );
              } else {
                request.response.statusCode = 200;
                request.response.write(
                  jsonEncode({
                    'url': mockBaseUrl,
                    'anon_key': 'mock_poll_anon_key',
                    'project_ref': 'web_poll_ref',
                  }),
                );
              }
            } else if (request.uri.path ==
                '/rest/v1/rpc/register_sync_keepalive') {
              request.response.write(jsonEncode({'ok': true}));
            } else {
              request.response.write(jsonEncode([]));
            }
            await request.response.close();
          });

          await tester.pumpWidget(
            buildScreen(
              initialResult: const WebOAuthCallbackResult(
                code: 'oauth_code_poll',
                redirectUri:
                    'https://danilovsergei.github.io/wtt-youtube-organizer/',
              ),
            ),
          );
          await tester.pump();
          await syncDone.future.timeout(const Duration(seconds: 5));
        });
        await tester.pumpAndSettle();

        expect(provisionCalls, 2);
        expect(UserDatabaseSyncService.instance.isConnected, isTrue);
        expect(UserDatabaseSyncService.instance.projectRef, 'web_poll_ref');
        expect(find.text('Connected to Personal Supabase'), findsOneWidget);
      },
    );
  });
}
