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
        } else if (path == '/projects/proj_test_ref/status') {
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
        } else if (path == '/projects/proj_existing_ref/status') {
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
}
