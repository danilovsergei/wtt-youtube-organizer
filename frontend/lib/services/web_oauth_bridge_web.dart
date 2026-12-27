import 'dart:js_interop';

@JS('window.location')
external _JsLocation get _location;

@JS('window.history')
external _JsHistory get _history;

extension type _JsLocation(JSObject _) implements JSObject {
  external String get href;
  external String get origin;
  external String get pathname;
  external void assign(String url);
}

extension type _JsHistory(JSObject _) implements JSObject {
  external void replaceState(JSAny? data, String unused, String url);
}

Uri? getWebCurrentUri() => Uri.tryParse(_location.href);

String getWebOAuthRedirectUri() => '${_location.origin}${_location.pathname}';

void navigateWebToUrl(String url) {
  _location.assign(url);
}

void replaceWebUrl(String url) {
  final parsed = Uri.tryParse(url);
  if (parsed != null && parsed.origin == _location.origin) {
    final relative = StringBuffer(parsed.path.isEmpty ? '/' : parsed.path);
    if (parsed.hasQuery) {
      relative
        ..write('?')
        ..write(parsed.query);
    }
    if (parsed.hasFragment) {
      relative
        ..write('#')
        ..write(parsed.fragment);
    }
    _history.replaceState(null, '', relative.toString());
    return;
  }
  _history.replaceState(null, '', url);
}
