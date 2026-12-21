import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';

/// The server's list of this user's phones for push notifications (`/api/v1/me/devices`).
abstract class DeviceTokenApi {
  /// Saves [token] for the signed-in user; a token known for someone else moves to them.
  Future<void> register(String token, {required String platform});

  /// Forgets [token] (logout). Unknown tokens are ignored by the server.
  Future<void> unregister(String token);
}

class HttpDeviceTokenApi implements DeviceTokenApi {
  HttpDeviceTokenApi(this._api);

  final ApiClient _api;

  @override
  Future<void> register(String token, {required String platform}) =>
      _api.post('/api/v1/me/devices', body: {'token': token, 'platform': platform, 'app': 'SAARTHI'}, parse: (_) {});

  @override
  Future<void> unregister(String token) =>
      _api.delete('/api/v1/me/devices/${Uri.encodeComponent(token)}', parse: (_) {});
}

final deviceTokenApiProvider = Provider<DeviceTokenApi>((ref) => HttpDeviceTokenApi(ref.watch(apiClientProvider)));
