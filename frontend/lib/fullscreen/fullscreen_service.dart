import 'fullscreen_desktop.dart'
    if (dart.library.js_interop) 'fullscreen_web.dart'
    as impl;

abstract class FullscreenService {
  static bool get isBrowserFullscreen => impl.isBrowserFullscreen;

  static void toggleFullscreen(
    void Function(bool isFullscreen) onStateChanged, {
    bool? currentFullscreen,
  }) {
    impl.toggleFullscreen(onStateChanged, currentFullscreen: currentFullscreen);
  }

  static void exitFullscreen(void Function(bool isFullscreen) onStateChanged) {
    impl.exitFullscreen(onStateChanged);
  }

  static void attachFullscreenListener(
    void Function(bool isFullscreen) onChanged,
  ) {
    impl.attachFullscreenListener(onChanged);
  }

  static void detachFullscreenListener() {
    impl.detachFullscreenListener();
  }

  static void registerGlobalHotkey(void Function() onToggle) {
    impl.registerGlobalHotkey(onToggle);
  }
}
