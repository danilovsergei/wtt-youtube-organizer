import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../data/prod_database.dart';
import 'log_service.dart';
import 'web_oauth_bridge.dart';
import 'web_storage.dart';

class WebOAuthCallbackResult {
  final String? code;
  final String? redirectUri;
  final String? error;

  const WebOAuthCallbackResult({
    this.code,
    this.redirectUri,
    this.error,
  });

  bool get hasCode => code != null && code!.isNotEmpty;
  bool get hasError => error != null && error!.isNotEmpty;
}

class SupabaseManagementService {
  static const String _pendingWebOAuthKey = 'wtt_pending_web_oauth_v1';

  @visibleForTesting
  static String? customApiBase;

  @visibleForTesting
  static String? customWebOAuthProvisionUrl;

  @visibleForTesting
  static Uri? Function()? webCurrentUriGetter;

  @visibleForTesting
  static String Function()? webRedirectUriGetter;

  @visibleForTesting
  static void Function(String url)? webNavigator;

  @visibleForTesting
  static void Function(String url)? webUrlReplacer;

  @visibleForTesting
  static Map<String, String>? webOAuthStorageOverride;

  @visibleForTesting
  static Duration webOAuthPollInterval = const Duration(seconds: 5);

  @visibleForTesting
  static Duration webOAuthMaxWait = const Duration(minutes: 6);

  static bool Function() isWebRuntime = () => kIsWeb;

  @visibleForTesting
  static void resetWebOAuthTestingHooks() {
    customWebOAuthProvisionUrl = null;
    webCurrentUriGetter = null;
    webRedirectUriGetter = null;
    webNavigator = null;
    webUrlReplacer = null;
    webOAuthStorageOverride = null;
    webOAuthPollInterval = const Duration(seconds: 5);
    webOAuthMaxWait = const Duration(minutes: 6);
    isWebRuntime = () => kIsWeb;
  }

  static String get apiBase => customApiBase ?? 'https://api.supabase.com/v1';

  static String get webOAuthProvisionUrl =>
      customWebOAuthProvisionUrl ??
      '${ProdDatabaseService.supabaseUrl}/functions/v1/supabase-oauth-provision';

  static const int nativeOAuthCallbackPort = 45821;
  static const String nativeOAuthRedirectUri =
      'http://localhost:$nativeOAuthCallbackPort/callback';

  static String generateOAuthState() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static String? _readPendingWebOAuth() {
    if (webOAuthStorageOverride != null) {
      return webOAuthStorageOverride![_pendingWebOAuthKey];
    }
    return readSessionStorage(_pendingWebOAuthKey);
  }

  static bool _writePendingWebOAuth(String value) {
    if (webOAuthStorageOverride != null) {
      webOAuthStorageOverride![_pendingWebOAuthKey] = value;
      return true;
    }
    return writeSessionStorage(_pendingWebOAuthKey, value);
  }

  static void _clearPendingWebOAuth() {
    if (webOAuthStorageOverride != null) {
      webOAuthStorageOverride!.remove(_pendingWebOAuthKey);
      return;
    }
    removeSessionStorage(_pendingWebOAuthKey);
  }

  static String buildWebOAuthAuthorizeUrl({
    required String redirectUri,
    required String state,
  }) => getOAuthAuthorizationUrl(state: state, redirectUri: redirectUri);

  static void startWebOAuthRedirect() {
    final redirectUri = (webRedirectUriGetter ?? getWebOAuthRedirectUri)();
    if (redirectUri.isEmpty) {
      throw Exception('Could not determine browser redirect URI for Supabase sign-in.');
    }
    final state = generateOAuthState();
    final stored = _writePendingWebOAuth(jsonEncode({
      'state': state,
      'redirect_uri': redirectUri,
    }));
    if (!stored) {
      throw Exception(
        'Browser session storage is unavailable (private mode or blocked storage). Use "Link from Phone or PC" or "Project URL & Anon Key" instead.',
      );
    }
    final authUrl = buildWebOAuthAuthorizeUrl(
      redirectUri: redirectUri,
      state: state,
    );
    LogService.instance.log('[OAUTH] Redirecting browser for Web SSO...');
    (webNavigator ?? navigateWebToUrl)(authUrl);
  }

  static WebOAuthCallbackResult? consumePendingWebOAuthCallback() {
    final currentUri = (webCurrentUriGetter ?? getWebCurrentUri)();
    if (currentUri == null) return null;

    final queryAll = currentUri.queryParametersAll;
    final code = queryAll['code']?.firstOrNull;
    final error = queryAll['error']?.firstOrNull;
    final errorDesc = queryAll['error_description']?.firstOrNull;
    if ((code == null || code.isEmpty) && (error == null || error.isEmpty)) {
      return null;
    }

    final returnedState = queryAll['state']?.firstOrNull;
    final cleanedParams = Map<String, List<String>>.from(queryAll)
      ..remove('code')
      ..remove('state')
      ..remove('error')
      ..remove('error_description');
    final cleanedUri = Uri(
      scheme: currentUri.scheme,
      userInfo: currentUri.userInfo,
      host: currentUri.host,
      port: currentUri.hasPort ? currentUri.port : null,
      path: currentUri.path,
      queryParameters: cleanedParams.isEmpty ? null : cleanedParams,
      fragment: currentUri.hasFragment ? currentUri.fragment : null,
    );
    (webUrlReplacer ?? replaceWebUrl)(cleanedUri.toString());

    final pendingRaw = _readPendingWebOAuth();
    if (pendingRaw == null || pendingRaw.isEmpty) {
      return const WebOAuthCallbackResult(
        error: 'Supabase sign-in session expired or missing OAuth state. Please try again.',
      );
    }

    Map<String, dynamic> pending;
    try {
      final decoded = jsonDecode(pendingRaw);
      if (decoded is! Map<String, dynamic>) {
        _clearPendingWebOAuth();
        return const WebOAuthCallbackResult(
          error: 'Supabase sign-in session data was invalid. Please try again.',
        );
      }
      pending = decoded;
    } catch (_) {
      _clearPendingWebOAuth();
      return const WebOAuthCallbackResult(
        error: 'Supabase sign-in session data was invalid. Please try again.',
      );
    }

    final expectedState = pending['state'];
    final redirectUri = pending['redirect_uri'];
    if (expectedState is! String ||
        expectedState.isEmpty ||
        returnedState != expectedState ||
        redirectUri is! String ||
        redirectUri.isEmpty) {
      // Do not clear active pending session on mismatched/unsolicited callback.
      return const WebOAuthCallbackResult(
        error: 'Supabase sign-in state mismatch detected. Please try again.',
      );
    }

    _clearPendingWebOAuth();

    if (error != null && error.isNotEmpty) {
      final message = (errorDesc != null && errorDesc.trim().isNotEmpty)
          ? errorDesc.trim()
          : error;
      return WebOAuthCallbackResult(error: 'Supabase sign-in failed: $message');
    }

    return WebOAuthCallbackResult(code: code, redirectUri: redirectUri);
  }

  static String _formatElapsed(Duration elapsed) {
    final totalSeconds = elapsed.inSeconds;
    if (totalSeconds < 60) {
      return '${totalSeconds}s';
    }
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return seconds == 0 ? '${minutes}m' : '${minutes}m ${seconds}s';
  }

  static Future<Map<String, String>> completeWebOAuthProvision({
    required String code,
    required String redirectUri,
    void Function(String step)? onProgress,
    bool Function()? isCancelled,
  }) async {
    onProgress?.call('Setting up your personal Supabase database...');
    LogService.instance.log('[OAUTH] Calling OAuth provision endpoint...');

    final headers = {
      'apikey': ProdDatabaseService.supabasePublishableKey,
      'Authorization': 'Bearer ${ProdDatabaseService.supabasePublishableKey}',
      'Content-Type': 'application/json',
    };
    final endpoint = Uri.parse(webOAuthProvisionUrl);
    final stopwatch = Stopwatch()..start();

    var resp = await http
        .post(
          endpoint,
          headers: headers,
          body: jsonEncode({
            'code': code,
            'redirect_uri': redirectUri,
          }),
        )
        .timeout(const Duration(seconds: 45));

    while (resp.statusCode == 202) {
      if (isCancelled?.call() == true) {
        throw Exception('Supabase sign-in cancelled.');
      }

      final Map<String, dynamic> pendingData;
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is! Map<String, dynamic>) {
          throw Exception('Supabase setup returned invalid provisioning response.');
        }
        pendingData = decoded;
      } on FormatException {
        throw Exception('Supabase setup returned invalid provisioning response.');
      }

      final resumeToken = pendingData['resume_token'];
      if (resumeToken is! String || resumeToken.trim().isEmpty) {
        throw Exception('Supabase setup returned incomplete provisioning state.');
      }

      if (stopwatch.elapsed >= webOAuthMaxWait) {
        final waitLabel = webOAuthMaxWait.inMinutes >= 1
            ? '${webOAuthMaxWait.inMinutes} minutes'
            : '${webOAuthMaxWait.inSeconds} seconds';
        throw Exception(
          'Supabase database setup took longer than $waitLabel. '
          'Click Sign in with Supabase again — your project is already created and will connect immediately.',
        );
      }

      onProgress?.call(
        'Creating your personal Supabase database... (${_formatElapsed(stopwatch.elapsed)})',
      );
      await Future<void>.delayed(webOAuthPollInterval);

      if (isCancelled?.call() == true) {
        throw Exception('Supabase sign-in cancelled.');
      }

      resp = await http
          .post(
            endpoint,
            headers: headers,
            body: jsonEncode({'resume_token': resumeToken}),
          )
          .timeout(const Duration(seconds: 45));
    }

    if (resp.statusCode != 200) {
      String detail = resp.body.trim();
      try {
        final decoded = jsonDecode(detail);
        if (decoded is Map && decoded['error'] != null) {
          detail = decoded['error'].toString();
        }
      } catch (_) {
        // Keep plain-text error body.
      }
      if (detail.isEmpty) {
        detail = 'Unexpected server response';
      } else if (detail.length > 300) {
        detail = '${detail.substring(0, 300)}...';
      }
      throw Exception('Supabase setup failed (HTTP ${resp.statusCode}): $detail');
    }

    final Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) {
        throw Exception('Supabase setup returned invalid JSON response.');
      }
      data = decoded;
    } on FormatException {
      throw Exception('Supabase setup returned invalid JSON response.');
    }
    final url = data['url'];
    final anonKey = data['anon_key'];
    final projectRef = data['project_ref'];
    if (url is! String || url.isEmpty || anonKey is! String || anonKey.isEmpty) {
      throw Exception('Supabase setup returned incomplete credentials.');
    }

    LogService.instance.log('[OAUTH] Supabase project ready: $url');
    return {
      'url': url,
      'anon_key': anonKey,
      if (projectRef is String && projectRef.isNotEmpty) 'project_ref': projectRef,
    };
  }

  static const String oauthClientId = String.fromEnvironment(
    'SUPABASE_OAUTH_CLIENT_ID',
    defaultValue: 'a4db211c-460f-4b7a-916b-73ee522da633',
  );

  static String generateDbPassword() {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#%^*';
    final random = Random.secure();
    return List.generate(20, (index) => chars[random.nextInt(chars.length)]).join();
  }

  /// Returns the complete Supabase OAuth authorization URL for manual or private browser use.
  static String getOAuthAuthorizationUrl({
    String? state,
    String redirectUri = nativeOAuthRedirectUri,
  }) {
    return Uri.parse('$apiBase/oauth/authorize').replace(
      queryParameters: {
        'client_id': oauthClientId,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'scope': 'all',
        if (state != null && state.isNotEmpty) 'state': state,
      },
    ).toString();
  }

  /// Parses a native OAuth callback URL strictly matching
  /// `http://localhost:<port>/callback`. Returns `null` for non-callback URLs.
  static WebOAuthCallbackResult? parseNativeOAuthCallback(
    String url, {
    String? expectedState,
    int port = nativeOAuthCallbackPort,
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.host != 'localhost' ||
        uri.port != port ||
        uri.path != '/callback') {
      return null;
    }

    if (expectedState != null &&
        expectedState.isNotEmpty &&
        uri.queryParameters['state'] != expectedState) {
      return const WebOAuthCallbackResult(
        error: 'Supabase sign-in state mismatch detected. Please try again.',
      );
    }

    final error = uri.queryParameters['error'];
    final errorDesc = uri.queryParameters['error_description'];
    if (error != null && error.isNotEmpty) {
      final message = (errorDesc != null && errorDesc.trim().isNotEmpty)
          ? errorDesc.trim()
          : error;
      return WebOAuthCallbackResult(error: 'Supabase sign-in failed: $message');
    }

    final code = uri.queryParameters['code'];
    if (code != null && code.isNotEmpty) {
      return WebOAuthCallbackResult(
        code: code,
        redirectUri: 'http://localhost:$port/callback',
      );
    }

    return const WebOAuthCallbackResult(
      error: 'Supabase sign-in callback did not include an authorization code.',
    );
  }

  /// Launches the system browser to the Supabase SSO OAuth page and captures the
  /// authorization code via a temporary loopback listener (token exchange happens
  /// server-side in the Edge Function).
  static Future<String> captureNativeOAuthCode({
    void Function(String step)? onProgress,
    bool autoLaunchBrowser = true,
    String? expectedState,
    int port = nativeOAuthCallbackPort,
    Future<void>? cancelFuture,
  }) async {
    final redirectUri = 'http://localhost:$port/callback';

    onProgress?.call('Starting local authentication listener...');
    LogService.instance.log('[OAUTH] Binding loopback listener on port $port...');

    final codeCompleter = Completer<String>();
    // Attach an ignore handler immediately so cancel/error before await
    // never triggers an unhandled zone error while still throwing on await.
    codeCompleter.future.ignore();
    if (cancelFuture != null) {
      unawaited(
        cancelFuture.then(
          (_) {
            if (!codeCompleter.isCompleted) {
              codeCompleter.completeError(
                Exception('Supabase sign-in cancelled.'),
              );
            }
          },
          onError: (Object _) {
            if (!codeCompleter.isCompleted) {
              codeCompleter.completeError(
                Exception('Supabase sign-in cancelled.'),
              );
            }
          },
        ),
      );
    }

    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } catch (e) {
      throw Exception('Could not start local authorization listener on port $port: $e');
    }

    try {
      final authUri = Uri.parse(
        getOAuthAuthorizationUrl(state: expectedState, redirectUri: redirectUri),
      );

      server.listen((HttpRequest request) async {
        if (request.uri.path == '/callback') {
          final returnedState = request.uri.queryParameters['state'];
          if (expectedState != null &&
              expectedState.isNotEmpty &&
              returnedState != expectedState) {
            request.response.statusCode = HttpStatus.badRequest;
            request.response.headers.contentType = ContentType.html;
            request.response.write(
              '<html><body><h3>State mismatch. Please retry from WTT Organizer.</h3></body></html>',
            );
            await request.response.close();
            return;
          }

          final code = request.uri.queryParameters['code'];
          final error = request.uri.queryParameters['error'];
          final errorDesc = request.uri.queryParameters['error_description'];

          request.response.headers.contentType = ContentType.html;
          if (code != null && code.isNotEmpty) {
            request.response.write('''
            <!DOCTYPE html>
            <html>
            <head><meta charset="utf-8"><title>Supabase Connected</title></head>
            <body style="background:#0F172A;color:white;font-family:system-ui,-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:90vh;margin:0;">
              <div style="background:#1E293B;padding:40px;border-radius:16px;text-align:center;box-shadow:0 10px 25px rgba(0,0,0,0.5);border:1.5px solid #10B981;max-width:440px;">
                <h1 style="color:#10B981;margin-bottom:12px;font-size:28px;">🎉 Connected!</h1>
                <p style="color:#CBD5E1;font-size:16px;line-height:1.5;">Your Supabase account has been authorized successfully.</p>
                <p style="color:#94A3B8;font-size:13px;margin-top:24px;">You can now close this tab and return to <strong>WTT Organizer</strong>.</p>
              </div>
            </body>
            </html>
          ''');
            await request.response.close();
            if (!codeCompleter.isCompleted) {
              codeCompleter.complete(code);
            }
          } else {
            final errMsg = (errorDesc != null && errorDesc.trim().isNotEmpty)
                ? errorDesc.trim()
                : (error ?? 'OAuth authorization failed');
            final safeErr = const HtmlEscape().convert(errMsg);
            request.response.statusCode = HttpStatus.badRequest;
            request.response.write('<html><body><h3>Authentication failed: $safeErr</h3></body></html>');
            await request.response.close();
            if (!codeCompleter.isCompleted) {
              codeCompleter.completeError(Exception(errMsg));
            }
          }
        } else {
          request.response.statusCode = 404;
          await request.response.close();
        }
      });

      if (autoLaunchBrowser && !codeCompleter.isCompleted) {
        onProgress?.call('Opening Supabase SSO in your browser...');
        LogService.instance.log('[OAUTH] Opening browser to: $authUri');

        try {
          final launched = await launchUrl(
            authUri,
            mode: LaunchMode.externalApplication,
          );
          if (!launched && !codeCompleter.isCompleted) {
            await Process.run('gio', ['open', authUri.toString()]);
          }
        } catch (e) {
          LogService.instance.log('[OAUTH] launchUrl error: $e, trying gio open...');
          if (!codeCompleter.isCompleted) {
            try {
              await Process.run('gio', ['open', authUri.toString()]);
            } catch (_) {
              LogService.instance.log('[OAUTH] Please open this URL in your browser: $authUri');
            }
          }
        }
      } else if (!codeCompleter.isCompleted) {
        onProgress?.call('Waiting for authorization from browser tab...');
        LogService.instance.log('[OAUTH] Waiting for authorization callback from manual/private browser tab...');
      }

      return await codeCompleter.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () => throw TimeoutException('Authentication timed out after 5 minutes'),
      );
    } finally {
      await server.close(force: true);
    }
  }

  /// Automatically provisions the 'wtt-organizer' project, runs migrations, and returns { url, anon_key, project_ref }
  static Future<Map<String, String>> provisionAndSetupProject({
    required String accessToken,
    void Function(String step)? onProgress,
  }) async {
    onProgress?.call('Fetching organizations...');
    LogService.instance.log('[PROVISION] Fetching organizations...');

    // 1. Get organizations
    final orgResp = await http.get(
      Uri.parse('$apiBase/organizations'),
      headers: {'Authorization': 'Bearer $accessToken'},
    );
    if (orgResp.statusCode != 200) {
      throw Exception('Failed to fetch organizations (${orgResp.statusCode}): ${orgResp.body}');
    }
    final orgs = (jsonDecode(orgResp.body) as List<dynamic>).cast<Map<String, dynamic>>();
    // Search specifically for a dedicated "WTT Organizer" organization
    Map<String, dynamic>? wttOrg;
    for (final o in orgs) {
      final name = (o['name'] as String? ?? '').trim().toLowerCase();
      if (name == 'wtt organizer' || name == 'wtt-organizer') {
        wttOrg = o;
        break;
      }
    }

    String orgId;
    if (wttOrg != null) {
      orgId = wttOrg['id'] as String;
      LogService.instance.log('[PROVISION] Using "WTT Organizer" organization ($orgId)');
    } else if (orgs.isNotEmpty) {
      orgId = orgs.first['id'] as String;
      LogService.instance.log('[PROVISION] Using pre-selected/authorized organization: ${orgs.first['name']} ($orgId)');
    } else {
      onProgress?.call('Creating organization "WTT Organizer"...');
      LogService.instance.log('[PROVISION] No organizations found. Creating "WTT Organizer" via API...');
      final createOrgResp = await http.post(
        Uri.parse('$apiBase/organizations'),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'name': 'WTT Organizer'}),
      );
      if (createOrgResp.statusCode != 201 && createOrgResp.statusCode != 200) {
        throw Exception('Failed to create organization "WTT Organizer" (${createOrgResp.statusCode}): ${createOrgResp.body}');
      }
      final createdOrg = jsonDecode(createOrgResp.body) as Map<String, dynamic>;
      orgId = createdOrg['id'] as String;
      LogService.instance.log('[PROVISION] Created organization "WTT Organizer" ($orgId) via API');
    }

    // 2. Check if project already exists
    onProgress?.call('Checking existing projects...');
    LogService.instance.log('[PROVISION] Checking existing projects in organization $orgId...');
    final projResp = await http.get(
      Uri.parse('$apiBase/projects'),
      headers: {'Authorization': 'Bearer $accessToken'},
    );
    if (projResp.statusCode != 200) {
      throw Exception('Failed to fetch projects (${projResp.statusCode}): ${projResp.body}');
    }
    final projects = (jsonDecode(projResp.body) as List<dynamic>).cast<Map<String, dynamic>>();

    Map<String, dynamic>? existingProject;
    for (final p in projects) {
      if (p['name'] == 'wtt-organizer') {
        existingProject = p;
        break;
      }
    }

    String projectRef;
    bool shouldPollHealth = false;
    if (existingProject != null) {
      projectRef = existingProject['id'] as String;
      final existingStatus = (existingProject['status']?.toString() ?? '').toUpperCase();
      // Poll if the project is still booting, but never wait on PAUSED/INACTIVE.
      shouldPollHealth = existingStatus == 'COMING_UP' || existingStatus == 'RESTORING';
      LogService.instance.log(
        shouldPollHealth
            ? '[PROVISION] Found existing project $projectRef in status $existingStatus (waiting until ready)'
            : '[PROVISION] Found existing project: $projectRef (skipping database creation wait)',
      );
    } else {
      shouldPollHealth = true;
      // 3. Create project
      onProgress?.call('Creating new project "wtt-organizer"...');
      LogService.instance.log('[PROVISION] Creating new project "wtt-organizer"...');
      final dbPass = generateDbPassword();
      final createResp = await http.post(
        Uri.parse('$apiBase/projects'),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'name': 'wtt-organizer',
          'organization_id': orgId,
          'plan': 'free',
          'region': 'us-east-1',
          'db_pass': dbPass,
        }),
      );
      if (createResp.statusCode != 201 && createResp.statusCode != 200) {
        throw Exception('Failed to create project (${createResp.statusCode}): ${createResp.body}');
      }
      final created = jsonDecode(createResp.body) as Map<String, dynamic>;
      projectRef = created['id'] as String;
      LogService.instance.log('[PROVISION] Project creation initiated with ref: $projectRef');
    }

    // 4. Wait for project to be ACTIVE_HEALTHY when newly created or still booting.
    if (shouldPollHealth) {
      onProgress?.call('Waiting for new database to be ready...');
      final encodedRef = Uri.encodeComponent(projectRef);
      int attempts = 0;
      while (attempts < 60) {
        final statusResp = await http.get(
          Uri.parse('$apiBase/projects/$encodedRef'),
          headers: {'Authorization': 'Bearer $accessToken'},
        );
        if (statusResp.statusCode == 200) {
          final statusData = jsonDecode(statusResp.body) as Map<String, dynamic>;
          final status = statusData['status']?.toString();
          LogService.instance.log('[PROVISION] Project status: $status');
          if (status == 'ACTIVE_HEALTHY') {
            break;
          }
        }
        attempts++;
        await Future.delayed(const Duration(seconds: 4));
      }
    }

    // 5. Run SQL Migration
    // Keep schema in sync with supabase/functions/supabase-oauth-provision/index.ts (MIGRATION_SQL).
    onProgress?.call('Setting up database tables and permissions...');
    LogService.instance.log('[PROVISION] Running SQL migration...');
    const migrationSql = '''
    create table if not exists public.playback_progress (
        match_id text primary key,
        youtube_id text,
        position_seconds integer not null,
        default_offset_seconds integer not null default 0,
        duration_seconds integer,
        updated_at timestamptz not null default now()
    );
    alter table public.playback_progress enable row level security;
    do \$\$ begin
      if not exists (select 1 from pg_policies where tablename = 'playback_progress' and policyname = 'Allow anon progress') then
        create policy "Allow anon progress" on public.playback_progress for all using (true) with check (true);
      end if;
    end \$\$;

    create table if not exists public.user_settings (
        key text primary key,
        value jsonb not null,
        updated_at timestamptz not null default now()
    );
    alter table public.user_settings enable row level security;
    do \$\$ begin
      if not exists (select 1 from pg_policies where tablename = 'user_settings' and policyname = 'Allow anon settings') then
        create policy "Allow anon settings" on public.user_settings for all using (true) with check (true);
      end if;
    end \$\$;

    create table if not exists public._wtt_keepalive (
        id int primary key default 1,
        last_ping timestamptz not null default now()
    );
    alter table public._wtt_keepalive enable row level security;
    do \$\$ begin
      if not exists (select 1 from pg_policies where tablename = '_wtt_keepalive' and policyname = 'Allow anon keepalive') then
        create policy "Allow anon keepalive" on public._wtt_keepalive for all using (true) with check (true);
      end if;
    end \$\$;
    insert into public._wtt_keepalive (id, last_ping) values (1, now()) on conflict (id) do update set last_ping = now();
    ''';

    final queryResp = await http.post(
      Uri.parse('$apiBase/projects/$projectRef/database/query'),
      headers: {
        'Authorization': 'Bearer $accessToken',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'query': migrationSql}),
    );
    LogService.instance.log('[PROVISION] Migration response (${queryResp.statusCode})');

    // 6. Get API keys
    onProgress?.call('Retrieving project API keys...');
    LogService.instance.log('[PROVISION] Retrieving project API keys...');
    final keysResp = await http.get(
      Uri.parse('$apiBase/projects/$projectRef/api-keys'),
      headers: {'Authorization': 'Bearer $accessToken'},
    );
    if (keysResp.statusCode != 200) {
      throw Exception('Failed to get API keys (${keysResp.statusCode}): ${keysResp.body}');
    }
    final keysList = (jsonDecode(keysResp.body) as List<dynamic>).cast<Map<String, dynamic>>();
    final anonKeyEntry = keysList.firstWhere(
      (k) => k['name'] == 'anon' || k['tags']?.toString().contains('anon') == true,
      orElse: () => keysList.first,
    );
    final anonKey = anonKeyEntry['api_key'] as String;
    final projectUrl = 'https://$projectRef.supabase.co';

    LogService.instance.log('[PROVISION] Successfully set up user Supabase project: $projectUrl');
    return {
      'url': projectUrl,
      'anon_key': anonKey,
      'project_ref': projectRef,
    };
  }
}
