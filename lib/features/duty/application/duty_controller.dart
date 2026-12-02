import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../auth/application/auth_controller.dart';
import '../data/duty_location.dart';
import '../data/duty_repository.dart';
import '../data/location_queue.dart';

/// The last fix taken on duty, as shown on the duty card.
class DutyFix {
  const DutyFix({required this.lat, required this.lng, required this.accuracyM, required this.at});

  final double lat;
  final double lng;
  final int accuracyM;
  final DateTime at;
}

sealed class DutyState {
  const DutyState();
}

class OffDuty extends DutyState {
  const OffDuty();
}

/// Checking permissions and opening the session, or (at app start) asking the
/// server whether a session is already open.
class Starting extends DutyState {
  const Starting();
}

class OnDuty extends DutyState {
  const OnDuty(this.duty, {this.lastFix, this.queued = 0});

  final Duty duty;
  final DutyFix? lastFix;

  /// Points on the phone not yet accepted by the server.
  final int queued;

  OnDuty copyWith({DutyFix? lastFix, int? queued}) =>
      OnDuty(duty, lastFix: lastFix ?? this.lastFix, queued: queued ?? this.queued);
}

/// Duty could not be started or its status could not be read; Start duty tries again.
class DutyError extends DutyState {
  const DutyError(this.message);

  final String message;
}

/// Shown when a delivery person opens a run or POD while off duty.
const dutyRequiredMessage = 'Start duty to open your runs.';

/// Points per POST /me/locations (server maximum).
const dutyBatchSize = 100;

/// Queued points that trigger a send before the timer.
const dutyFlushAt = 20;

/// Regular send interval while on duty.
const dutyFlushEvery = Duration(seconds: 60);

final dutyControllerProvider = NotifierProvider<DutyController, DutyState>(DutyController.new);

/// Duty for the signed-in delivery person: the session, the location stream
/// (Android foreground service) and the offline queue. Location is collected
/// and sent only while [OnDuty]; other roles stay [OffDuty] and nothing runs.
class DutyController extends Notifier<DutyState> {
  StreamSubscription<Position>? _positions;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  LocationQueue? _queue;
  Future<void>? _flushing;
  bool _ending = false;
  String? _userId;

  DutyRepository get _repo => ref.read(dutyRepositoryProvider);

  @override
  DutyState build() {
    // Only the user matters: a token refresh must not restart tracking.
    _userId = ref.watch(sessionProvider.select((s) => s != null && s.isDeliveryPerson ? s.userId : null));
    ref.onDispose(_stopTracking);
    if (_userId == null) return const OffDuty();
    unawaited(Future.microtask(_restore));
    return const Starting();
  }

  /// App start: resume tracking when the server says a session is open.
  Future<void> _restore() async {
    try {
      final duty = await _repo.current();
      if (!ref.mounted) return;
      if (duty == null) {
        // Points from a session that has ended would only be refused.
        await (await _openQueue()).clear();
        if (ref.mounted) state = const OffDuty();
        return;
      }
      await _beginTracking(duty);
    } on ApiException catch (e) {
      if (ref.mounted) state = DutyError('Could not check your duty status. ${e.message}');
    }
  }

  /// Checks location, permission and notifications, opens the session, then
  /// starts sharing. Call after the disclosure screen has been accepted.
  Future<void> start() async {
    if (_userId == null || state is Starting || state is OnDuty) return;
    state = const Starting();
    final gps = ref.read(dutyLocationSourceProvider);
    try {
      if (!await gps.serviceEnabled()) {
        return _fail('Location is off. Turn on location to start duty.');
      }
      var permission = await gps.checkPermission();
      if (permission == LocationPermission.denied) permission = await gps.requestPermission();
      if (permission == LocationPermission.deniedForever) {
        return _fail(
          'Duty not started: location permission is blocked. Allow location for Courier Pro in Settings, then try again.',
        );
      }
      if (permission != LocationPermission.whileInUse && permission != LocationPermission.always) {
        return _fail('Duty not started: location permission is needed to share your location with your branch.');
      }
      // Without it Android 13+ hides the on-duty notification; sharing still works.
      await gps.requestNotificationPermission();
      if (!ref.mounted) return;
      final duty = await _repo.start();
      if (!ref.mounted) return;
      await _beginTracking(duty);
    } on ApiException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail('Duty not started: location could not be checked. Please try again.');
    }
  }

  /// Sends what is queued, closes the session on the server, then stops the
  /// service and clears the queue. Throws [ApiException] when the session could
  /// not be closed; tracking then carries on.
  Future<void> end() async {
    if (state is! OnDuty) return;
    _ending = true;
    try {
      await flush();
      if (!ref.mounted || state is! OnDuty) return; // the server had already ended it
      await _repo.end();
      if (!ref.mounted) return;
      _stopTracking();
      await _queue?.clear();
      if (ref.mounted) state = const OffDuty();
    } finally {
      _ending = false;
    }
  }

  /// Sends queued points in batches of [dutyBatchSize]. A failed send keeps
  /// the points for the next try; concurrent calls share one run.
  Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  Future<void> _flush() async {
    final queue = _queue;
    if (queue == null) return;
    while (queue.length > 0 && ref.mounted && state is OnDuty) {
      final batch = queue.takeBatch(dutyBatchSize);
      try {
        await _repo.sendLocations(batch);
        await queue.remove(batch.length);
      } on ApiException catch (e) {
        if (e.errorCode == 'NOT_ON_DUTY') {
          // The session was closed elsewhere (auto-close, another device): stop at once.
          _stopTracking();
          await queue.clear();
          if (ref.mounted) state = const OffDuty();
          return;
        }
        if (e.errorCode == 'DUPLICATE_RESOURCE' || e.statusCode == 400) {
          // 409 duplicate: a concurrent retry already stored these points.
          // 400: the server will never take this batch; keeping it would block the queue.
          await queue.remove(batch.length);
        } else {
          break; // offline, timeout or server error: keep and retry later
        }
      }
      _showQueued();
    }
    _showQueued();
  }

  Future<LocationQueue> _openQueue() async {
    if (_queue case final q?) return q;
    SharedPreferences? prefs;
    try {
      prefs = await ref.read(sharedPreferencesProvider.future);
    } catch (_) {
      // No device storage: the queue still works from memory.
    }
    return _queue ??= await LocationQueue.open(prefs, _userId!);
  }

  Future<void> _beginTracking(Duty duty) async {
    final queue = await _openQueue();
    if (!ref.mounted) return;
    _stopTracking();
    state = OnDuty(duty, queued: queue.length);
    _positions = ref.read(dutyLocationSourceProvider).positions().listen(_onPosition, onError: (_) {});
    _timer = Timer.periodic(dutyFlushEvery, (_) => unawaited(flush()));
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(flush()));
    unawaited(flush());
  }

  void _onPosition(Position p) {
    final s = state;
    final queue = _queue;
    if (_ending || s is! OnDuty || queue == null) return;
    final now = ref.read(dutyClockProvider)();
    final point = QueuedPoint.at(
      now,
      latitude: p.latitude,
      longitude: p.longitude,
      accuracyM: p.accuracy.isFinite ? p.accuracy.round() : null,
      speed: p.speed.isFinite && p.speed >= 0 ? p.speed : null,
    );
    unawaited(queue.add(point));
    state = s.copyWith(
      lastFix: DutyFix(lat: p.latitude, lng: p.longitude, accuracyM: point.accuracyM ?? 0, at: now),
      queued: queue.length,
    );
    if (queue.length >= dutyFlushAt) unawaited(flush());
  }

  void _showQueued() {
    if (!ref.mounted) return;
    final s = state;
    if (s is OnDuty && _queue != null && s.queued != _queue!.length) {
      state = s.copyWith(queued: _queue!.length);
    }
  }

  void _fail(String message) {
    if (ref.mounted) state = DutyError(message);
  }

  void _stopTracking() {
    unawaited(_positions?.cancel());
    _positions = null;
    _timer?.cancel();
    _timer = null;
    _lifecycle?.dispose();
    _lifecycle = null;
  }
}
