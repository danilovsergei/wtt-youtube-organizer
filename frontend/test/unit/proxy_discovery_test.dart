import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/services/log_service.dart';
import 'package:flutter_app/services/proxy_discovery_service.dart';
import 'package:flutter_app/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ProxyDiscoveryService Self-Filter & Priority Tests', () {
    late Directory settingsTempDir;

    setUp(() {
      settingsTempDir = Directory.systemTemp.createTempSync('wtt_proxy_disc_test_');
      SettingsService.instance.customSettingsPath = '${settingsTempDir.path}/settings.json';
    });

    tearDown(() {
      ProxyDiscoveryService.instance.resetForTest();
      SettingsService.instance.customSettingsPath = null;
      LogService.instance.resetForTesting();
      if (settingsTempDir.existsSync()) {
        settingsTempDir.deleteSync(recursive: true);
      }
    });
    test('isLocalSelfHost detects device Wi-Fi IPv4 and loopback addresses', () {
      final localIps = {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};

      expect(ProxyDiscoveryService.isLocalSelfHost('192.168.31.104', localIps), isTrue);
      expect(ProxyDiscoveryService.isLocalSelfHost('127.0.0.1', localIps), isTrue);
      expect(ProxyDiscoveryService.isLocalSelfHost('localhost', localIps), isTrue);
      expect(ProxyDiscoveryService.isLocalSelfHost('::1', localIps), isTrue);
      expect(ProxyDiscoveryService.isLocalSelfHost('192.168.31.49', localIps), isFalse);
      expect(ProxyDiscoveryService.isLocalSelfHost(null, localIps), isFalse);
    });

    test('selectBestDiscoveredProxy excludes self-device companion and prefers workstation with has_updates over remote Android companion', () {
      final localIps = {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};

      final best = ProxyDiscoveryService.selectBestDiscoveredProxy(
        [
          // Device's own Android companion replies first (<1ms) -> must be excluded
          {
            'host': '192.168.31.104',
            'http_port': 8080,
            'platform': 'android',
            'has_updates': false,
          },
          // Remote Android companion replies second -> deprioritized behind workstation
          {
            'host': '192.168.31.120',
            'http_port': 8080,
            'platform': 'android',
            'has_updates': false,
          },
          // Desktop workstation replies third -> must win
          {
            'host': '192.168.31.49',
            'http_port': 8080,
            'platform': 'linux',
            'has_updates': true,
          },
        ],
        localIps: localIps,
      );

      expect(best, isNotNull);
      expect(best!['host'], equals('192.168.31.49'));
    });

    test('selectBestDiscoveredProxy falls back to remote Android companion when no workstation replies, never to self IP', () {
      final localIps = {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};

      final best = ProxyDiscoveryService.selectBestDiscoveredProxy(
        [
          {'host': '192.168.31.104', 'http_port': 8080, 'platform': 'android', 'has_updates': false},
          {'host': '192.168.31.120', 'http_port': 8080, 'platform': 'android', 'has_updates': false},
        ],
        localIps: localIps,
      );
      expect(best, isNotNull);
      expect(best!['host'], equals('192.168.31.120'));

      final onlySelf = ProxyDiscoveryService.selectBestDiscoveredProxy(
        [
          {'host': '192.168.31.104', 'http_port': 8080, 'platform': 'android', 'has_updates': false},
        ],
        localIps: localIps,
      );
      expect(onlySelf, isNull);
    });

    test('initialize() clears cached self-device IP automatically via localIpsProvider', () async {
      final tempDir = Directory.systemTemp.createTempSync('wtt_proxy_init_');
      final settingsPath = '${tempDir.path}/settings.json';
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      SettingsService.instance.customSettingsPath = settingsPath;
      await SettingsService.instance.saveStreamProxyConfig(
        host: '192.168.31.104',
        port: 8080,
        instanceId: 'self-instance',
      );

      final silentSocket = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => silentSocket.close());

      final discovery = ProxyDiscoveryService.instance;
      discovery.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};
      discovery.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
      discovery.udpDiscoveryPortOverride = silentSocket.port;

      await discovery.initialize();

      expect(discovery.serverHost, isNull);
      expect(
        LogService.instance.logs.any((e) => e.message.contains('Ignoring cached self-device IP 192.168.31.104')),
        isTrue,
      );
    });

    test('discoverViaUDP prioritizes slower workstation over self IP and earlier remote Android companion within 350ms grace window', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1', '192.168.31.104'};

      final responder = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => responder.close());

      responder.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = responder.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data).trim();
        if (msg != 'WTT_PROXY_DISCOVERY_PING') return;

        // 1. Immediate self-device reply (must be ignored)
        responder.send(
          utf8.encode(jsonEncode({
            'service': 'wtt-stream-proxy',
            'host_override': '192.168.31.104',
            'instance_id': 'self-android',
            'hostname': 'pixel9',
            'http_port': 8080,
            'platform': 'android',
            'has_updates': false,
          })),
          dg.address,
          dg.port,
        );

        // 2. Immediate remote Android companion reply (starts 350ms grace wait)
        responder.send(
          utf8.encode(jsonEncode({
            'service': 'wtt-stream-proxy',
            'host_override': '192.168.31.120',
            'instance_id': 'other-android',
            'hostname': 'tablet',
            'http_port': 8080,
            'platform': 'android',
            'has_updates': false,
          })),
          dg.address,
          dg.port,
        );

        // 3. Slightly slower workstation reply (arrives after 40ms -> must win!)
        Future.delayed(const Duration(milliseconds: 40), () {
          responder.send(
            utf8.encode(jsonEncode({
              'service': 'wtt-stream-proxy',
              'host_override': '192.168.31.49',
              'instance_id': 'workstation',
              'hostname': 'gentoo',
              'http_port': 8080,
              'platform': 'linux',
              'has_updates': true,
            })),
            dg.address,
            dg.port,
          );
        });
      });

      discovery.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
      discovery.udpDiscoveryPortOverride = responder.port;

      final ok = await discovery.discoverViaUDPForTest(const Duration(milliseconds: 900));
      expect(ok, isTrue);
      expect(discovery.serverHost, equals('192.168.31.49'));
      expect(discovery.serverHostname, equals('gentoo'));
    });

    test('discoverViaUDP transitions availability from notInstalled to connectedLan', () async {
      final discovery = ProxyDiscoveryService.instance;
      discovery.localIpsProvider = () async => {'127.0.0.1', 'localhost', '::1'};
      final responder = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(responder.close);

      responder.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = responder.receive();
        if (dg == null) return;
        if (utf8.decode(dg.data) != 'WTT_PROXY_DISCOVERY_PING') return;
        responder.send(
          utf8.encode(jsonEncode({
            'service': 'wtt-stream-proxy',
            'host_override': '10.0.0.77',
            'instance_id': 'desk-1',
            'hostname': 'desk',
            'http_port': 8080,
            'platform': 'linux',
            'has_updates': true,
          })),
          dg.address,
          dg.port,
        );
      });

      discovery.udpDiscoveryAddressOverride = InternetAddress.loopbackIPv4;
      discovery.udpDiscoveryPortOverride = responder.port;

      expect(discovery.availability, equals(StreamingServerAvailability.notInstalled));
      final ok = await discovery.discoverViaUDPForTest(const Duration(milliseconds: 900));
      expect(ok, isTrue);
      expect(discovery.availability, equals(StreamingServerAvailability.connectedLan));
      expect(discovery.isVerifiedOnLAN, isTrue);
      expect(discovery.hasActiveStreamingServer, isTrue);
    });
  });
}
