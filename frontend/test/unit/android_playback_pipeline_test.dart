import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/video/android_playback_pipeline.dart';
import 'package:flutter_app/video/player_lifecycle_coordinator.dart';

void main() {
  group('AndroidPlaybackPipeline Enum Tests', () {
    test('defines expected MPV properties and fallback policy for each pipeline', () {
      expect(AndroidPlaybackPipeline.directSurface.id, 'direct_surface');
      expect(AndroidPlaybackPipeline.directSurface.vo, 'mediacodec_embed');
      expect(AndroidPlaybackPipeline.directSurface.hwdec, 'mediacodec');
      expect(AndroidPlaybackPipeline.directSurface.supportsAutomaticFallback, isTrue);

      expect(AndroidPlaybackPipeline.gpuCopy.id, 'gpu_copy');
      expect(AndroidPlaybackPipeline.gpuCopy.vo, 'gpu');
      expect(AndroidPlaybackPipeline.gpuCopy.hwdec, 'mediacodec-copy');
      expect(AndroidPlaybackPipeline.gpuCopy.supportsAutomaticFallback, isFalse);
    });
  });

  group('computeVideoAspectRatio Tests', () {
    test('prefers finite positive aspect over display dimensions and raw dimensions', () {
      expect(
        computeVideoAspectRatio(
          aspect: 2.39,
          displayWidth: 1920,
          displayHeight: 1080,
          width: 1280,
          height: 720,
        ),
        closeTo(2.39, 0.0001),
      );
    });

    test('falls back to dw/dh when aspect is null, zero, negative, or non-finite', () {
      expect(
        computeVideoAspectRatio(aspect: null, displayWidth: 1440, displayHeight: 1080, width: 720, height: 480),
        closeTo(4 / 3, 0.0001),
      );
      expect(
        computeVideoAspectRatio(aspect: 0, displayWidth: 1440, displayHeight: 1080),
        closeTo(4 / 3, 0.0001),
      );
      expect(
        computeVideoAspectRatio(aspect: -1.5, displayWidth: 1440, displayHeight: 1080),
        closeTo(4 / 3, 0.0001),
      );
      expect(
        computeVideoAspectRatio(aspect: double.nan, displayWidth: 1440, displayHeight: 1080),
        closeTo(4 / 3, 0.0001),
      );
      expect(
        computeVideoAspectRatio(aspect: double.infinity, displayWidth: 1440, displayHeight: 1080),
        closeTo(4 / 3, 0.0001),
      );
    });

    test('falls back to w/h and swaps dimensions for 90/270 degree rotation', () {
      expect(
        computeVideoAspectRatio(width: 1920, height: 1080, rotate: 0),
        closeTo(16 / 9, 0.0001),
      );
      expect(
        computeVideoAspectRatio(width: 1920, height: 1080, rotate: 90),
        closeTo(9 / 16, 0.0001),
      );
      expect(
        computeVideoAspectRatio(width: 1920, height: 1080, rotate: 270),
        closeTo(9 / 16, 0.0001),
      );
    });

    test('clamps extreme aspect ratios to [0.25, 4.0]', () {
      expect(computeVideoAspectRatio(aspect: 0.05), 0.25);
      expect(computeVideoAspectRatio(aspect: 10.0), 4.0);
    });

    test('returns fallback 16/9 when all inputs are missing or invalid', () {
      expect(computeVideoAspectRatio(), closeTo(16 / 9, 0.0001));
      expect(computeVideoAspectRatio(width: 0, height: 0), closeTo(16 / 9, 0.0001));
      expect(computeVideoAspectRatio(width: -1920, height: 1080), closeTo(16 / 9, 0.0001));
      expect(computeVideoAspectRatio(displayWidth: 0, displayHeight: 1080), closeTo(16 / 9, 0.0001));
    });
  });

  group('AndroidPlaybackPipeline.isDirectSurfaceFailureLog Tests', () {
    test('detects real libmpv.so direct surface failure logs', () {
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'cplayer',
          'Error opening/initializing the selected video_out (--vo) device.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'cplayer',
          'Could not initialize video chain.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vd',
          'Using software decoding.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vd',
          'Software decoding fallback is disabled.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vo/mediacodec_embed',
          'Failed to initialize surface renderer',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vo/mediacodec_embed',
          'Error configuring MediaCodec output',
        ),
        isTrue,
      );
    });

    test('ignores healthy playback logs and unrelated errors', () {
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vd',
          'Using hardware decoding (mediacodec).',
        ),
        isFalse,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'cplayer',
          'VO: [mediacodec_embed] 1920x1080 mediacodec',
        ),
        isFalse,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'ffmpeg',
          'HTTP error 403 Forbidden',
        ),
        isFalse,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vo/gpu',
          'Using FBO format rgba16f.',
        ),
        isFalse,
      );
    });
  });

  group('AndroidPlaybackPipeline.formatDiagnosticsBadge Tests', () {
    test('formats live MPV values accurately including SW mode and normalized codecs', () {
      final info1 = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: 'mediacodec',
        currentVo: 'mediacodec_embed',
        videoCodec: 'h264 (High)',
        droppedFrames: 3,
      );
      expect(info1.codecLabel, 'H264');
      expect(info1.decoderLabel, 'HW: mediacodec');
      expect(info1.voLabel, 'vo: mediacodec_embed');
      expect(info1.dropsLabel, '3 drops');

      final info2 = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.gpuCopy,
        hwdecCurrent: 'mediacodec-copy',
        currentVo: 'gpu',
        videoCodec: 'vp9',
        droppedFrames: 0,
      );
      expect(info2.codecLabel, 'VP9');
      expect(info2.decoderLabel, 'HW: mediacodec-copy');
      expect(info2.voLabel, 'vo: gpu');
      expect(info2.dropsLabel, '0 drops');

      final info3 = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: 'no',
        currentVo: 'gpu',
        videoCodec: 'av1',
        droppedFrames: 12,
      );
      expect(info3.codecLabel, 'AV1');
      expect(info3.decoderLabel, 'SW');
      expect(info3.voLabel, 'vo: gpu');
      expect(info3.dropsLabel, '12 drops');
    });

    test('falls back to configured pipeline primary hwdec and vo when live properties are empty', () {
      final info = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: '',
        currentVo: null,
        videoCodec: null,
        droppedFrames: 0,
      );
      expect(info.codecLabel, 'H264');
      expect(info.decoderLabel, 'HW: mediacodec');
      expect(info.voLabel, 'vo: mediacodec_embed');
      expect(info.dropsLabel, '0 drops');
    });
  });

  group('PlayerLifecycleCoordinator Pipeline & Fallback Switching Tests', () {
    test('directSurface emits hwdec=mediacodec before vo=mediacodec_embed', () async {
      final ops = <String>[];
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        pipelineProvider: () => AndroidPlaybackPipeline.directSurface,
        setProperty: (key, value) async => ops.add('set:$key=$value'),
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      await coordinator.onSurfaceCreated(101);
      expect(ops, [
        'set:android-surface-size=1920x1080',
        'set:wid=101',
        'set:hwdec=mediacodec',
        'set:hwdec-codecs=all',
        'set:vo=mediacodec_embed',
        'set:vid=auto',
      ]);
    });

    test('reapplyPipeline emits vo=null before switching directSurface -> gpuCopy and skips no-op/background/desktop', () async {
      final ops = <String>[];
      var activePipeline = AndroidPlaybackPipeline.directSurface;
      var androidMode = true;
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => androidMode,
        isPlayingProvider: () => false,
        pipelineProvider: () => activePipeline,
        setProperty: (key, value) async => ops.add('set:$key=$value'),
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      await coordinator.onSurfaceCreated(909);
      ops.clear();

      await coordinator.reapplyPipeline();
      expect(ops, isEmpty);

      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      await coordinator.reapplyPipeline();
      expect(ops.first, 'set:vo=null');
      expect(ops, [
        'set:vo=null',
        'set:android-surface-size=1920x1080',
        'set:wid=909',
        'set:hwdec=mediacodec-copy',
        'set:hwdec-codecs=all',
        'set:vo=gpu',
        'set:vid=auto',
      ]);

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      ops.clear();
      activePipeline = AndroidPlaybackPipeline.directSurface;
      await coordinator.reapplyPipeline();
      expect(ops, isEmpty);

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      androidMode = false;
      ops.clear();
      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      await coordinator.reapplyPipeline();
      expect(ops, isEmpty);
    });

    test('ensureSurfaceAttached re-attaches with vo=null first when pipeline changed', () async {
      final ops = <String>[];
      var activePipeline = AndroidPlaybackPipeline.directSurface;
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        pipelineProvider: () => activePipeline,
        setProperty: (key, value) async => ops.add('set:$key=$value'),
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      await coordinator.onSurfaceCreated(606);
      ops.clear();

      await coordinator.ensureSurfaceAttached();
      expect(ops, isEmpty);

      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      await coordinator.ensureSurfaceAttached();
      expect(ops, [
        'set:vo=null',
        'set:android-surface-size=1920x1080',
        'set:wid=606',
        'set:hwdec=mediacodec-copy',
        'set:hwdec-codecs=all',
        'set:vo=gpu',
        'set:vid=auto',
      ]);
    });

    test('partial failure after vo=null clears applied state so switching back reattaches cleanly', () async {
      final ops = <String>[];
      var activePipeline = AndroidPlaybackPipeline.directSurface;
      var failNextGpuVo = true;
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        pipelineProvider: () => activePipeline,
        setProperty: (key, value) async {
          if (failNextGpuVo && key == 'vo' && value == 'gpu') {
            failNextGpuVo = false;
            throw StateError('transient VO switch error');
          }
          ops.add('set:$key=$value');
        },
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      await coordinator.onSurfaceCreated(515);
      ops.clear();

      // Switch to gpuCopy fails right after vo=null succeeded
      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      await expectLater(coordinator.reapplyPipeline(), throwsA(isA<StateError>()));
      expect(ops.first, 'set:vo=null');

      // Switching back to directSurface MUST reattach instead of assuming it is still active
      ops.clear();
      activePipeline = AndroidPlaybackPipeline.directSurface;
      await coordinator.reapplyPipeline();
      expect(ops, [
        'set:android-surface-size=1920x1080',
        'set:wid=515',
        'set:hwdec=mediacodec',
        'set:hwdec-codecs=all',
        'set:vo=mediacodec_embed',
        'set:vid=auto',
      ]);
    });

    test('formatDiagnosticsBadge handles desktop defaults, negative drops, and codec normalization', () {
      final desktopDefault = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        isAndroid: false,
      );
      expect(desktopDefault.decoderLabel, 'HW: auto');
      expect(desktopDefault.voLabel, 'vo: gpu');
      expect(desktopDefault.dropsLabel, '0 drops');

      final desktopLive = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: 'vulkan-copy',
        currentVo: 'libmpv',
        videoCodec: 'h265 (Main)',
        droppedFrames: -5,
        isAndroid: false,
      );
      expect(desktopLive.codecLabel, 'HEVC');
      expect(desktopLive.decoderLabel, 'HW: vulkan-copy');
      expect(desktopLive.voLabel, 'vo: libmpv');
      expect(desktopLive.dropsLabel, '0 drops');

      expect(
        AndroidPlaybackPipeline.formatDiagnosticsBadge(
          configuredPipeline: AndroidPlaybackPipeline.directSurface,
          videoCodec: 'av01',
        ).codecLabel,
        'AV1',
      );
      expect(
        AndroidPlaybackPipeline.formatDiagnosticsBadge(
          configuredPipeline: AndroidPlaybackPipeline.directSurface,
          videoCodec: 'mpeg2video (Main)',
        ).codecLabel,
        'MPEG2VIDEO',
      );
    });

    test('isDirectSurfaceFailureLog handles empty/whitespace and mixed-case input', () {
      expect(AndroidPlaybackPipeline.isDirectSurfaceFailureLog('', ''), isFalse);
      expect(AndroidPlaybackPipeline.isDirectSurfaceFailureLog('   ', '   '), isFalse);
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'VO/MEDIACODEC_EMBED',
          'Surface ERROR during reconfig',
        ),
        isTrue,
      );
    });

    test('computeVideoAspectRatio handles negative and 180-degree rotations', () {
      expect(
        computeVideoAspectRatio(width: 1920, height: 1080, rotate: -90),
        closeTo(9 / 16, 0.0001),
      );
      expect(
        computeVideoAspectRatio(width: 1920, height: 1080, rotate: 180),
        closeTo(16 / 9, 0.0001),
      );
    });

    test('aborts re-attach when backgrounded or disposed while awaiting vo=null', () async {
      final ops = <String>[];
      final voNullStarted = Completer<void>();
      final voNullGate = Completer<void>();
      var gateVoNull = false;
      var activePipeline = AndroidPlaybackPipeline.directSurface;
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        pipelineProvider: () => activePipeline,
        setProperty: (key, value) async {
          ops.add('set:$key=$value');
          if (gateVoNull && key == 'vo' && value == 'null') {
            gateVoNull = false;
            voNullStarted.complete();
            await voNullGate.future;
          }
        },
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      await coordinator.onSurfaceCreated(313);
      ops.clear();

      gateVoNull = true;
      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      final reapplyFuture = coordinator.reapplyPipeline();
      await voNullStarted.future;
      // Background while vo=null is genuinely in flight
      final pauseFuture = coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      voNullGate.complete();
      await Future.wait([reapplyFuture, pauseFuture]);

      expect(ops, ['set:vo=null']);
    });

    test('aborts re-attach when surface is destroyed or coordinator is disposed while awaiting vo=null', () async {
      final ops = <String>[];
      var voNullStarted = Completer<void>();
      var voNullGate = Completer<void>();
      var gateVoNull = false;
      var activePipeline = AndroidPlaybackPipeline.directSurface;
      final coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        pipelineProvider: () => activePipeline,
        setProperty: (key, value) async {
          ops.add('set:$key=$value');
          if (gateVoNull && key == 'vo' && value == 'null') {
            gateVoNull = false;
            voNullStarted.complete();
            await voNullGate.future;
          }
        },
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () {},
        onDisableScreenLock: () {},
        onStartTimers: () {},
        onStopTimers: () {},
      );

      // Destroy surface while vo=null is in flight -> must NOT reattach destroyed wid
      await coordinator.onSurfaceCreated(414);
      ops.clear();
      gateVoNull = true;
      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      final reapplyOnDestroy = coordinator.reapplyPipeline();
      await voNullStarted.future;
      final destroyFuture = coordinator.onSurfaceDestroyed();
      voNullGate.complete();
      await Future.wait([reapplyOnDestroy, destroyFuture]);
      expect(ops, ['set:vo=null']);

      // Dispose while vo=null is in flight -> must NOT reattach after dispose
      voNullStarted = Completer<void>();
      voNullGate = Completer<void>();
      activePipeline = AndroidPlaybackPipeline.directSurface;
      await coordinator.onSurfaceCreated(415);
      ops.clear();
      gateVoNull = true;
      activePipeline = AndroidPlaybackPipeline.gpuCopy;
      final reapplyOnDispose = coordinator.reapplyPipeline();
      await voNullStarted.future;
      coordinator.dispose();
      voNullGate.complete();
      await reapplyOnDispose;
      expect(ops, ['set:vo=null']);
    });
  });
}
