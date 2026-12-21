import 'dart:async';

import '../data/device_token_api.dart';
import '../data/push_platform.dart';

/// Keeps the server's copy of this phone's push token in step with who is signed in: registers it after sign-in and
/// whenever Firebase rotates it, and removes it on logout (before the session ends, while the call can still be
/// authorised). Every failure is swallowed: push is a convenience, never a reason for sign-in or logout to fail.
class PushRegistrar {
  PushRegistrar(this._platform, this._api);

  final PushPlatform _platform;
  final DeviceTokenApi _api;

  Future<bool>? _ready;
  StreamSubscription<String>? _refresh;
  bool _signedIn = false;
  String? _token;

  /// The token last sent to the server, if any.
  String? get registeredToken => _token;

  /// True once Firebase started; false when push is off on this build. Runs [PushPlatform.init] once.
  Future<bool> ready() => _ready ??= _platform.init().catchError((Object _) => false);

  /// After sign-in (also a restored session): ask for permission once, then send the token.
  Future<void> signedIn() async {
    _signedIn = true;
    if (!await ready()) return;
    try {
      await _platform.requestPermission();
    } catch (_) {
      // Refused or not supported: the token is still registered; the phone decides what to show.
    }
    _refresh ??= _platform.tokenRefresh.listen((t) {
      if (_signedIn) unawaited(_send(t));
    });
    String? token;
    try {
      token = await _platform.token();
    } catch (_) {
      return;
    }
    if (token == null || token.isEmpty || !_signedIn) return;
    await _send(token);
  }

  /// Before logout: forget this phone on the server so the next person to sign in here does not get these pushes.
  Future<void> signingOut() async {
    _signedIn = false;
    final token = _token;
    _token = null;
    if (token == null) return;
    try {
      await _api.unregister(token).timeout(const Duration(seconds: 4));
    } catch (_) {
      // Signed out either way; the next sign-in on this phone moves the token anyway.
    }
  }

  Future<void> _send(String token) async {
    _token = token;
    try {
      await _api.register(token, platform: _platform.platformName);
    } catch (_) {
      // Tried again at the next sign-in, app start or token refresh.
    }
  }

  Future<void> dispose() async {
    await _refresh?.cancel();
    _refresh = null;
  }
}
