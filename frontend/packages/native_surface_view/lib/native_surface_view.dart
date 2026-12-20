import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

typedef OnSurfaceCreatedCallback = void Function(int wid);
typedef OnSurfaceChangedCallback = void Function(int width, int height);
typedef OnSurfaceDestroyedCallback = FutureOr<void> Function();

class _ConfigShim {
  const _ConfigShim();
  String get vo => "gpu";
}

class NativeSurfaceView extends StatefulWidget {
  final Player? player;
  final dynamic controls;
  final OnSurfaceCreatedCallback onSurfaceCreated;
  final OnSurfaceChangedCallback? onSurfaceChanged;
  final OnSurfaceDestroyedCallback? onSurfaceDestroyed;

  @visibleForTesting
  static bool? isAndroidOverride;

  const NativeSurfaceView({
    super.key,
    this.player,
    dynamic controller,
    this.controls,
    required this.onSurfaceCreated,
    this.onSurfaceChanged,
    this.onSurfaceDestroyed,
  });

  dynamic get controller => this;
  dynamic get configuration => const _ConfigShim();

  @override
  State<NativeSurfaceView> createState() => _NativeSurfaceViewState();
}

class _NativeSurfaceViewState extends State<NativeSurfaceView> {
  MethodChannel? _channel;
  int? _lastNotifiedWid;

  void _notifyCreatedIfNew(dynamic raw) {
    if (raw is! num || raw == 0) return;
    final wid = raw.toInt();
    if (_lastNotifiedWid == wid) return;
    _lastNotifiedWid = wid;
    widget.onSurfaceCreated(wid);
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    _channel = null;
    super.dispose();
  }

  void _onPlatformViewCreated(int id) async {
    _channel = MethodChannel('wtt_native_surface_$id');
    _channel?.setMethodCallHandler((call) async {
      if (call.method == 'onSurfaceCreated') {
        _notifyCreatedIfNew((call.arguments as Map)['wid']);
      } else if (call.method == 'onSurfaceChanged') {
        final w = (call.arguments as Map)['width'] as int;
        final h = (call.arguments as Map)['height'] as int;
        widget.onSurfaceChanged?.call(w, h);
      } else if (call.method == 'onSurfaceDestroyed') {
        _lastNotifiedWid = null;
        await widget.onSurfaceDestroyed?.call();
      }
    });

    try {
      final dynamic raw = await _channel?.invokeMethod('getWid');
      if (!mounted) return;
      _notifyCreatedIfNew(raw);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!(NativeSurfaceView.isAndroidOverride ?? Platform.isAndroid)) {
      return const SizedBox.shrink();
    }

    const viewType = 'wtt_native_surface_view';

    return PlatformViewLink(
      viewType: viewType,
      surfaceFactory: (BuildContext context, PlatformViewController controller) {
        return AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        );
      },
      onCreatePlatformView: (PlatformViewCreationParams params) {
        return PlatformViewsService.initSurfaceAndroidView(
          id: params.id,
          viewType: viewType,
          layoutDirection: TextDirection.ltr,
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        )
          ..addOnPlatformViewCreatedListener((id) {
            params.onPlatformViewCreated(id);
            _onPlatformViewCreated(id);
          })
          ..create();
      },
    );
  }
}
