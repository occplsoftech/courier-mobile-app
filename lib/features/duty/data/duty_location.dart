import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/i18n/i18n.dart';
import '../../../core/platform.dart';

/// Location sampling while on duty: about every 60 s, at most one point per
/// 25 m, through geolocator's foreground service with a permanent notification.
AndroidSettings get dutyLocationSettings => AndroidSettings(
  accuracy: LocationAccuracy.high,
  intervalDuration: const Duration(seconds: 60),
  distanceFilter: 25,
  foregroundNotificationConfig: ForegroundNotificationConfig(
    notificationTitle: tr('Sharing your location'),
    notificationText: tr('With your branch, until you end duty or mark Out'),
    enableWakeLock: true,
    setOngoing: true,
  ),
);

/// Device location for duty. Behind a provider so tests never touch platform channels.
abstract class DutyLocationSource {
  Future<bool> serviceEnabled();

  Future<LocationPermission> checkPermission();

  /// Asks for "While using the app" location. Background location is never requested.
  Future<LocationPermission> requestPermission();

  /// Android 13+: asks to post notifications so the on-duty notification shows.
  /// True when allowed (or not needed on older Android).
  Future<bool> requestNotificationPermission();

  /// Whether notifications are allowed right now, without asking (true before Android 13
  /// unless the user blocked them). The on-duty notification is hidden when this is false.
  Future<bool> notificationsEnabled();

  /// Starts the foreground service; cancelling the subscription stops it.
  Stream<Position> positions();

  /// One fresh fix for the on-duty heartbeat (a rider standing still sends no stream
  /// updates). Throws when no fix comes within [dutyHeartbeatFixLimit].
  Future<Position> currentPosition();
}

/// How long the heartbeat waits for a fresh fix.
const dutyHeartbeatFixLimit = Duration(seconds: 20);

class GeolocatorDutyLocation implements DutyLocationSource {
  static const _notifications = MethodChannel('branch_ops/notifications');

  @override
  Future<bool> serviceEnabled() => Geolocator.isLocationServiceEnabled();

  @override
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();

  @override
  Future<LocationPermission> requestPermission() => Geolocator.requestPermission();

  @override
  Future<bool> requestNotificationPermission() async {
    try {
      // A prompt left open (or a lost reply) must not hang Start duty.
      return await _notifications
          .invokeMethod<bool>('request')
          .then((v) => v ?? false)
          .timeout(const Duration(minutes: 2), onTimeout: () => false);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> notificationsEnabled() async {
    try {
      return await _notifications.invokeMethod<bool>('enabled') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Stream<Position> positions() => Geolocator.getPositionStream(locationSettings: dutyLocationSettings);

  @override
  Future<Position> currentPosition() => Geolocator.getCurrentPosition(
    locationSettings: AndroidSettings(accuracy: LocationAccuracy.high, timeLimit: dutyHeartbeatFixLimit),
  );
}

final dutyLocationSourceProvider = Provider<DutyLocationSource>(
  (ref) => ref.watch(runsInBrowserProvider) ? BrowserDutyLocation() : GeolocatorDutyLocation(),
);

/// The browser build: the browser's own location, and no notification to ask for. A browser shows no on-duty
/// notification (there is no foreground service), so asking for one only blocked Start duty: the phone's
/// notification channel does not exist there, and Safari on many iPhones has no notification permission at all.
class BrowserDutyLocation extends GeolocatorDutyLocation {
  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> notificationsEnabled() async => true;
}

/// Clock for point timestamps. Overridable in tests.
final dutyClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Device storage for the offline location queue.
final sharedPreferencesProvider = FutureProvider<SharedPreferences>((ref) => SharedPreferences.getInstance());
