import 'package:flutter/foundation.dart';

/// Build-time settings, passed with `--dart-define`:
///
/// ```
/// flutter run --dart-define=API_BASE_URL=https://dev.example.com --dart-define=APP_ENV=dev
/// ```
class Env {
  const Env._();

  static const _apiBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: 'http://10.0.2.2:8080');
  static const _apiBaseUrlGiven = bool.hasEnvironment('API_BASE_URL');

  /// Backend origin without a trailing slash; endpoints add `/api/v1/...`.
  static final String apiBaseUrl = resolveApiBaseUrl(
    web: kIsWeb,
    defined: _apiBaseUrlGiven,
    value: _apiBaseUrl,
    page: Uri.base,
  );

  /// The browser build is served by the web console on the same server as the API, so without an
  /// `API_BASE_URL` it calls its own origin: one build works on dev and production alike.
  @visibleForTesting
  static String resolveApiBaseUrl({
    required bool web,
    required bool defined,
    required String value,
    required Uri page,
  }) => web && !defined ? page.origin : value;

  /// `dev` or `prod`. Network logging is on only in `dev`.
  static const appEnv = String.fromEnvironment('APP_ENV', defaultValue: 'dev');

  static bool get isDev => appEnv == 'dev';
}
