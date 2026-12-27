import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';

@JS('document')
external _JsDocument get _document;

extension type _JsDocument(JSObject _) implements JSObject {
  external JSObject? get fullscreenElement;
  external _JsElement? get documentElement;
  external JSPromise<JSAny?>? exitFullscreen();
  external void addEventListener(String type, JSFunction listener);
  external void removeEventListener(String type, JSFunction listener);
}

extension type _JsElement(JSObject _) implements JSObject {
  external JSPromise<JSAny?>? requestFullscreen();
}

bool _browserFullscreenUnavailable = false;
int _fullscreenRequestGen = 0;
bool? _pendingIntent;
JSFunction? _fullscreenChangeListener;

bool get isBrowserFullscreen => _document.fullscreenElement != null;

void _tryExitBrowserFullscreen() {
  if (!isBrowserFullscreen) return;
  try {
    final promise = _document.exitFullscreen();
    if (promise != null) {
      unawaited(
        promise.toDart.catchError((Object error) {
          debugPrint('[WTT_WEB_FULLSCREEN] exitFullscreen rejected: $error');
          return null;
        }),
      );
    }
  } catch (error) {
    debugPrint('[WTT_WEB_FULLSCREEN] exitFullscreen threw: $error');
  }
}

void toggleFullscreen(
  void Function(bool isFullscreen) onStateChanged, {
  bool? currentFullscreen,
}) {
  if (isBrowserFullscreen || _pendingIntent == true) {
    exitFullscreen(onStateChanged);
    return;
  }

  // If the browser denied/lacks requestFullscreen, allow toggling back out of in-app fullscreen.
  if (_browserFullscreenUnavailable && (currentFullscreen ?? false)) {
    exitFullscreen(onStateChanged);
    return;
  }

  final gen = ++_fullscreenRequestGen;
  _pendingIntent = true;

  try {
    final docEl = _document.documentElement;
    if (docEl == null) {
      _browserFullscreenUnavailable = true;
      _pendingIntent = null;
    } else {
      final promise = docEl.requestFullscreen();
      if (promise == null) {
        _browserFullscreenUnavailable = true;
        _pendingIntent = null;
      } else {
        unawaited(
          promise.toDart
              .then<void>((_) {
                if (gen != _fullscreenRequestGen) return;
                if (_pendingIntent == false) {
                  _tryExitBrowserFullscreen();
                  if (!isBrowserFullscreen) _pendingIntent = null;
                }
              })
              .catchError((Object error) {
                debugPrint(
                  '[WTT_WEB_FULLSCREEN] requestFullscreen rejected: $error',
                );
                if (gen != _fullscreenRequestGen) return;
                _browserFullscreenUnavailable = true;
                _pendingIntent = null;
              }),
        );
      }
    }
  } catch (error) {
    debugPrint('[WTT_WEB_FULLSCREEN] requestFullscreen threw: $error');
    if (gen == _fullscreenRequestGen) {
      _browserFullscreenUnavailable = true;
      _pendingIntent = null;
    }
  }
  onStateChanged(true);
}

void exitFullscreen(void Function(bool isFullscreen) onStateChanged) {
  final hadActiveOrPending = _pendingIntent == true || isBrowserFullscreen;
  _fullscreenRequestGen++;
  _pendingIntent = hadActiveOrPending ? false : null;
  _tryExitBrowserFullscreen();
  _browserFullscreenUnavailable = false;
  onStateChanged(false);
}

void attachFullscreenListener(void Function(bool isFullscreen) onChanged) {
  detachFullscreenListener();
  _fullscreenChangeListener = (JSAny? _) {
    final active = isBrowserFullscreen;
    // If Escape/Back already exited before requestFullscreen settled, undo the late entry.
    if (active && _pendingIntent == false) {
      _tryExitBrowserFullscreen();
      return;
    }
    _pendingIntent = null;
    if (active) _browserFullscreenUnavailable = false;
    onChanged(active);
  }.toJS;
  _document.addEventListener('fullscreenchange', _fullscreenChangeListener!);
}

void detachFullscreenListener() {
  final listener = _fullscreenChangeListener;
  if (listener != null) {
    _document.removeEventListener('fullscreenchange', listener);
    _fullscreenChangeListener = null;
  }
}

void registerGlobalHotkey(void Function() onToggle) {
  // Web hotkeys are handled by MainScreen's HardwareKeyboard listener.
}
