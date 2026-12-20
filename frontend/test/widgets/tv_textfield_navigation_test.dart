import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/data/database_service.dart';
import 'package:flutter_app/main.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/video/ytdlp/test_ytdlp.dart';
import 'package:flutter_app/video/ytdlp/ytdlp_service.dart';
import 'package:flutter_app/widgets/tv_text_field_navigation_scope.dart';
import 'package:media_kit/media_kit.dart';

final Uint8List _transparentPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _TestHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _MockHttpClient();
}

class _MockHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;
  @override
  void addCredentials(Uri url, String realm, HttpClientCredentials credentials) {}
  @override
  void addProxyCredentials(String host, int port, String realm, HttpClientCredentials credentials) {}
  @override
  set authenticate(Future<bool> Function(Uri url, String scheme, String? realm)? f) {}
  @override
  set authenticateProxy(Future<bool> Function(String host, int port, String scheme, String? realm)? f) {}
  @override
  set badCertificateCallback(bool Function(X509Certificate cert, String host, int port)? callback) {}
  @override
  set connectionFactory(Future<ConnectionTask<Socket>> Function(Uri url, String? proxyHost, int? proxyPort)? f) {}
  @override
  set findProxy(String Function(Uri url)? f) {}
  @override
  set keyLog(Function(String line)? callback) {}
  @override
  void close({bool force = false}) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _MockHttpClientRequest();
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _MockHttpClientRequest();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientRequest implements HttpClientRequest {
  @override
  final HttpHeaders headers = _MockHttpHeaders();
  @override
  Future<HttpClientResponse> close() async => _MockHttpClientResponse();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  int get statusCode => 200;
  @override
  int get contentLength => _transparentPng.length;
  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;
  @override
  final HttpHeaders headers = _MockHttpHeaders();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable([_transparentPng]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDatabaseService implements DatabaseService {
  @override
  Future<void> initialize() async {}

  @override
  Future<List<Map<String, dynamic>>> fetchTournaments({int limit = 20, int offset = 0}) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> fetchTournamentMatches(String tournamentName, int year) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> searchMatches(String query, {int limit = 50}) async =>
      const [];

  @override
  Future<List<Map<String, dynamic>>> fetchTournamentSchedule() async => const [];
}

class _PrefixHitInDirectionPolicy extends ReadingOrderTraversalPolicy {
  final FocusNode fieldFocus;
  final FocusNode prefixFocus;

  _PrefixHitInDirectionPolicy({required this.fieldFocus, required this.prefixFocus});

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (direction == TraversalDirection.down && currentNode == fieldFocus) {
      prefixFocus.requestFocus();
      return true;
    }
    if (direction == TraversalDirection.down && currentNode == prefixFocus) {
      return false;
    }
    return super.inDirection(currentNode, direction);
  }
}

void main() {
  late String testSettingsPath;
  late DatabaseService origDbService;

  setUpAll(() {
    MediaKit.ensureInitialized();
    HttpOverrides.global = _TestHttpOverrides();
    YtDlpService.instance = TestYtDlpService();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    origDbService = DatabaseService.instance;
    DatabaseService.instance = _FakeDatabaseService();
    testSettingsPath = '/tmp/test_tv_textfield_${DateTime.now().microsecondsSinceEpoch}.json';
    SettingsService.instance.customSettingsPath = testSettingsPath;
  });

  tearDown(() {
    DatabaseService.instance = origDbService;
    SettingsService.instance.customSettingsPath = null;
    final f = File(testSettingsPath);
    if (f.existsSync()) f.deleteSync();
    isFullscreenNotifier.value = false;
  });

  void setupSampleData() {
    filterController.reset();
    filterController.setDebugData(
      [
        const Tournament(
          id: 'tour_1',
          name: 'WTT Champions',
          year: 2026,
          type: TournamentType.champions,
          location: 'Macao',
        ),
      ],
      [
        const Match(
          id: 'm1',
          title: 'Fan vs Ma',
          tournamentId: 'tour_1',
          date: '2026-04-01',
          time: '19:00',
          imageUrl: 'https://example.com/1.jpg',
          tag: 'Singles',
          day: 'Day 1',
          stage: 'Final',
          stageOrder: 7,
          youtubeId: 'yt_1',
          offsetSeconds: 0,
        ),
      ],
    );
  }

  testWidgets('Search TextField allows Left/Right cursor movement, exits down with D-pad Down, and Back/Escape exits field without closing app', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var systemPopCount = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') {
        systemPopCount++;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    setupSampleData();
    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final searchFieldFinder = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == 'Search tournaments, players...',
    );
    expect(searchFieldFinder, findsOneWidget);

    // Focus search box and type text
    await tester.tap(searchFieldFinder);
    await tester.pump();
    await tester.enterText(searchFieldFinder, 'WTT');
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    // Left / Right arrows move cursor inside the text box without leaving focus
    final editableState = tester.state<EditableTextState>(find.byType(EditableText));
    expect(editableState.textEditingValue.selection.baseOffset, equals(3));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    expect(editableState.textEditingValue.selection.baseOffset, equals(2));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    expect(editableState.textEditingValue.selection.baseOffset, equals(3));

    bool isPrimaryFocusInside(Finder parentFinder) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      final matched = <Element>[];
      for (final elem in parentFinder.evaluate()) {
        matched.add(elem);
      }
      var result = false;
      ctx.visitAncestorElements((ancestor) {
        if (matched.contains(ancestor)) {
          result = true;
          return false;
        }
        return true;
      });
      return result;
    }

    // D-pad Down moves focus out of the Search TextField to controls below (not clear IconButton or bare scope)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(isPrimaryFocusInside(searchFieldFinder), isFalse);
    expect(isPrimaryFocusInside(find.byIcon(Icons.clear)), isFalse);

    // Re-focus Search TextField, and D-pad Up also exits cleanly without landing on a bare scope
    await tester.tap(searchFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNotNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(isPrimaryFocusInside(searchFieldFinder), isFalse);

    // Re-focus Search TextField, then system Back (handlePopRoute) exits field without popping app
    await tester.tap(searchFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    final popHandled = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(popHandled, isTrue);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(systemPopCount, equals(0));
    expect(find.byType(MainScreen), findsOneWidget);

    // Esc key and hardware goBack key (via widget tree) both exit the TextField cleanly without leaving page
    await tester.tap(searchFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(systemPopCount, equals(0));
    expect(find.byType(MainScreen), findsOneWidget);

    await tester.tap(searchFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    await tester.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      platform: 'web',
      physicalKey: PhysicalKeyboardKey.browserBack,
    );
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(systemPopCount, equals(0));
    expect(find.byType(MainScreen), findsOneWidget);

    // Next Back press outside TextField resumes normal PopScope behavior (backs out of tournament, then pops app)
    expect(filterController.selectedTournamentId, isNotEmpty);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(filterController.selectedTournamentId, isEmpty);
    expect(systemPopCount, equals(0));

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(systemPopCount, equals(1));

    // Flush FilterController.setSearchQuery 250ms debounce timer before teardown
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('App Updates dialog URL TextField moves Up/Down with D-pad and Back exits field before closing dialog', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    bool isPrimaryFocusInside(Finder parentFinder) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx == null) return false;
      final matched = parentFinder.evaluate().toSet();
      if (matched.any((e) => e == ctx)) return true;
      var result = false;
      ctx.visitAncestorElements((ancestor) {
        if (matched.contains(ancestor)) {
          result = true;
          return false;
        }
        return true;
      });
      return result;
    }

    setupSampleData();
    await tester.pumpWidget(const WttApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Open Quick Menu -> App Updates & Releases dialog
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pump(const Duration(milliseconds: 300));
    final updatesBtn = find.byKey(const Key('quick_menu_updates_button'));
    await tester.ensureVisible(updatesBtn);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(updatesBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('App Updates & Releases'), findsOneWidget);
    final urlFieldFinder = find.byKey(const Key('update_source_url_field'));
    expect(urlFieldFinder, findsOneWidget);

    // Focus URL edit box and move UP -> lands specifically on track buttons above
    await tester.tap(urlFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(
      isPrimaryFocusInside(find.byKey(const Key('update_track_github_button'))) ||
          isPrimaryFocusInside(find.byKey(const Key('update_track_local_button'))),
      isTrue,
    );
    expect(find.text('App Updates & Releases'), findsOneWidget);

    // Focus URL edit box and move DOWN -> leaves URL field & suffixIcon onto Close / Check for Updates below
    await tester.tap(urlFieldFinder);
    await tester.pump(const Duration(milliseconds: 400));
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(isPrimaryFocusInside(find.byKey(const Key('update_source_suffix_button'))), isFalse);
    expect(
      isPrimaryFocusInside(find.widgetWithText(TextButton, 'Close')) ||
          isPrimaryFocusInside(
            find.ancestor(
              of: find.text('Check for Updates'),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          ),
      isTrue,
    );
    expect(find.text('App Updates & Releases'), findsOneWidget);

    // Focus URL edit box, first Back exits edit box onto a non-TextField control while keeping dialog open
    await tester.tap(urlFieldFinder);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    final firstPopHandled = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(firstPopHandled, isTrue);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(find.text('App Updates & Releases'), findsOneWidget);

    // Second Back (outside edit box) closes dialog cleanly
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('App Updates & Releases'), findsNothing);
  });

  testWidgets('Multi-line TextField preserves normal Up/Down cursor navigation inside TvTextFieldNavigationScope', (
    WidgetTester tester,
  ) async {
    final topFocus = FocusNode(debugLabel: 'top');
    final bottomFocus = FocusNode(debugLabel: 'bottom');
    addTearDown(() {
      topFocus.dispose();
      bottomFocus.dispose();
    });

    await tester.pumpWidget(
      TvTextFieldNavigationScope(
        child: MaterialApp(
          builder: TvTextFieldNavigationScope.wrapAppChild,
          home: Scaffold(
            body: Column(
              children: [
                TextButton(focusNode: topFocus, onPressed: () {}, child: const Text('Top')),
                const TextField(maxLines: null),
                TextButton(focusNode: bottomFocus, onPressed: () {}, child: const Text('Bottom')),
              ],
            ),
          ),
        ),
      ),
    );

    final fieldFinder = find.byType(TextField);
    await tester.tap(fieldFinder);
    await tester.pump();
    await tester.enterText(fieldFinder, 'line 1\nline 2');
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);

    final editableState = tester.state<EditableTextState>(find.byType(EditableText));
    expect(editableState.textEditingValue.selection.baseOffset, equals(13));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    expect(editableState.textEditingValue.selection.baseOffset, lessThanOrEqualTo(6));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNotNull);
    expect(editableState.textEditingValue.selection.baseOffset, greaterThanOrEqualTo(7));

    // Escape/Back still exits a multi-line TextField onto a non-input control
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
  });

  testWidgets('Back exits stacked single-line TextFields without leaking intermediate field into focus history', (
    WidgetTester tester,
  ) async {
    final hostFocus = FocusNode(debugLabel: 'host');
    final portFocus = FocusNode(debugLabel: 'port');
    final connectFocus = FocusNode(debugLabel: 'connect');
    final headerFocus = FocusNode(debugLabel: 'header');
    addTearDown(() {
      hostFocus.dispose();
      portFocus.dispose();
      connectFocus.dispose();
      headerFocus.dispose();
    });

    var showConnect = true;
    late StateSetter rebuild;

    await tester.pumpWidget(
      TvTextFieldNavigationScope(
        child: MaterialApp(
          builder: TvTextFieldNavigationScope.wrapAppChild,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                rebuild = setState;
                return Column(
                  children: [
                    TextButton(focusNode: headerFocus, onPressed: () {}, child: const Text('Header')),
                    TextField(focusNode: hostFocus),
                    TextField(focusNode: portFocus),
                    if (showConnect)
                      ElevatedButton(
                        focusNode: connectFocus,
                        onPressed: () {},
                        child: const Text('Connect'),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byWidgetPredicate((w) => w is TextField && w.focusNode == hostFocus));
    await tester.pump();
    expect(hostFocus.hasPrimaryFocus, isTrue);

    // D-pad Down moves between stacked TextFields naturally (Host -> Port -> Connect)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(portFocus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(connectFocus.hasPrimaryFocus, isTrue);

    // Back from top Host TextField skips over Port TextField onto non-input Connect button
    hostFocus.requestFocus();
    await tester.pump();
    expect(hostFocus.hasPrimaryFocus, isTrue);

    final handled = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(handled, isTrue);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(connectFocus.hasPrimaryFocus, isTrue);

    // Unmounting Connect must NOT bounce focus back to intermediate Port or Host TextField
    rebuild(() => showConnect = false);
    await tester.pump();
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(portFocus.hasFocus, isFalse);
    expect(hostFocus.hasFocus, isFalse);
  });

  testWidgets('Bottom TextField with suffixIcon never traps arrowDown or Back on decoration icon', (
    WidgetTester tester,
  ) async {
    final topFocus = FocusNode(debugLabel: 'top');
    final fieldFocus = FocusNode(debugLabel: 'field');
    final suffixFocus = FocusNode(debugLabel: 'suffix');
    final scopeNode = FocusScopeNode(traversalEdgeBehavior: TraversalEdgeBehavior.stop);
    addTearDown(() {
      topFocus.dispose();
      fieldFocus.dispose();
      suffixFocus.dispose();
      scopeNode.dispose();
    });

    await tester.pumpWidget(
      TvTextFieldNavigationScope(
        child: MaterialApp(
          builder: TvTextFieldNavigationScope.wrapAppChild,
          home: Scaffold(
            body: FocusTraversalGroup(
              policy: WidgetOrderTraversalPolicy(),
              child: FocusScope.withExternalFocusNode(
                focusScopeNode: scopeNode,
                child: Column(
                  children: [
                    TextButton(focusNode: topFocus, onPressed: () {}, child: const Text('Top')),
                    TextField(
                      focusNode: fieldFocus,
                      decoration: InputDecoration(
                        suffixIcon: IconButton(
                          focusNode: suffixFocus,
                          icon: const Icon(Icons.clear),
                          onPressed: () {},
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byWidgetPredicate((w) => w is TextField && w.focusNode == fieldFocus));
    await tester.pump();
    expect(fieldFocus.hasPrimaryFocus, isTrue);

    // Pressing Down at the bottom field must never trap focus on its internal suffixIcon
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(suffixFocus.hasPrimaryFocus, isFalse);
    expect(fieldFocus.hasPrimaryFocus, isTrue);

    // Pressing Back exits upwards to Top button rather than landing on suffixIcon
    fieldFocus.requestFocus();
    await tester.pump();
    final handled = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(handled, isTrue);
    expect(suffixFocus.hasPrimaryFocus, isFalse);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(topFocus.hasPrimaryFocus, isTrue);
  });

  testWidgets('Back from stacked TextFields with button only above resets to initial field and exits upward', (
    WidgetTester tester,
  ) async {
    final topFocus = FocusNode(debugLabel: 'top_above');
    final hostFocus = FocusNode(debugLabel: 'host_above');
    final portFocus = FocusNode(debugLabel: 'port_above');
    final scopeNode = FocusScopeNode(traversalEdgeBehavior: TraversalEdgeBehavior.stop);
    addTearDown(() {
      topFocus.dispose();
      hostFocus.dispose();
      portFocus.dispose();
      scopeNode.dispose();
    });

    await tester.pumpWidget(
      TvTextFieldNavigationScope(
        child: MaterialApp(
          builder: TvTextFieldNavigationScope.wrapAppChild,
          home: Scaffold(
            body: FocusScope.withExternalFocusNode(
              focusScopeNode: scopeNode,
              child: Column(
                children: [
                  TextButton(focusNode: topFocus, onPressed: () {}, child: const Text('Top')),
                  TextField(focusNode: hostFocus),
                  TextField(focusNode: portFocus),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byWidgetPredicate((w) => w is TextField && w.focusNode == hostFocus));
    await tester.pump();
    expect(hostFocus.hasPrimaryFocus, isTrue);

    // Back probes down through Port (dead end), resets to Host, and exits upward to Top
    final handled = await tester.binding.handlePopRoute();
    await tester.pump();
    expect(handled, isTrue);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(topFocus.hasPrimaryFocus, isTrue);
  });

  testWidgets('Linear fallback resets to editable field even if directional traversal hits prefixIcon/suffixIcon', (
    WidgetTester tester,
  ) async {
    final fieldFocus = FocusNode(debugLabel: 'prefixed_field');
    final prefixFocus = FocusNode(debugLabel: 'prefix_btn');
    final belowFocus = FocusNode(debugLabel: 'below_btn');
    addTearDown(() {
      fieldFocus.dispose();
      prefixFocus.dispose();
      belowFocus.dispose();
    });

    final policy = _PrefixHitInDirectionPolicy(fieldFocus: fieldFocus, prefixFocus: prefixFocus);

    await tester.pumpWidget(
      TvTextFieldNavigationScope(
        child: MaterialApp(
          builder: TvTextFieldNavigationScope.wrapAppChild,
          home: Scaffold(
            body: FocusTraversalGroup(
              policy: policy,
              child: Column(
                children: [
                  TextField(
                    focusNode: fieldFocus,
                    decoration: InputDecoration(
                      prefixIcon: IconButton(
                        focusNode: prefixFocus,
                        icon: const Icon(Icons.search),
                        onPressed: () {},
                      ),
                    ),
                  ),
                  ElevatedButton(focusNode: belowFocus, onPressed: () {}, child: const Text('Go')),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byWidgetPredicate((w) => w is TextField && w.focusNode == fieldFocus));
    await tester.pump();
    expect(fieldFocus.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(prefixFocus.hasPrimaryFocus, isFalse);
    expect(TvTextFieldNavigationScope.focusedEditableText(), isNull);
    expect(belowFocus.hasPrimaryFocus, isTrue);
  });
}
