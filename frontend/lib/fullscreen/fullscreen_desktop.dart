import 'dart:io';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

bool _isMobileFullscreen = false;

bool get isBrowserFullscreen => false;

void toggleFullscreen(
  void Function(bool isFullscreen) onStateChanged, {
  bool? currentFullscreen,
}) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    _isMobileFullscreen = !(currentFullscreen ?? _isMobileFullscreen);
    onStateChanged(_isMobileFullscreen);
    return;
  }
  if (Platform.isAndroid || Platform.isIOS) {
    _isMobileFullscreen = !(currentFullscreen ?? _isMobileFullscreen);
    if (_isMobileFullscreen) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    onStateChanged(_isMobileFullscreen);
    return;
  }
  try {
    final isFullScreen = await windowManager.isFullScreen();
    await windowManager.setFullScreen(!isFullScreen);
    onStateChanged(!isFullScreen);
  } catch (_) {
    _isMobileFullscreen = !(currentFullscreen ?? _isMobileFullscreen);
    onStateChanged(_isMobileFullscreen);
  }
}

void exitFullscreen(void Function(bool isFullscreen) onStateChanged) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) {
    _isMobileFullscreen = false;
    onStateChanged(false);
    return;
  }
  if (Platform.isAndroid || Platform.isIOS) {
    _isMobileFullscreen = false;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    onStateChanged(false);
    return;
  }
  try {
    await windowManager.setFullScreen(false);
  } catch (_) {
    // Fallback below still exits in-app fullscreen layout.
  }
  _isMobileFullscreen = false;
  onStateChanged(false);
}

void attachFullscreenListener(void Function(bool isFullscreen) onChanged) {}

void detachFullscreenListener() {}

void registerGlobalHotkey(void Function() onToggle) {
  // Desktop native hotkeys are handled via Flutter's Shortcuts/HardwareKeyboard.
}
