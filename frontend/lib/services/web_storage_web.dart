import 'dart:js_interop';

@JS('window.localStorage')
external _JsStorage? get _localStorage;

@JS('window.sessionStorage')
external _JsStorage? get _sessionStorage;

extension type _JsStorage(JSObject _) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
  external void removeItem(String key);
}

String? readWebStorage(String key) {
  try {
    return _localStorage?.getItem(key);
  } catch (_) {
    // Private browsing mode or blocked storage access.
    return null;
  }
}

bool writeWebStorage(String key, String value) {
  try {
    final storage = _localStorage;
    if (storage == null) return false;
    storage.setItem(key, value);
    return true;
  } catch (_) {
    // Private browsing mode or storage quota exceeded.
    return false;
  }
}

void removeWebStorage(String key) {
  try {
    _localStorage?.removeItem(key);
  } catch (_) {
    // Private browsing mode or blocked storage access.
  }
}

String? readSessionStorage(String key) {
  try {
    return _sessionStorage?.getItem(key);
  } catch (_) {
    // Private browsing mode or blocked storage access.
    return null;
  }
}

bool writeSessionStorage(String key, String value) {
  try {
    final storage = _sessionStorage;
    if (storage == null) return false;
    storage.setItem(key, value);
    return true;
  } catch (_) {
    // Private browsing mode or storage quota exceeded.
    return false;
  }
}

void removeSessionStorage(String key) {
  try {
    _sessionStorage?.removeItem(key);
  } catch (_) {
    // Private browsing mode or blocked storage access.
  }
}
