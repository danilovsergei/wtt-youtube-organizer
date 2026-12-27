import 'dart:async';
import 'dart:js_interop';

@JS('window')
external _JsWindow get _window;

extension type _JsWindow(JSObject _) implements JSObject {
  external _JsLocation get location;
  external void addEventListener(String type, JSFunction listener);
  external void removeEventListener(String type, JSFunction listener);
}

extension type _JsLocation(JSObject _) implements JSObject {
  external String get origin;
}

extension type _JsMessageEvent(JSObject _) implements JSObject {
  external JSAny? get data;
  external String? get origin;
}

/// Streams raw JSON postMessage payloads emitted by the YouTube IFrame API.
/// `youtube_player_iframe_web` loads `player.html` via `srcdoc` (parent origin)
/// with a `data:` URI fallback (opaque `'null'` origin), so we accept only
/// those two origins and enforce exact `playerId` ownership in
/// `parseWebIframeMessage`.
Stream<String> watchWebIframeMessages() {
  JSFunction? listener;
  late final StreamController<String> controller;
  controller = StreamController<String>(
    onListen: () {
      final pageOrigin = _window.location.origin;
      listener = (JSAny? rawEvent) {
        if (rawEvent == null || !rawEvent.isA<JSObject>()) return;
        final event = _JsMessageEvent(rawEvent as JSObject);
        final origin = event.origin;
        if (origin != pageOrigin && origin != 'null') return;
        final data = event.data;
        if (data == null || !data.isA<JSString>()) return;
        final text = (data as JSString).toDart;
        if (text.isNotEmpty && !controller.isClosed) {
          controller.add(text);
        }
      }.toJS;
      _window.addEventListener('message', listener!);
    },
    onCancel: () {
      if (listener != null) {
        _window.removeEventListener('message', listener!);
        listener = null;
      }
    },
  );
  return controller.stream;
}
