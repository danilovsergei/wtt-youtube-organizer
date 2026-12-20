import 'dart:async';
import 'package:flutter/widgets.dart';
import 'android_playback_pipeline.dart';

typedef SetPlayerPropertyFn = Future<void> Function(String key, String value);
typedef VoidAsyncFn = Future<void> Function();

/// Coordinates Android native surface attach/detach and periodic timer/wakelock
/// lifecycles so background transitions cannot deadlock libmpv or trigger binder spam.
class PlayerLifecycleCoordinator {
  final bool Function() isAndroidProvider;
  final bool Function() isPlayingProvider;
  final AndroidPlaybackPipeline Function()? pipelineProvider;
  final SetPlayerPropertyFn setProperty;
  final VoidAsyncFn pausePlayer;
  final VoidCallback onSaveProgress;
  final VoidCallback onDisableScreenLock;
  final VoidCallback onStartTimers;
  final VoidCallback onStopTimers;
  final void Function(String message)? logger;

  int? _nativeSurfaceWid;
  int? _appliedSurfaceWid;
  AndroidPlaybackPipeline? _appliedPipeline;
  bool _isBackgrounded = false;
  int _backgroundEpoch = 0;
  bool _disposed = false;
  int _surfaceWidth = 1920;
  int _surfaceHeight = 1080;
  Future<void> _opChain = Future<void>.value();

  PlayerLifecycleCoordinator({
    required this.isAndroidProvider,
    required this.isPlayingProvider,
    this.pipelineProvider,
    required this.setProperty,
    required this.pausePlayer,
    required this.onSaveProgress,
    required this.onDisableScreenLock,
    required this.onStartTimers,
    required this.onStopTimers,
    this.logger,
  });

  int? get nativeSurfaceWid => _nativeSurfaceWid;
  int? get appliedSurfaceWid => _appliedSurfaceWid;
  bool get isBackgrounded => _isBackgrounded;
  int get backgroundEpoch => _backgroundEpoch;

  void dispose() {
    _disposed = true;
  }

  static bool shouldLogPlaybackClock({
    required bool isPlaying,
    required bool isLoading,
    required bool isBuffering,
  }) =>
      isPlaying || isLoading || isBuffering;

  Future<void> _serialize(Future<void> Function() task) {
    if (_disposed) return Future<void>.value();
    final next = _opChain.then((_) async {
      if (_disposed) return;
      await task();
    });
    _opChain = next.catchError((_) {});
    return next;
  }

  Future<void> _attachSurfaceLocked(int wid) async {
    if (_disposed || _isBackgrounded) return;
    final provider = pipelineProvider;
    if (provider == null) {
      if (_appliedSurfaceWid == wid) return;
      await setProperty('android-surface-size', '${_surfaceWidth}x$_surfaceHeight');
      await setProperty('wid', wid.toString());
      await setProperty('vo', 'gpu');
      await setProperty('hwdec', 'auto');
      await setProperty('hwdec-codecs', 'all');
      await setProperty('vid', 'auto');
      _appliedSurfaceWid = wid;
      logger?.call('[LIFECYCLE] Attached surface wid=$wid (${_surfaceWidth}x$_surfaceHeight)');
      return;
    }

    final pipeline = provider();
    if (_appliedSurfaceWid == wid && _appliedPipeline == pipeline) return;
    if (_appliedSurfaceWid != null &&
        (_appliedSurfaceWid != wid || _appliedPipeline != pipeline)) {
      // Disconnect the previous Surface producer (MediaCodec vs EGL) before attaching the new VO.
      await setProperty('vo', 'null');
      _appliedSurfaceWid = null;
      _appliedPipeline = null;
      if (_disposed || _isBackgrounded || _nativeSurfaceWid != wid) return;
    }
    await setProperty('android-surface-size', '${_surfaceWidth}x$_surfaceHeight');
    await setProperty('wid', wid.toString());
    await setProperty('hwdec', pipeline.hwdec);
    await setProperty('hwdec-codecs', 'all');
    await setProperty('vo', pipeline.vo);
    await setProperty('vid', 'auto');
    _appliedSurfaceWid = wid;
    _appliedPipeline = pipeline;
    logger?.call(
      '[LIFECYCLE] Attached surface wid=$wid (${_surfaceWidth}x$_surfaceHeight, vo=${pipeline.vo}, hwdec=${pipeline.hwdec})',
    );
  }

  Future<void> _detachSurfaceLocked() async {
    if (_disposed) return;
    if (isPlayingProvider()) {
      await pausePlayer();
    }
    if (_disposed || _appliedSurfaceWid == null) return;
    // Clear vo before wid so vo_gpu releases ANativeWindow before Java deletes the global ref.
    await setProperty('vo', 'null');
    await setProperty('wid', '0');
    _appliedSurfaceWid = null;
    _appliedPipeline = null;
    logger?.call('[LIFECYCLE] Detached surface vo=null, wid=0');
  }

  Future<void> onSurfaceCreated(int wid) {
    if (_disposed || wid <= 0) return Future<void>.value();
    _nativeSurfaceWid = wid;
    if (_isBackgrounded) {
      return Future<void>.value();
    }
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _isBackgrounded || currentWid == null || currentWid <= 0) return;
      await _attachSurfaceLocked(currentWid);
    });
  }

  void onSurfaceChanged(int width, int height) {
    if (width > 0) _surfaceWidth = width;
    if (height > 0) _surfaceHeight = height;
    // Zero FFI calls here: vo_gpu handles window dimensions and resizing synchronously
    // on the Flutter UI thread risks deadlocking on the MPV render lock.
  }

  Future<void> onSurfaceDestroyed() {
    if (_disposed) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      await _detachSurfaceLocked();
    });
  }

  Future<void> ensureSurfaceAttached() {
    if (_disposed || _isBackgrounded || _nativeSurfaceWid == null) {
      return Future<void>.value();
    }
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _isBackgrounded || currentWid == null) return;
      await _attachSurfaceLocked(currentWid);
    });
  }

  Future<void> reapplyPipeline() {
    if (_disposed || _isBackgrounded || !isAndroidProvider() || pipelineProvider == null) {
      return Future<void>.value();
    }
    return ensureSurfaceAttached();
  }

  Future<void> onAppLifecycleStateChanged(AppLifecycleState state) {
    if (_disposed) return Future<void>.value();
    if (state == AppLifecycleState.inactive) {
      onSaveProgress();
      return Future<void>.value();
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isBackgrounded = true;
      _backgroundEpoch++;
      onSaveProgress();
      onDisableScreenLock();
      onStopTimers();
      return _serialize(() async {
        if (isAndroidProvider()) {
          await _detachSurfaceLocked();
        } else if (isPlayingProvider()) {
          await pausePlayer();
        }
      });
    }

    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
      onStartTimers();
      return _serialize(() async {
        final wid = _nativeSurfaceWid;
        if (isAndroidProvider() && wid != null) {
          await _attachSurfaceLocked(wid);
        }
      });
    }

    return Future<void>.value();
  }
}
