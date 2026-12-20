import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_app/video/player_lifecycle_coordinator.dart';

void main() {
  group('PlayerLifecycleCoordinator Unit Tests', () {
    late List<String> ops;
    late bool playing;
    late bool isAndroid;
    late int saveCalls;
    late int pauseCalls;
    late int disableLockCalls;
    late int startTimersCalls;
    late int stopTimersCalls;
    late PlayerLifecycleCoordinator coordinator;

    setUp(() {
      ops = [];
      playing = false;
      isAndroid = true;
      saveCalls = 0;
      pauseCalls = 0;
      disableLockCalls = 0;
      startTimersCalls = 0;
      stopTimersCalls = 0;

      coordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => isAndroid,
        isPlayingProvider: () => playing,
        setProperty: (key, value) async {
          ops.add('set:$key=$value');
        },
        pausePlayer: () async {
          pauseCalls++;
          playing = false;
          ops.add('pause');
        },
        onSaveProgress: () {
          saveCalls++;
          ops.add('save');
        },
        onDisableScreenLock: () {
          disableLockCalls++;
          ops.add('lock_disable');
        },
        onStartTimers: () {
          startTimersCalls++;
          ops.add('timers_start');
        },
        onStopTimers: () {
          stopTimersCalls++;
          ops.add('timers_stop');
        },
      );
    });

    test('deduplicates duplicate onSurfaceCreated calls for same wid and ignores invalid wid', () async {
      await coordinator.onSurfaceCreated(0);
      await coordinator.onSurfaceCreated(-1);
      expect(ops, isEmpty);

      await coordinator.onSurfaceCreated(101);
      expect(ops, [
        'set:android-surface-size=1920x1080',
        'set:wid=101',
        'set:vo=gpu',
        'set:hwdec=auto',
        'set:hwdec-codecs=all',
        'set:vid=auto',
      ]);

      ops.clear();
      await coordinator.onSurfaceCreated(101);
      expect(ops, isEmpty, reason: 'Duplicate wid (e.g., onSurfaceCreated + getWid) must be a no-op');
    });

    test('onSurfaceDestroyed pauses playing video and detaches vo=null before wid=0 exactly once', () async {
      await coordinator.onSurfaceCreated(101);
      playing = true;
      ops.clear();

      await coordinator.onSurfaceDestroyed();
      expect(pauseCalls, 1);
      expect(ops, ['pause', 'set:vo=null', 'set:wid=0']);
      expect(ops.indexOf('set:vo=null'), lessThan(ops.indexOf('set:wid=0')));

      ops.clear();
      await coordinator.onSurfaceDestroyed();
      expect(ops, isEmpty, reason: 'Second onSurfaceDestroyed must be a no-op');

      await coordinator.onSurfaceCreated(202);
      expect(ops, containsAllInOrder(['set:wid=202', 'set:vo=gpu']));
    });

    test('onSurfaceChanged updates stored dimensions with zero FFI calls', () async {
      coordinator.onSurfaceChanged(1280, 720);
      expect(ops, isEmpty);

      await coordinator.onSurfaceCreated(55);
      expect(ops.first, 'set:android-surface-size=1280x720');
    });

    test('paused stops timers, disables screen lock, saves progress, pauses, and detaches surface on Android', () async {
      await coordinator.onSurfaceCreated(101);
      playing = true;
      ops.clear();

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(saveCalls, 1);
      expect(pauseCalls, 1);
      expect(disableLockCalls, 1);
      expect(stopTimersCalls, 1);
      expect(ops, [
        'save',
        'lock_disable',
        'timers_stop',
        'pause',
        'set:vo=null',
        'set:wid=0',
      ]);

      // Hidden/detached follow the same teardown path
      ops.clear();
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(stopTimersCalls, 2);
      expect(disableLockCalls, 2);
      expect(ops, isNot(contains('set:wid=0')), reason: 'Already detached surface is not detached twice');
    });

    test('inactive only saves progress and does not pause playback or detach surface', () async {
      await coordinator.onSurfaceCreated(101);
      playing = true;
      ops.clear();

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(saveCalls, 1);
      expect(pauseCalls, 0);
      expect(stopTimersCalls, 0);
      expect(ops, ['save']);
    });

    test('surfaceCreated while backgrounded defers attach until resumed, and resumed re-attaches without auto-playing', () async {
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      ops.clear();

      await coordinator.onSurfaceCreated(303);
      expect(ops, isEmpty, reason: 'Must not attach surface while backgrounded');

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(startTimersCalls, 1);
      expect(pauseCalls, 0);
      expect(ops, [
        'timers_start',
        'set:android-surface-size=1920x1080',
        'set:wid=303',
        'set:vo=gpu',
        'set:hwdec=auto',
        'set:hwdec-codecs=all',
        'set:vid=auto',
      ]);
    });

    test('ensureSurfaceAttached respects background state and skips already-attached wid', () async {
      await coordinator.onSurfaceCreated(404);
      ops.clear();

      await coordinator.ensureSurfaceAttached();
      expect(ops, isEmpty, reason: 'Already attached wid must not trigger duplicate FFI');

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coordinator.onSurfaceCreated(505);
      ops.clear();
      await coordinator.ensureSurfaceAttached();
      expect(ops, isEmpty, reason: 'Must not attach while backgrounded');

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      ops.clear();
      await coordinator.ensureSurfaceAttached();
      expect(ops, isEmpty, reason: 'Resumed already attached wid 505');
    });

    test('desktop paused stops timers and saves progress without Android surface detach', () async {
      isAndroid = false;
      playing = true;
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(saveCalls, 1);
      expect(pauseCalls, 1);
      expect(disableLockCalls, 1);
      expect(stopTimersCalls, 1);
      expect(ops, ['save', 'lock_disable', 'timers_stop', 'pause']);
    });

    test('shouldLogPlaybackClock skips idle logging when paused/not loading/not buffering', () {
      expect(
        PlayerLifecycleCoordinator.shouldLogPlaybackClock(
          isPlaying: false,
          isLoading: false,
          isBuffering: false,
        ),
        isFalse,
      );
      expect(
        PlayerLifecycleCoordinator.shouldLogPlaybackClock(
          isPlaying: true,
          isLoading: false,
          isBuffering: false,
        ),
        isTrue,
      );
      expect(
        PlayerLifecycleCoordinator.shouldLogPlaybackClock(
          isPlaying: false,
          isLoading: true,
          isBuffering: false,
        ),
        isTrue,
      );
      expect(
        PlayerLifecycleCoordinator.shouldLogPlaybackClock(
          isPlaying: false,
          isLoading: false,
          isBuffering: true,
        ),
        isTrue,
      );
    });

    test('concurrent paused -> resumed -> ensureSurfaceAttached waits for serialized detach and re-attaches cleanly', () async {
      final pauseGate = Completer<void>();
      var gateNextPause = false;
      final delayedCoordinator = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => playing,
        setProperty: (key, value) async {
          ops.add('set:$key=$value');
        },
        pausePlayer: () async {
          if (gateNextPause) {
            gateNextPause = false;
            await pauseGate.future;
          }
          playing = false;
          ops.add('pause');
        },
        onSaveProgress: () => ops.add('save'),
        onDisableScreenLock: () => ops.add('lock_disable'),
        onStartTimers: () => ops.add('timers_start'),
        onStopTimers: () => ops.add('timers_stop'),
      );

      await delayedCoordinator.onSurfaceCreated(777);
      playing = true;
      ops.clear();

      gateNextPause = true;
      final pauseFut = delayedCoordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      // While pausePlayer is still awaiting pauseGate, resume and call ensureSurfaceAttached immediately
      final resumeFut = delayedCoordinator.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      final ensureFut = delayedCoordinator.ensureSurfaceAttached();

      expect(ops, ['save', 'lock_disable', 'timers_stop', 'timers_start']);

      pauseGate.complete();
      await Future.wait([pauseFut, resumeFut, ensureFut]);

      // Detach (vo=null, wid=0) must finish before re-attaching wid=777, vo=gpu — and attach must run only once
      expect(ops.where((e) => e == 'set:wid=0').length, 1);
      expect(ops.where((e) => e == 'set:wid=777').length, 1);
      expect(ops.indexOf('set:wid=0'), lessThan(ops.indexOf('set:wid=777')));
    });

    test('dispose prevents queued and subsequent coordinator operations, and setProperty error does not poison queue', () async {
      var throwOnce = true;
      final resilient = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        setProperty: (key, value) async {
          if (throwOnce) {
            throwOnce = false;
            throw StateError('transient FFI error');
          }
          ops.add('set:$key=$value');
        },
        pausePlayer: () async => ops.add('pause'),
        onSaveProgress: () => ops.add('save'),
        onDisableScreenLock: () => ops.add('lock_disable'),
        onStartTimers: () => ops.add('timers_start'),
        onStopTimers: () => ops.add('timers_stop'),
      );

      await expectLater(resilient.onSurfaceCreated(10), throwsA(isA<StateError>()));
      // Queue recovers for next wid
      await resilient.onSurfaceCreated(11);
      expect(ops, contains('set:wid=11'));

      ops.clear();
      resilient.dispose();
      await resilient.onSurfaceCreated(12);
      await resilient.onSurfaceDestroyed();
      await resilient.onAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(ops, isEmpty);
    });

    test('backgroundEpoch increments on paused/hidden/detached even after quick resume', () async {
      final startEpoch = coordinator.backgroundEpoch;
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(coordinator.backgroundEpoch, startEpoch);

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(coordinator.isBackgrounded, isFalse);
      expect(coordinator.backgroundEpoch, startEpoch + 1);

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(coordinator.backgroundEpoch, startEpoch + 2);
      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.detached);
      expect(coordinator.backgroundEpoch, startEpoch + 3);
    });
  });
}
