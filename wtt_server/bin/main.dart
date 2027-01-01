import 'dart:convert';
import 'dart:io';
import 'package:args/args.dart';
import 'package:wtt_server/wtt_streaming_server.dart';

void main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('port', abbr: 'p', defaultsTo: '8080', help: 'HTTP streaming proxy port')
    ..addOption('udp-port', abbr: 'u', defaultsTo: '8081', help: 'UDP discovery port')
    ..addOption('cookies', abbr: 'c', help: 'Path to cookies.txt for yt-dlp')
    ..addOption('mock-manifest', help: 'Path to mock manifest JSON for hermetic testing')
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage information');

  final results = parser.parse(arguments);
  if (results['help'] == true) {
    print('WTT Streaming Server (Pure Dart)\n');
    print('Usage: wtt-streaming-server [options]\n');
    print(parser.usage);
    exit(0);
  }
  final httpPort = int.tryParse(results['port'] as String) ?? 8080;
  final udpPort = int.tryParse(results['udp-port'] as String) ?? 8081;
  final cookiesPath = results['cookies'] as String?;

  final mockManifestPath = results['mock-manifest'] as String?;
  final Future<Map<String, dynamic>> Function(String)? extractor = (mockManifestPath != null && File(mockManifestPath).existsSync())
      ? (_) async => jsonDecode(File(mockManifestPath).readAsStringSync()) as Map<String, dynamic>
      : null;

  final server = WttStreamingServer(
    httpPort: httpPort,
    udpPort: udpPort,
    cookiesPath: cookiesPath,
    manifestExtractorOverride: extractor,
  );

  await server.start();

  ProcessSignal.sigint.watch().listen((_) async {
    print('\nReceived SIGINT. Shutting down...');
    await server.stop();
    exit(0);
  });

  ProcessSignal.sigterm.watch().listen((_) async {
    print('\nReceived SIGTERM. Shutting down...');
    await server.stop();
    exit(0);
  });
}
