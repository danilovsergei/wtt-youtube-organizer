import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/services/playback_progress_service.dart';
import 'package:flutter_app/services/settings_service.dart';
import 'package:flutter_app/video/video_player_web.dart';
import 'package:flutter_app/video/web_youtube_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart' as yt;

class _FakeDirectBridge implements DirectYoutubeControlBridge {
  final _stateController = StreamController<yt.PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _videoIdController = StreamController<String>.broadcast();
  final _errorController = StreamController<yt.YoutubeError>.broadcast();
  final _qualityController = StreamController<String?>.broadcast();
  final _rawMessageController = StreamController<String>.broadcast();
  final _availableQualitiesController =
      StreamController<List<String>>.broadcast();
  final _adStateController = StreamController<bool>.broadcast();

  bool _showYoutubeControls = false;
  final List<bool> showControlsCalls = [];
  List<String> _availableQualities = const [];
  String _preferredQuality = 'best';
  final List<String> preferredQualityCalls = [];

  @override
  String? get playerId => 'wtt_android_test';

  @override
  bool get showYoutubeControls => _showYoutubeControls;

  @override
  List<String> get availableQualities => _availableQualities;

  @override
  String get preferredQuality => _preferredQuality;

  @override
  Stream<yt.PlayerState> get playerStateStream => _stateController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<String> get videoIdStream => _videoIdController.stream;

  @override
  Stream<yt.YoutubeError> get errorStream => _errorController.stream;

  @override
  Stream<String?> get playbackQualityStream => _qualityController.stream;

  @override
  Stream<String> get rawIframeMessageStream => _rawMessageController.stream;

  @override
  Stream<List<String>> get availableQualitiesStream =>
      _availableQualitiesController.stream;

  @override
  Stream<bool> get adStateStream => _adStateController.stream;

  void emitState(yt.PlayerState state) => _stateController.add(state);
  void emitPosition(Duration position) => _positionController.add(position);
  void emitQuality(String quality) => _qualityController.add(quality);
  void emitAvailableQualities(List<String> levels) {
    _availableQualities = levels;
    _availableQualitiesController.add(levels);
  }

  void emitAdState(bool isAd) => _adStateController.add(isAd);

  @override
  void setShowYoutubeControls(bool show) {
    _showYoutubeControls = show;
    showControlsCalls.add(show);
  }

  @override
  Future<void> setPreferredQuality(String quality) async {
    _preferredQuality = quality;
    preferredQualityCalls.add(quality);
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {}

  @override
  Future<void> cueVideoById({
    required String videoId,
    double startSeconds = 0,
  }) async {}

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = true,
  }) async {}

  @override
  Future<void> playVideo() async {}

  @override
  Future<void> pauseVideo() async {}

  @override
  Future<void> mute() async {}

  @override
  Future<void> unMute() async {}

  @override
  Future<void> setVolume(int volume) async {}

  @override
  Widget buildPlayer(BuildContext context) =>
      const ColoredBox(color: Colors.black);

  @override
  void dispose() {
    _stateController.close();
    _positionController.close();
    _durationController.close();
    _videoIdController.close();
    _errorController.close();
    _qualityController.close();
    _rawMessageController.close();
    _availableQualitiesController.close();
    _adStateController.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> fakeStorage;

  setUp(() {
    fakeStorage = {};
    PlaybackProgressService.instance.resetForTesting();
    PlaybackProgressService.instance.webStorageOverride = fakeStorage;
  });

  tearDown(() {
    PlaybackProgressService.instance.webStorageOverride = null;
    PlaybackProgressService.instance.resetForTesting();
  });

  Future<void> pumpPlayer(
    WidgetTester tester, {
    required _FakeDirectBridge bridge,
    ValueChanged<String>? onPreferredQualityChanged,
  }) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WebVideoPlayerWidget(
            matchId: 'match_direct',
            youtubeId: 'yt_direct',
            imageUrl: '',
            offsetSeconds: 60,
            matchDurationSeconds: 600,
            onDoubleTap: () {},
            createBridge: () => bridge,
            onPreferredQualityChanged: onPreferredQualityChanged,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  group('Direct YouTube Quality Picker', () {
    testWidgets(
      'opens quality sheet without reloading, applies selection, and persists preference',
      (tester) async {
        final bridge = _FakeDirectBridge();
        final saved = <String>[];
        await pumpPlayer(
          tester,
          bridge: bridge,
          onPreferredQualityChanged: saved.add,
        );

        bridge.emitState(yt.PlayerState.playing);
        bridge.emitQuality('hd1080');
        bridge.emitAvailableQualities(['hd2160', 'hd1080', 'hd720', 'large']);
        await tester.pump();

        final pillTooltip = tester.widget<Tooltip>(
          find.ancestor(
            of: find.byKey(const Key('player_diagnostics_badge')),
            matching: find.byType(Tooltip),
          ),
        );
        expect(pillTooltip.message, 'Select video quality');

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pumpAndSettle();

        final sheet = find.byKey(const Key('youtube_quality_sheet'));
        expect(sheet, findsOneWidget);
        expect(bridge.showControlsCalls, isEmpty);
        expect(
          find.descendant(of: sheet, matching: find.text('Best available')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Auto (YouTube)')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('2160p')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('1080p')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('720p')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('480p')),
          findsOneWidget,
        );
        expect(
          tester
              .getSemantics(find.byKey(const Key('quality_option_best')))
              .flagsCollection
              .isSelected
              .name,
          'isTrue',
        );

        await tester.tap(find.byKey(const Key('quality_option_hd720')));
        await tester.pumpAndSettle();

        expect(bridge.preferredQualityCalls, ['hd720']);
        expect(saved, ['hd720']);
        expect(bridge.showControlsCalls, isEmpty);
        expect(find.byKey(const Key('youtube_quality_sheet')), findsNothing);
      },
    );

    testWidgets(
      'Open YouTube Controls fallback closes sheet and unlocks native controls',
      (tester) async {
        final bridge = _FakeDirectBridge();
        await pumpPlayer(tester, bridge: bridge);

        bridge.emitState(yt.PlayerState.playing);
        await tester.pump();

        await tester.tap(find.byKey(const Key('player_diagnostics_badge')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('quality_sheet_youtube_controls_button')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('youtube_quality_sheet')), findsNothing);
        expect(bridge.showControlsCalls, [true]);
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
      },
    );
  });

  group('Authoritative Direct Ad Detection', () {
    testWidgets(
      'drops overlay immediately on adState true, freezes progress, supports manual Done, and restores on false',
      (tester) async {
        final bridge = _FakeDirectBridge();
        await pumpPlayer(tester, bridge: bridge);

        bridge.emitState(yt.PlayerState.playing);
        bridge.emitPosition(const Duration(seconds: 90));
        await tester.pump(const Duration(seconds: 5));
        expect(
          PlaybackProgressService.instance.getResumePositionSync(
            matchId: 'match_direct',
            defaultOffsetSeconds: 60,
            matchDurationSeconds: 600,
            youtubeId: 'yt_direct',
          ),
          90,
        );
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );

        bridge.emitAdState(true);
        await tester.pump();
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );
        expect(find.text('Ad playing — click Skip in YouTube'), findsOneWidget);

        // Progress updates during ad must not overwrite match resume position (even past 5s save timer).
        bridge.emitPosition(const Duration(seconds: 120));
        await tester.pump(const Duration(seconds: 5));
        expect(
          PlaybackProgressService.instance.getResumePositionSync(
            matchId: 'match_direct',
            defaultOffsetSeconds: 60,
            matchDurationSeconds: 600,
            youtubeId: 'yt_direct',
          ),
          90,
        );

        // Manual Done dismisses pass-through while ad continues.
        await tester.tap(
          find.byKey(const Key('web_youtube_controls_done_button')),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );

        // Ad ends -> clears suppression so a subsequent ad passes through again.
        bridge.emitAdState(false);
        await tester.pump();
        await tester.pump();
        bridge.emitAdState(true);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsOneWidget,
        );

        bridge.emitAdState(false);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const Key('web_youtube_unlock_banner')),
          findsNothing,
        );
      },
    );
  });

  group('Android IFrame Preferred Quality Persistence', () {
    test('defaults to best and persists across cache reset', () async {
      final service = SettingsService.instance;
      final tempDir = Directory.systemTemp.createTempSync(
        'settings_android_quality_test_',
      );
      final tempFile = File('${tempDir.path}/test_settings.json');
      service.customSettingsPath = tempFile.path;
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
        service.customSettingsPath = null;
      });

      expect(await service.loadAndroidIframePreferredQuality(), 'best');
      expect(service.getSynchronousAndroidIframePreferredQuality(), 'best');

      await service.saveAndroidIframePreferredQuality('hd720');
      expect(await service.loadAndroidIframePreferredQuality(), 'hd720');
      expect(service.getSynchronousAndroidIframePreferredQuality(), 'hd720');

      service.customSettingsPath = tempFile.path;
      expect(await service.loadAndroidIframePreferredQuality(), 'hd720');
    });
  });
}
