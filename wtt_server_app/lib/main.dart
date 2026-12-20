import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:wtt_server/wtt_streaming_server.dart';

class ServerController extends ChangeNotifier {
  static final ServerController instance = ServerController._();
  ServerController._();

  static const MethodChannel _serverChannel = MethodChannel('wtt/server');

  WttStreamingServer? _server;
  bool _isRunning = false;
  bool _initialized = false;
  Future<void>? _inFlightTransition;
  String _ipAddress = 'Detecting Wi-Fi IP...';
  final int httpPort = 8080;
  final int udpPort = 8081;
  final List<String> _logs = [];

  bool get isRunning => _isRunning;
  String get ipAddress => _ipAddress;
  List<String> get logs => _logs;
  String get serverUrl => 'http://$_ipAddress:$httpPort';

  void _addLog(String msg) {
    _logs.add(msg);
    if (_logs.length > 300) _logs.removeAt(0);
    notifyListeners();
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    _serverChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'startServer':
          await startServer();
          return true;
        case 'stopServer':
          await stopServer();
          return true;
        default:
          return null;
      }
    });

    await _detectIp();
    var shouldStart = true;
    if (Platform.isAndroid) {
      try {
        shouldStart =
            await _serverChannel.invokeMethod<bool>('shouldStartOnBoot') ?? true;
      } catch (_) {}
    }
    if (shouldStart) {
      await startServer();
    }
  }

  Future<void> _detectIp() async {
    try {
      final info = NetworkInfo();
      final wifiIp = await info.getWifiIP();
      if (wifiIp != null && wifiIp.isNotEmpty) {
        _ipAddress = wifiIp;
        notifyListeners();
        return;
      }
      for (final interface in await NetworkInterface.list()) {
        for (final addr in interface.addresses) {
          if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
            _ipAddress = addr.address;
            notifyListeners();
            return;
          }
        }
      }
    } catch (_) {}
    _ipAddress = '127.0.0.1';
    notifyListeners();
  }

  Future<Map<String, dynamic>> _extractViaChaquopy(String youtubeId) async {
    _addLog('🐍 [CHAQUOPY] Extracting manifest for $youtubeId...');
    const channel = MethodChannel('wtt/ytdlp');
    final jsonString = await channel.invokeMethod<String>(
      'getVideoStreamMetadata',
      {'youtubeId': youtubeId},
    );
    if (jsonString == null || jsonString.isEmpty) {
      throw Exception('Empty manifest from Chaquopy yt-dlp');
    }
    _addLog('✅ [CHAQUOPY] Successfully extracted manifest for $youtubeId');
    return jsonDecode(jsonString) as Map<String, dynamic>;
  }

  Future<void> startServer() async {
    final pending = _inFlightTransition;
    if (pending != null) {
      await pending;
    }
    if (_isRunning) return;

    final future = _doStartServer();
    _inFlightTransition = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightTransition, future)) {
        _inFlightTransition = null;
      }
    }
  }

  Future<void> _doStartServer() async {
    if (_isRunning) return;
    _server = WttStreamingServer(
      httpPort: httpPort,
      udpPort: udpPort,
      logCallback: _addLog,
      manifestExtractorOverride: Platform.isAndroid ? _extractViaChaquopy : null,
    );
    await _server!.start();

    try {
      await WakelockPlus.enable();
    } catch (_) {
      // Headless background service start has no attached Activity; native wake locks handle it.
    }

    if (Platform.isAndroid) {
      try {
        await _serverChannel.invokeMethod('startForegroundService');
      } catch (e) {
        _addLog('⚠️ Foreground service start error: $e');
      }
    }

    _isRunning = true;
    notifyListeners();
  }

  Future<void> stopServer() async {
    final pending = _inFlightTransition;
    if (pending != null) {
      await pending;
    }
    if (!_isRunning && _server == null) return;

    final future = _doStopServer();
    _inFlightTransition = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightTransition, future)) {
        _inFlightTransition = null;
      }
    }
  }

  Future<void> _doStopServer() async {
    try {
      await _server?.stop();
    } catch (_) {}
    _server = null;

    try {
      await WakelockPlus.disable();
    } catch (_) {}

    if (Platform.isAndroid) {
      try {
        await _serverChannel.invokeMethod('stopForegroundService');
      } catch (_) {}
    }

    _isRunning = false;
    notifyListeners();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ServerController.instance.initialize();
  runApp(const WttServerApp());
}

class WttServerApp extends StatelessWidget {
  const WttServerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WTT Streaming Server',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF101216),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF0D7FF2),
          secondary: Color(0xFF4FC3F7),
          surface: Color(0xFF1A1D24),
        ),
      ),
      home: const ServerControlScreen(),
    );
  }
}

class ServerControlScreen extends StatelessWidget {
  const ServerControlScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = ServerController.instance;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final isRunning = controller.isRunning;
        final serverUrl = controller.serverUrl;
        final logs = controller.logs;

        return Scaffold(
          appBar: AppBar(
            title: const Text('WTT Streaming Server', style: TextStyle(fontWeight: FontWeight.bold)),
            backgroundColor: const Color(0xFF14171E),
            elevation: 0,
            centerTitle: true,
          ),
          body: Center(
            child: SingleChildScrollView(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 500),
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Status Indicator Chip
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                        decoration: BoxDecoration(
                          color: isRunning ? const Color(0xFF1B3828) : const Color(0xFF2A2D35),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: isRunning ? const Color(0xFF4CAF50) : Colors.grey[700]!,
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: isRunning ? const Color(0xFF4CAF50) : Colors.grey[500],
                                boxShadow: isRunning
                                    ? [const BoxShadow(color: Color(0xFF4CAF50), blurRadius: 8, spreadRadius: 2)]
                                    : [],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              isRunning ? 'SERVER ACTIVE' : 'SERVER STOPPED',
                              style: TextStyle(
                                color: isRunning ? const Color(0xFF4CAF50) : Colors.grey[400],
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1.2,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 36),

                    // 2. Server Details Card
                    Card(
                      color: const Color(0xFF1E222B),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: const BorderSide(color: Color(0xFF2C3240)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Server URL:', style: TextStyle(color: Colors.grey, fontSize: 13)),
                                IconButton(
                                  icon: const Icon(Icons.copy, size: 18, color: Color(0xFF4FC3F7)),
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: serverUrl));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('Copied server URL to clipboard!')),
                                    );
                                  },
                                ),
                              ],
                            ),
                            SelectableText(
                              serverUrl,
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF4FC3F7),
                                fontFamily: 'monospace',
                              ),
                            ),
                            const Divider(color: Color(0xFF2C3240), height: 32),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('UDP LAN Auto-Discovery:', style: TextStyle(color: Colors.grey, fontSize: 13)),
                                Text('Port ${controller.udpPort} (Active)', style: const TextStyle(fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const SizedBox(height: 12),
                            const Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('Screen & Wi-Fi Lock:', style: TextStyle(color: Colors.grey, fontSize: 13)),
                                Text('Active (Awake)', style: TextStyle(color: Color(0xFF4CAF50), fontWeight: FontWeight.bold)),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 36),

                    // 2b. Live Logs Terminal Card
                    Card(
                      color: const Color(0xFF0F172A),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: Color(0xFF334155)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    const Icon(Icons.terminal_rounded, size: 16, color: Color(0xFF38BDF8)),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Live Server Logs (${logs.length})',
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                                    ),
                                  ],
                                ),
                                IconButton(
                                  icon: const Icon(Icons.copy_all_rounded, size: 16, color: Color(0xFF38BDF8)),
                                  tooltip: 'Copy all server logs',
                                  onPressed: () {
                                    Clipboard.setData(ClipboardData(text: logs.join('\n')));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('Server logs copied to clipboard!')),
                                    );
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              height: 180,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFF020617),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: const Color(0xFF1E293B)),
                              ),
                              child: logs.isEmpty
                                  ? const Center(
                                      child: Text('No server logs yet. Ready for connections.', style: TextStyle(color: Colors.grey, fontSize: 11)),
                                    )
                                  : ListView.builder(
                                      reverse: true,
                                      itemCount: logs.length,
                                      itemBuilder: (context, idx) {
                                        final revIdx = logs.length - 1 - idx;
                                        return Text(
                                          logs[revIdx],
                                          style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 10, fontFamily: 'monospace'),
                                        );
                                      },
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 24),

                    // 3. Start / Stop Button
                    ElevatedButton.icon(
                      icon: Icon(isRunning ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 28),
                      label: Text(
                        isRunning ? 'Stop Server' : 'Start Server',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isRunning ? const Color(0xFFD32F2F) : const Color(0xFF0D7FF2),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        elevation: 6,
                      ),
                      onPressed: () async {
                        try {
                          if (isRunning) {
                            await controller.stopServer();
                          } else {
                            await const MethodChannel('wtt/server').invokeMethod('markManualStart');
                            await controller.startServer();
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Server action failed: $e')),
                            );
                          }
                        }
                      },
                    ),

                    const SizedBox(height: 24),

                    // 4. Instructions
                    Text(
                      'Leave this server running while on your home Wi-Fi.\n'
                      'Your projector and TV app will automatically discover it and stream matches without throttling.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey[500], fontSize: 13, height: 1.5),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
