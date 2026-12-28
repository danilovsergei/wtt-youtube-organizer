import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/supabase_management_service.dart';

void main() {
  group('SupabaseManagementService Organization Tests', () {
    late HttpServer server;
    late int port;
    late String mockBaseUrl;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      mockBaseUrl = 'http://127.0.0.1:$port';
      SupabaseManagementService.customApiBase = mockBaseUrl;
    });

    tearDown(() async {
      await server.close(force: true);
      SupabaseManagementService.customApiBase = null;
    });

    test('Uses pre-selected/authorized personal org when user already has an organization', () async {
      String usedOrgId = '';

      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        final path = request.uri.path;

        if (path == '/organizations') {
          if (request.method == 'GET') {
            // User authorized their existing personal organization in OAuth
            request.response.write(jsonEncode([
              {'id': 'org_personal_sdanilov', 'name': 'sdanilov'},
            ]));
          }
        } else if (path == '/projects') {
          if (request.method == 'GET') {
            request.response.write(jsonEncode([]));
          } else if (request.method == 'POST') {
            final body = await utf8.decodeStream(request);
            final data = jsonDecode(body);
            usedOrgId = data['organization_id'];
            request.response.statusCode = 201;
            request.response.write(jsonEncode({
              'id': 'proj_test_ref',
              'name': 'wtt-organizer',
              'status': 'ACTIVE_HEALTHY',
            }));
          }
        } else if (path == '/projects/proj_test_ref' && request.method == 'GET') {
          request.response.write(jsonEncode({
            'status': 'ACTIVE_HEALTHY',
          }));
        } else if (path == '/projects/proj_test_ref/database/query') {
          request.response.write(jsonEncode({'result': []}));
        } else if (path == '/projects/proj_test_ref/api-keys') {
          request.response.write(jsonEncode([
            {'name': 'anon', 'api_key': 'anon_key_test_123'},
          ]));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final result = await SupabaseManagementService.provisionAndSetupProject(
        accessToken: 'dummy_token',
      );

      expect(usedOrgId, 'org_personal_sdanilov');
      expect(result['url'], 'https://proj_test_ref.supabase.co');
      expect(result['anon_key'], 'anon_key_test_123');
    });

    test('Reuses "WTT Organizer" organization when present', () async {
      bool attemptedCreate = false;

      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        final path = request.uri.path;

        if (path == '/organizations') {
          if (request.method == 'GET') {
            request.response.write(jsonEncode([
              {'id': 'org_personal_sdanilov', 'name': 'sdanilov'},
              {'id': 'org_wtt_existing_456', 'name': 'WTT Organizer'},
            ]));
          } else if (request.method == 'POST') {
            attemptedCreate = true;
            request.response.statusCode = 500;
          }
        } else if (path == '/projects') {
          if (request.method == 'GET') {
            request.response.write(jsonEncode([
              {
                'id': 'proj_existing_ref',
                'name': 'wtt-organizer',
                'organization_id': 'org_wtt_existing_456',
                'status': 'ACTIVE_HEALTHY',
              }
            ]));
          }
        } else if (path == '/projects/proj_existing_ref' && request.method == 'GET') {
          request.response.write(jsonEncode({
            'status': 'ACTIVE_HEALTHY',
          }));
        } else if (path == '/projects/proj_existing_ref/database/query') {
          request.response.write(jsonEncode({'result': []}));
        } else if (path == '/projects/proj_existing_ref/api-keys') {
          request.response.write(jsonEncode([
            {'name': 'anon', 'api_key': 'anon_existing_key'},
          ]));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final result = await SupabaseManagementService.provisionAndSetupProject(
        accessToken: 'dummy_token',
      );

      expect(attemptedCreate, isFalse);
      expect(result['url'], 'https://proj_existing_ref.supabase.co');
      expect(result['anon_key'], 'anon_existing_key');
    });
  });

  group('Web OAuth Flow', () {
    late Map<String, String> fakeSessionStorage;
    late String? navigatedUrl;
    late String? replacedUrl;
    late Uri? fakeCurrentUri;
    late String fakeRedirectUri;
    late HttpServer server;
    late String mockBaseUrl;

    setUp(() async {
      fakeSessionStorage = {};
      navigatedUrl = null;
      replacedUrl = null;
      fakeCurrentUri = Uri.parse('https://danilovsergei.github.io/wtt-youtube-organizer/');
      fakeRedirectUri = 'https://danilovsergei.github.io/wtt-youtube-organizer/';

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockBaseUrl = 'http://127.0.0.1:${server.port}';

      SupabaseManagementService.resetWebOAuthTestingHooks();
      SupabaseManagementService.customApiBase = mockBaseUrl;
      SupabaseManagementService.customWebOAuthProvisionUrl =
          '$mockBaseUrl/functions/v1/supabase-oauth-provision';
      SupabaseManagementService.webOAuthStorageOverride = fakeSessionStorage;
      SupabaseManagementService.webCurrentUriGetter = () => fakeCurrentUri;
      SupabaseManagementService.webRedirectUriGetter = () => fakeRedirectUri;
      SupabaseManagementService.webNavigator = (url) => navigatedUrl = url;
      SupabaseManagementService.webUrlReplacer = (url) => replacedUrl = url;
    });

    tearDown(() async {
      await server.close(force: true);
      SupabaseManagementService.customApiBase = null;
      SupabaseManagementService.resetWebOAuthTestingHooks();
    });

    test('startWebOAuthRedirect stores state and redirect_uri and navigates to authorize URL', () {
      SupabaseManagementService.startWebOAuthRedirect();

      expect(navigatedUrl, isNotNull);
      final authUri = Uri.parse(navigatedUrl!);
      expect(authUri.path, '/oauth/authorize');
      expect(authUri.queryParameters['client_id'], SupabaseManagementService.oauthClientId);
      expect(authUri.queryParameters['response_type'], 'code');
      expect(authUri.queryParameters['redirect_uri'], fakeRedirectUri);
      expect(authUri.queryParameters['scope'], 'all');

      final state = authUri.queryParameters['state'];
      expect(state, isNotNull);
      expect(state!.length, greaterThanOrEqualTo(16));

      final storedRaw = fakeSessionStorage['wtt_pending_web_oauth_v1'];
      expect(storedRaw, isNotNull);
      final stored = jsonDecode(storedRaw!) as Map<String, dynamic>;
      expect(stored['state'], state);
      expect(stored['redirect_uri'], fakeRedirectUri);
    });

    test('consumePendingWebOAuthCallback returns null when URL has no code or error', () {
      fakeCurrentUri = Uri.parse('https://danilovsergei.github.io/wtt-youtube-organizer/?view=grid');
      final result = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(result, isNull);
      expect(replacedUrl, isNull);
    });

    test('consumePendingWebOAuthCallback validates state, strips OAuth params, and clears storage', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = jsonEncode({
        'state': 'expected_state_123',
        'redirect_uri': fakeRedirectUri,
      });
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?tab=sync&code=auth_abc&state=expected_state_123',
      );

      final result = SupabaseManagementService.consumePendingWebOAuthCallback();

      expect(result, isNotNull);
      expect(result!.hasCode, isTrue);
      expect(result.hasError, isFalse);
      expect(result.code, 'auth_abc');
      expect(result.redirectUri, fakeRedirectUri);
      expect(fakeSessionStorage.containsKey('wtt_pending_web_oauth_v1'), isFalse);
      expect(replacedUrl, 'https://danilovsergei.github.io/wtt-youtube-organizer/?tab=sync');
    });

    test('consumePendingWebOAuthCallback rejects mismatched or missing state', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = jsonEncode({
        'state': 'expected_state',
        'redirect_uri': fakeRedirectUri,
      });
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?code=auth_abc&state=wrong_state',
      );

      final mismatch = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(mismatch, isNotNull);
      expect(mismatch!.hasError, isTrue);
      expect(mismatch.hasCode, isFalse);
      expect(mismatch.error, contains('state'));
      expect(fakeSessionStorage.containsKey('wtt_pending_web_oauth_v1'), isTrue);
      expect(replacedUrl, 'https://danilovsergei.github.io/wtt-youtube-organizer/');

      fakeSessionStorage.remove('wtt_pending_web_oauth_v1');
      replacedUrl = null;
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?code=auth_abc&state=orphan_state',
      );
      final missing = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(missing, isNotNull);
      expect(missing!.hasError, isTrue);
      expect(missing.hasCode, isFalse);
      expect(replacedUrl, 'https://danilovsergei.github.io/wtt-youtube-organizer/');
    });

    test('consumePendingWebOAuthCallback surfaces OAuth error query parameters and cleans URL', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = jsonEncode({
        'state': 'expected_state',
        'redirect_uri': fakeRedirectUri,
      });
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?error=access_denied&error_description=User+cancelled&state=expected_state',
      );

      final result = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(result, isNotNull);
      expect(result!.hasError, isTrue);
      expect(result.error, contains('User cancelled'));
      expect(fakeSessionStorage.containsKey('wtt_pending_web_oauth_v1'), isFalse);
      expect(replacedUrl, 'https://danilovsergei.github.io/wtt-youtube-organizer/');
    });

    test('completeWebOAuthProvision posts code and redirect_uri and returns project credentials', () async {
      Map<String, dynamic>? receivedBody;
      String? receivedApiKey;
      String? receivedAuth;

      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/functions/v1/supabase-oauth-provision') {
          receivedApiKey = request.headers.value('apikey');
          receivedAuth = request.headers.value('authorization');
          receivedBody = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
          request.response.write(jsonEncode({
            'url': 'https://web_proj.supabase.co',
            'anon_key': 'web_anon_xyz',
            'project_ref': 'web_proj',
          }));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });

      final config = await SupabaseManagementService.completeWebOAuthProvision(
        code: 'oauth_code_99',
        redirectUri: fakeRedirectUri,
      );

      expect(receivedApiKey, isNotEmpty);
      expect(receivedAuth, startsWith('Bearer '));
      expect(receivedBody, {
        'code': 'oauth_code_99',
        'redirect_uri': fakeRedirectUri,
      });
      expect(config, {
        'url': 'https://web_proj.supabase.co',
        'anon_key': 'web_anon_xyz',
        'project_ref': 'web_proj',
      });
    });

    test('completeWebOAuthProvision throws explicit HTTP status and error message on failure', () async {
      server.listen((HttpRequest request) async {
        request.response.statusCode = 504;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'error': 'Your new Supabase database is still starting up.',
        }));
        await request.response.close();
      });

      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'oauth_code_slow',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            allOf(contains('504'), contains('still starting up')),
          ),
        ),
      );
    });

    test('unsolicited error callback without matching state does not echo attacker text or clear active session', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = jsonEncode({
        'state': 'legit_state',
        'redirect_uri': fakeRedirectUri,
      });
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?error=access_denied&error_description=Injected+Text&state=wrong_state',
      );

      final result = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(result, isNotNull);
      expect(result!.hasError, isTrue);
      expect(result.error, isNot(contains('Injected Text')));
      expect(result.error, contains('state mismatch'));
      expect(fakeSessionStorage.containsKey('wtt_pending_web_oauth_v1'), isTrue);
    });

    test('corrupt pending OAuth JSON clears storage and returns generic error', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = '{corrupt';
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?code=abc&state=any',
      );

      final result = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(result, isNotNull);
      expect(result!.hasError, isTrue);
      expect(fakeSessionStorage.containsKey('wtt_pending_web_oauth_v1'), isFalse);
    });

    test('URL stripping preserves repeated query params and fragment', () {
      fakeSessionStorage['wtt_pending_web_oauth_v1'] = jsonEncode({
        'state': 'ok_state',
        'redirect_uri': fakeRedirectUri,
      });
      fakeCurrentUri = Uri.parse(
        'https://danilovsergei.github.io/wtt-youtube-organizer/?tag=a&tag=b&code=auth_1&state=ok_state#section',
      );

      final result = SupabaseManagementService.consumePendingWebOAuthCallback();
      expect(result?.hasCode, isTrue);
      expect(replacedUrl, 'https://danilovsergei.github.io/wtt-youtube-organizer/?tag=a&tag=b#section');
    });

    test('completeWebOAuthProvision rejects HTTP 200 non-JSON or non-Map body', () async {
      int call = 0;
      server.listen((HttpRequest request) async {
        call++;
        request.response.statusCode = 200;
        request.response.headers.contentType = ContentType.json;
        request.response.write(call == 1 ? '<html>ok</html>' : '["not-an-object"]');
        await request.response.close();
      });

      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'c1',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('invalid JSON'))),
      );
      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'c2',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('invalid JSON'))),
      );
    });

    test('startWebOAuthRedirect throws without navigating when session storage is unavailable', () {
      SupabaseManagementService.webOAuthStorageOverride = null;
      expect(
        SupabaseManagementService.startWebOAuthRedirect,
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            contains('session storage is unavailable'),
          ),
        ),
      );
      expect(navigatedUrl, isNull);
    });

    test('completeWebOAuthProvision auto-polls 202 responses with resume_token until 200', () async {
      SupabaseManagementService.webOAuthPollInterval = Duration.zero;
      final bodies = <Map<String, dynamic>>[];
      final progressSteps = <String>[];
      int callCount = 0;

      server.listen((HttpRequest request) async {
        callCount++;
        final body = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
        bodies.add(body);
        request.response.headers.contentType = ContentType.json;
        if (callCount < 3) {
          request.response.statusCode = 202;
          request.response.write(jsonEncode({
            'status': 'provisioning',
            'project_ref': 'proj_poll_1',
            'resume_token': 'sealed_tok_$callCount',
          }));
        } else {
          request.response.statusCode = 200;
          request.response.write(jsonEncode({
            'url': 'https://proj_poll_1.supabase.co',
            'anon_key': 'anon_poll_ok',
            'project_ref': 'proj_poll_1',
          }));
        }
        await request.response.close();
      });

      final config = await SupabaseManagementService.completeWebOAuthProvision(
        code: 'initial_code',
        redirectUri: fakeRedirectUri,
        onProgress: progressSteps.add,
      );

      expect(callCount, 3);
      expect(bodies[0], {'code': 'initial_code', 'redirect_uri': fakeRedirectUri});
      expect(bodies[1], {'resume_token': 'sealed_tok_1'});
      expect(bodies[2], {'resume_token': 'sealed_tok_2'});
      expect(progressSteps.any((s) => s.contains('Creating your personal Supabase database')), isTrue);
      expect(config, {
        'url': 'https://proj_poll_1.supabase.co',
        'anon_key': 'anon_poll_ok',
        'project_ref': 'proj_poll_1',
      });
    });

    test('completeWebOAuthProvision stops polling when cancelled or maxWait exceeded', () async {
      SupabaseManagementService.webOAuthPollInterval = Duration.zero;
      int calls = 0;
      server.listen((HttpRequest request) async {
        calls++;
        await request.drain<void>();
        request.response.statusCode = 202;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'status': 'provisioning',
          'resume_token': 'sealed_keep_going',
        }));
        await request.response.close();
      });

      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'cancel_code',
          redirectUri: fakeRedirectUri,
          isCancelled: () => true,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('cancelled'))),
      );
      expect(calls, 1);

      SupabaseManagementService.webOAuthMaxWait = Duration.zero;
      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'timeout_code',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(isA<Exception>().having((e) => e.toString(), 'msg', contains('already created'))),
      );
    });

    test('completeWebOAuthProvision rejects whitespace/missing resume_token and surfaces 202 -> 401', () async {
      SupabaseManagementService.webOAuthPollInterval = Duration.zero;
      int call = 0;
      server.listen((HttpRequest request) async {
        call++;
        await request.drain<void>();
        request.response.headers.contentType = ContentType.json;
        if (call == 1) {
          request.response.statusCode = 202;
          request.response.write(jsonEncode({'status': 'provisioning', 'resume_token': '   '}));
        } else if (call == 2) {
          request.response.statusCode = 202;
          request.response.write(jsonEncode({'status': 'provisioning', 'resume_token': 'valid_tok'}));
        } else {
          request.response.statusCode = 401;
          request.response.write(jsonEncode({'error': 'Token revoked'}));
        }
        await request.response.close();
      });

      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'ws_code',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(
          isA<Exception>().having((e) => e.toString(), 'msg', contains('incomplete provisioning state')),
        ),
      );
      await expectLater(
        SupabaseManagementService.completeWebOAuthProvision(
          code: 'revoked_code',
          redirectUri: fakeRedirectUri,
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'msg',
            allOf(contains('401'), contains('Token revoked')),
          ),
        ),
      );
    });
  });

  group('Native OAuth Code Capture & Edge Function Unification', () {
    test('getOAuthAuthorizationUrl includes client_id, localhost:45821 callback, and optional CSRF state', () {
      final withoutState = Uri.parse(
        SupabaseManagementService.getOAuthAuthorizationUrl(),
      );
      expect(
        withoutState.queryParameters['client_id'],
        SupabaseManagementService.oauthClientId,
      );
      expect(
        withoutState.queryParameters['redirect_uri'],
        SupabaseManagementService.nativeOAuthRedirectUri,
      );
      expect(withoutState.queryParameters.containsKey('state'), isFalse);

      final state = SupabaseManagementService.generateOAuthState();
      final withState = Uri.parse(
        SupabaseManagementService.getOAuthAuthorizationUrl(state: state),
      );
      expect(withState.queryParameters['state'], state);
    });

    test('captureNativeOAuthCode rejects mismatched state with 400, accepts matching state code, and frees port', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close(force: true);

      final state = SupabaseManagementService.generateOAuthState();
      final codeFuture = SupabaseManagementService.captureNativeOAuthCode(
        autoLaunchBrowser: false,
        expectedState: state,
        port: port,
      );

      final client = HttpClient();
      try {
        final badReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/callback?code=evil&state=wrong'),
        );
        final badResp = await badReq.close();
        await badResp.drain<void>();
        expect(badResp.statusCode, HttpStatus.badRequest);

        final okReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:$port/callback?code=native_123&state=$state'),
        );
        final okResp = await okReq.close();
        await okResp.drain<void>();
        expect(okResp.statusCode, HttpStatus.ok);
      } finally {
        client.close(force: true);
      }

      expect(await codeFuture, 'native_123');

      final rebound = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      await rebound.close(force: true);
    });

    test('captureNativeOAuthCode closes loopback server immediately when cancelled', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close(force: true);

      final cancelCompleter = Completer<void>();
      final codeFuture = SupabaseManagementService.captureNativeOAuthCode(
        autoLaunchBrowser: false,
        expectedState: 'cancel_state',
        port: port,
        cancelFuture: cancelCompleter.future,
      );

      // Give the loopback bind a brief turn to start listening before cancelling.
      await Future<void>.delayed(Duration.zero);
      cancelCompleter.complete();

      await expectLater(
        codeFuture,
        throwsA(
          isA<Exception>().having((e) => e.toString(), 'msg', contains('cancelled')),
        ),
      );

      final rebound = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      await rebound.close(force: true);
    });

    test('native localhost:45821 callback code provisions via Edge Function', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final mockBaseUrl = 'http://127.0.0.1:${server.port}';
      SupabaseManagementService.customWebOAuthProvisionUrl =
          '$mockBaseUrl/functions/v1/supabase-oauth-provision';
      addTearDown(() async {
        SupabaseManagementService.resetWebOAuthTestingHooks();
        await server.close(force: true);
      });

      Map<String, dynamic>? receivedBody;
      server.listen((HttpRequest request) async {
        receivedBody = jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'url': 'https://native_proj.supabase.co',
          'anon_key': 'native_anon_key',
          'project_ref': 'native_proj',
        }));
        await request.response.close();
      });

      final config = await SupabaseManagementService.completeWebOAuthProvision(
        code: 'native_code_456',
        redirectUri: SupabaseManagementService.nativeOAuthRedirectUri,
      );

      expect(receivedBody, {
        'code': 'native_code_456',
        'redirect_uri': 'http://localhost:45821/callback',
      });
      expect(config, {
        'url': 'https://native_proj.supabase.co',
        'anon_key': 'native_anon_key',
        'project_ref': 'native_proj',
      });
    });

    test('parseNativeOAuthCallback strictly matches localhost:45821/callback and rejects state mismatch or errors', () {
      expect(
        SupabaseManagementService.parseNativeOAuthCallback(
          'https://api.supabase.com/v1/oauth/authorize',
          expectedState: 'st_1',
        ),
        isNull,
      );
      expect(
        SupabaseManagementService.parseNativeOAuthCallback(
          'http://localhost.evil.com:45821/callback?code=x&state=st_1',
          expectedState: 'st_1',
        ),
        isNull,
      );
      expect(
        SupabaseManagementService.parseNativeOAuthCallback(
          'http://localhost:9999/callback?code=x&state=st_1',
          expectedState: 'st_1',
        ),
        isNull,
      );

      final valid = SupabaseManagementService.parseNativeOAuthCallback(
        'http://localhost:45821/callback?code=abc_123&state=st_1',
        expectedState: 'st_1',
      );
      expect(valid, isNotNull);
      expect(valid!.hasCode, isTrue);
      expect(valid.hasError, isFalse);
      expect(valid.code, 'abc_123');
      expect(valid.redirectUri, 'http://localhost:45821/callback');

      final mismatch = SupabaseManagementService.parseNativeOAuthCallback(
        'http://localhost:45821/callback?code=evil&state=wrong',
        expectedState: 'st_1',
      );
      expect(mismatch, isNotNull);
      expect(mismatch!.hasError, isTrue);
      expect(mismatch.hasCode, isFalse);
      expect(mismatch.error, contains('state mismatch'));

      final errorCb = SupabaseManagementService.parseNativeOAuthCallback(
        'http://localhost:45821/callback?error=access_denied&error_description=User+denied&state=st_1',
        expectedState: 'st_1',
      );
      expect(errorCb, isNotNull);
      expect(errorCb!.hasError, isTrue);
      expect(errorCb.error, contains('User denied'));

      final missingCode = SupabaseManagementService.parseNativeOAuthCallback(
        'http://localhost:45821/callback?state=st_1',
        expectedState: 'st_1',
      );
      expect(missingCode, isNotNull);
      expect(missingCode!.hasError, isTrue);

      final missingState = SupabaseManagementService.parseNativeOAuthCallback(
        'http://localhost:45821/callback?code=x',
        expectedState: 'st_1',
      );
      expect(missingState, isNotNull);
      expect(missingState!.hasError, isTrue);
    });

    test('captureNativeOAuthCode rejects valid-state OAuth error callback with 400 and escapes HTML', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close(force: true);

      final state = SupabaseManagementService.generateOAuthState();
      final codeFuture = SupabaseManagementService.captureNativeOAuthCode(
        autoLaunchBrowser: false,
        expectedState: state,
        port: port,
      );

      final client = HttpClient();
      String responseBody = '';
      int statusCode = 0;
      try {
        final req = await client.getUrl(
          Uri.parse(
            'http://127.0.0.1:$port/callback?error=access_denied&error_description=%3Cscript%3E&state=$state',
          ),
        );
        final resp = await req.close();
        statusCode = resp.statusCode;
        responseBody = await utf8.decodeStream(resp);
      } finally {
        client.close(force: true);
      }

      expect(statusCode, HttpStatus.badRequest);
      expect(responseBody, contains('&lt;script&gt;'));
      expect(responseBody, isNot(contains('<script>')));
      await expectLater(
        codeFuture,
        throwsA(
          isA<Exception>().having((e) => e.toString(), 'msg', contains('<script>')),
        ),
      );
    });

    test('captureNativeOAuthCode handles pre-cancelled future without unhandled zone error and frees port', () async {
      final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close(force: true);

      await expectLater(
        SupabaseManagementService.captureNativeOAuthCode(
          autoLaunchBrowser: true,
          expectedState: 'pre_cancelled',
          port: port,
          cancelFuture: Future<void>.value(),
        ),
        throwsA(
          isA<Exception>().having((e) => e.toString(), 'msg', contains('cancelled')),
        ),
      );

      final rebound = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      await rebound.close(force: true);
    });
  });
}
