import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../auth/application/auth_controller.dart';
import '../data/duty_location.dart';
import '../data/duty_place.dart';
import '../data/duty_repository.dart';
import '../data/location_queue.dart';

/// The last fix taken on duty, as shown on the duty card.
class DutyFix {
  const DutyFix({required this.lat, required this.lng, required this.at, this.accuracyM});

  final double lat;
  final double lng;
  final int? accuracyM;
  final DateTime at;
}

sealed class DutyState {
  const DutyState();
}

class OffDuty extends DutyState {
  const OffDuty({this.pendingEnd = false});

  /// Duty was ended on this phone (nothing is tracked) but the server has not
  /// confirmed yet; retried on resume, app start and Start duty.
  final bool pendingEnd;
}

/// Checking permissions and opening the session, or (at app start) asking the
/// server whether a session is already open.
class Starting extends DutyState {
  const Starting();
}

const _keep = Object();

class OnDuty extends DutyState {
  const OnDuty(this.duty, {this.lastFix, this.queued = 0, this.warning});

  final Duty duty;
  final DutyFix? lastFix;

  /// Points on the phone not yet accepted by the server.
  final int queued;

  /// Why no location is coming in (location off, permission revoked), or null.
  final String? warning;

  OnDuty copyWith({DutyFix? lastFix, int? queued, Object? warning = _keep}) => OnDuty(
    duty,
    lastFix: lastFix ?? this.lastFix,
    queued: queued ?? this.queued,
    warning: identical(warning, _keep) ? this.warning : warning as String?,
  );
}

/// Duty could not be started or its status could not be read; Start duty tries again.
class DutyError extends DutyState {
  const DutyError(this.message);

  final String message;
}

/// Said after an In by someone other than a delivery person whose location is not shared.
const notSharingMessage = 'In marked. Location is off, so your manager cannot see you on the map.';

/// Shown when a delivery person opens a run or POD while off duty.
const dutyRequiredMessage = 'Start duty to open your runs.';

const pendingEndMessage =
    'Location sharing has stopped. Your duty will be closed on the server when you are back online.';

const locationOffWarning = 'Location is off — turn it on';
const permissionOffWarning = 'Location permission is off — allow it in Settings';
const notificationsOffWarning = 'Notifications are off — allow them in Settings';

/// Any other location failure: the rider must know that the branch cannot see them.
const locationFailedWarning =
    'Your location is not being shared. Close and reopen the app; if this stays, tell your branch.';

/// Points per POST /me/locations (server maximum).
const dutyBatchSize = 100;

/// Queued points that trigger a send before the timer.
const dutyFlushAt = 20;

/// Regular send interval while on duty.
const dutyFlushEvery = Duration(seconds: 60);

/// With no point queued for this long, one fresh fix is queued (and sent), so a rider
/// standing still is not shown as last-seen after 5 min and a server auto-close is noticed.
const dutyHeartbeatAfter = Duration(minutes: 4);

/// Start duty waits no longer than this for the place; it goes without one otherwise.
const dutyPlaceLimit = Duration(seconds: 8);

/// A fix older than this is not where duty ended.
const dutyEndFixMaxAge = Duration(minutes: 10);

/// Next heartbeat try after a fresh fix could not be had.
const dutyHeartbeatRetry = Duration(seconds: 60);

final dutyControllerProvider = NotifierProvider<DutyController, DutyState>(DutyController.new);

bool _granted(LocationPermission p) => p == LocationPermission.whileInUse || p == LocationPermission.always;

/// Location sharing for the signed-in user: the session, the location stream
/// (Android foreground service) and the offline queue. Location is collected
/// and sent only while [OnDuty]. A delivery person starts and ends it here
/// (Start/End duty); anyone else follows their attendance In and Out
/// ([follow], [unfollow]), and only once they have accepted the notice.
class DutyController extends Notifier<DutyState> {
  StreamSubscription<Position>? _positions;
  Timer? _timer;
  Timer? _heartbeat;
  SharedPreferences? _prefs;
  LocationQueue? _queue;
  Future<void>? _flushing;
  Future<bool>? _ending;
  bool _pendingEnd = false;

  /// Which session the pending end closes, when and where. Null for one kept by an older app version.
  DutyMark? _endMark;
  String? _userId;
  bool _delivery = false;

  DutyRepository get _repo => ref.read(dutyRepositoryProvider);

  String get _pendingEndKey => 'duty.pendingEnd.$_userId';

  String get _endMarkKey => 'duty.pendingEndMark.$_userId';

  String get _noticeKey => 'duty.notice.$_userId';

  @override
  DutyState build() {
    // Only the user matters: a token refresh must not restart tracking.
    final who = ref.watch(sessionProvider.select((s) => s == null ? null : (s.userId, s.isDeliveryPerson)));
    _userId = who?.$1;
    _delivery = who?.$2 ?? false;
    // Per-user state starts fresh on every build (sign-out / sign-in as someone else).
    _queue = null;
    _pendingEnd = false;
    _endMark = null;
    // Each build owns its own listener (the notifier may be reused across rebuilds).
    final lifecycle = _userId == null ? null : AppLifecycleListener(onResume: _onResume);
    ref.onDispose(() {
      _stopTracking();
      lifecycle?.dispose();
    });
    if (_userId == null) return const OffDuty();
    unawaited(Future.microtask(_restore));
    return const Starting();
  }

  /// App start: finish an end the server never confirmed, otherwise resume
  /// tracking when the server says a session is open.
  Future<void> _restore() async {
    try {
      await _openQueue();
      if (!ref.mounted) return;
      if (_pendingEnd) {
        state = const OffDuty(pendingEnd: true);
        await _retryPendingEnd();
        return;
      }
      final duty = await _repo.current();
      if (!ref.mounted) return;
      if (!_delivery && duty != null && !await noticeAccepted()) {
        if (ref.mounted) state = const OffDuty();
        return;
      }
      if (duty == null) {
        // Points from a session that has ended would only be refused.
        await _queue!.clear();
        if (ref.mounted) state = const OffDuty();
        return;
      }
      await _beginTracking(duty);
    } on ApiException catch (e) {
      // Not staff (vendor, customer), or no answer: someone without duty has nothing to show.
      if (ref.mounted) {
        state = _delivery ? DutyError('Could not check your duty status. ${e.message}') : const OffDuty();
      }
    } catch (_) {
      if (ref.mounted) {
        state = _delivery ? const DutyError('Could not check your duty status. Please try again.') : const OffDuty();
      }
    }
  }

  /// Whether this user has accepted the location notice on this phone (not asked of delivery people, who see it at every Start duty).
  Future<bool> noticeAccepted() async {
    try {
      _prefs ??= await ref.read(sharedPreferencesProvider.future);
      return _prefs?.getBool(_noticeKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> acceptNotice() async {
    try {
      _prefs ??= await ref.read(sharedPreferencesProvider.future);
      await _prefs?.setBool(_noticeKey, true);
    } catch (_) {
      // Asked again next time.
    }
  }

  /// After an In by anyone but a delivery person: shares location for [duty] when the notice
  /// was accepted and location, its permission (asked once here) and notifications allow it.
  /// False when nothing is shared; the In stands either way.
  Future<bool> follow(Duty duty) async {
    if (_userId == null || _delivery || state is OnDuty) return state is OnDuty;
    try {
      if (!await noticeAccepted()) return false;
      final gps = ref.read(dutyLocationSourceProvider);
      if (!await gps.serviceEnabled()) return false;
      var permission = await gps.checkPermission();
      if (permission == LocationPermission.denied) permission = await gps.requestPermission();
      if (!_granted(permission)) return false;
      // The notification is what the notice promises: no sharing without it.
      if (!await gps.requestNotificationPermission()) return false;
      if (!ref.mounted) return false;
      await _beginTracking(duty);
      return ref.mounted && state is OnDuty;
    } catch (_) {
      return false;
    }
  }

  /// Before an Out by anyone but a delivery person: stops sharing at once. What is queued stays
  /// for [flush], which the Out sends first.
  void unfollow() {
    if (_delivery) return;
    _stopTracking();
    if (ref.mounted && state is! OffDuty) state = const OffDuty();
  }

  void _onResume() {
    if (!ref.mounted) return;
    final s = state;
    if (s is OffDuty && _pendingEnd) {
      unawaited(_retryPendingEnd());
    } else if (s is OnDuty) {
      unawaited(_recheck());
      unawaited(flush());
    }
  }

  /// Checks location, permission and notifications, opens the session, then
  /// starts sharing. Call after the disclosure screen has been accepted.
  Future<void> start() async {
    if (_userId == null || state is Starting || state is OnDuty) return;
    state = const Starting();
    final gps = ref.read(dutyLocationSourceProvider);
    try {
      await _openQueue();
      if (_pendingEnd && !await _completePendingEnd()) {
        return _fail('Your last duty has not ended on the server yet. Check your connection and try again.');
      }
      if (!ref.mounted) return;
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
      if (!_granted(permission)) {
        return _fail('Duty not started: location permission is needed to share your location with your branch.');
      }
      // Android 13+: without it the on-duty notification is hidden, which the disclosure promises.
      if (!await gps.requestNotificationPermission()) {
        return _fail(
          'Duty not started: allow notifications so you can see when your location is being shared. '
          'If you were not asked, turn on notifications for Courier Pro in Settings, then try again.',
        );
      }
      if (!ref.mounted) return;
      final place = await ref.read(dutyPlaceProvider)().timeout(dutyPlaceLimit, onTimeout: () => const DutyMark());
      if (!ref.mounted) return;
      final duty = await _repo.start(place.toBody(ref.read(dutyClockProvider)()));
      if (!ref.mounted) return;
      await _beginTracking(duty);
    } on ApiException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail('Duty not started: location could not be checked. Please try again.');
    }
  }

  /// Stops tracking at once, then sends what is queued and closes the session
  /// on the server. Returns false when the server could not be told: the phone
  /// is off duty anyway and the end is retried on resume, app start or Start duty.
  Future<bool> end() async {
    final s = state;
    if (s is! OnDuty) return !_pendingEnd;
    _stopTracking();
    final now = ref.read(dutyClockProvider)();
    final fix = s.lastFix;
    final here = fix != null && now.difference(fix.at) <= dutyEndFixMaxAge ? fix : null;
    await _setPendingEnd(
      true,
      DutyMark(sessionId: s.duty.id, at: now, lat: here?.lat, lng: here?.lng, accuracyM: here?.accuracyM),
    );
    if (!ref.mounted) return false;
    state = const OffDuty(pendingEnd: true);
    final ok = await _completePendingEnd();
    if (ref.mounted) state = OffDuty(pendingEnd: !ok);
    return ok;
  }

  Future<void> _retryPendingEnd() async {
    final ok = await _completePendingEnd();
    if (ref.mounted && state is OffDuty) state = OffDuty(pendingEnd: !ok);
  }

  /// Flushes the queue then POSTs end; one run at a time.
  Future<bool> _completePendingEnd() => _ending ??= _safeCompletePendingEnd().whenComplete(() => _ending = null);

  /// Anything unexpected keeps the end pending (retried later) rather than escaping [end].
  Future<bool> _safeCompletePendingEnd() async {
    try {
      return await _doCompletePendingEnd();
    } catch (_) {
      return false;
    }
  }

  Future<bool> _doCompletePendingEnd() async {
    await flush();
    if (!ref.mounted) return false;
    if (!_pendingEnd) return true; // the server answered NOT_ON_DUTY: already ended
    try {
      await _repo.end(_endMark?.toBody(ref.read(dutyClockProvider)()));
    } on ApiException catch (e) {
      // A final refusal (409 NOT_ON_DUTY: already closed) must not lock the user out.
      if (DutyRepository.retryable(e)) return false;
    }
    await _queue?.clear();
    await _setPendingEnd(false);
    return true;
  }

  /// Sends queued points in batches of [dutyBatchSize]. A failed send keeps
  /// the points for the next try; concurrent calls share one run.
  Future<void> flush() => _flushing ??= _flush().whenComplete(() => _flushing = null);

  Future<void> _flush() async {
    final queue = _queue;
    if (queue == null) return;
    while (queue.length > 0 && ref.mounted) {
      final batch = queue.takeBatch(dutyBatchSize);
      try {
        await _repo.sendLocations(batch);
        await queue.remove(batch.length);
      } on ApiException catch (e) {
        if (e.errorCode == 'NOT_ON_DUTY') {
          // The session was closed (End, auto-close, another device): stop at once.
          _stopTracking();
          await queue.clear();
          // A waiting end still goes out: a session the server closed for want of one takes its real time.
          if (_endMark == null) await _setPendingEnd(false);
          if (ref.mounted) state = OffDuty(pendingEnd: _pendingEnd);
          return;
        }
        if (e.statusCode == 400) {
          // The server will never take this batch; keeping it would block the queue.
          await queue.remove(batch.length);
        } else {
          // Offline, timeout, server error, or 409 DUPLICATE_RESOURCE (a concurrent request won
          // the race and this one was rolled back whole, even its newer points): keep and resend
          // on the next flush; the server skips points it already has.
          break;
        }
      } catch (_) {
        break; // unexpected: keep the points for the next try
      }
      _showQueued();
    }
    _showQueued();
  }

  Future<LocationQueue> _openQueue() async {
    if (_queue case final q?) return q;
    try {
      _prefs ??= await ref.read(sharedPreferencesProvider.future);
    } catch (_) {
      // No device storage: the queue still works from memory.
    }
    _pendingEnd = _prefs?.getBool(_pendingEndKey) ?? _pendingEnd;
    if (_pendingEnd) _endMark ??= _readEndMark();
    return _queue ??= await LocationQueue.open(_prefs, _userId!);
  }

  DutyMark? _readEndMark() {
    try {
      final kept = _prefs?.getString(_endMarkKey);
      return kept == null ? null : DutyMark.fromJson(jsonDecode(kept) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> _setPendingEnd(bool value, [DutyMark? mark]) async {
    _pendingEnd = value;
    _endMark = mark;
    try {
      mark != null
          ? await _prefs?.setString(_endMarkKey, jsonEncode(mark.toJson()))
          : await _prefs?.remove(_endMarkKey);
      value ? await _prefs?.setBool(_pendingEndKey, true) : await _prefs?.remove(_pendingEndKey);
    } catch (_) {
      // Kept in memory for this run.
    }
  }

  Future<void> _beginTracking(Duty duty) async {
    final queue = await _openQueue();
    if (!ref.mounted) return;
    _stopTracking();
    state = OnDuty(duty, queued: queue.length);
    _timer = Timer.periodic(dutyFlushEvery, (_) => unawaited(flush()));
    await _recheck();
    unawaited(flush());
  }

  /// Re-checks location, permission and notifications (on start, restore and
  /// resume): when fine, (re)subscribes to the stream; otherwise shows why nothing
  /// comes in. Never prompts: no tracking while the on-duty notification would be hidden.
  Future<void> _recheck() async {
    if (state is! OnDuty) return;
    final gps = ref.read(dutyLocationSourceProvider);
    String? warning;
    try {
      if (!await gps.serviceEnabled()) {
        warning = locationOffWarning;
      } else if (!_granted(await gps.checkPermission())) {
        warning = permissionOffWarning;
      } else if (!await gps.notificationsEnabled()) {
        warning = notificationsOffWarning;
      }
    } catch (_) {
      warning = locationOffWarning;
    }
    if (!ref.mounted) return;
    final s = state;
    if (s is! OnDuty) return;
    unawaited(_positions?.cancel());
    _positions = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    if (warning == null) {
      _positions = gps.positions().listen(_onPosition, onError: _onStreamError);
      _scheduleHeartbeat(dutyHeartbeatAfter);
    }
    state = s.copyWith(warning: warning);
  }

  void _scheduleHeartbeat(Duration after) {
    _heartbeat?.cancel();
    _heartbeat = Timer(after, () => unawaited(_beat()));
  }

  /// No point queued for [dutyHeartbeatAfter]: queue one fresh fix and send it. No fix,
  /// no point: a phone that cannot locate itself must go grey, not look standing still.
  Future<void> _beat() async {
    _heartbeat = null;
    if (!ref.mounted || state is! OnDuty || _positions == null) return;
    try {
      final p = await ref.read(dutyLocationSourceProvider).currentPosition();
      if (!ref.mounted || state is! OnDuty || _positions == null) return;
      _onPosition(p); // reschedules the heartbeat
      unawaited(flush());
    } catch (e) {
      if (!ref.mounted || state is! OnDuty || _positions == null) return;
      // No fix within the limit (indoors) is normal and tried again; it is not a failure of the stream.
      if (e is! TimeoutException) _onStreamError(e);
      _scheduleHeartbeat(dutyHeartbeatRetry);
    }
  }

  void _onStreamError(Object e) {
    if (!ref.mounted) return;
    final s = state;
    if (s is! OnDuty) return;
    final warning = switch (e) {
      LocationServiceDisabledException() => locationOffWarning,
      PermissionDeniedException() => permissionOffWarning,
      _ => locationFailedWarning,
    };
    state = s.copyWith(warning: warning);
  }

  void _onPosition(Position p) {
    if (!ref.mounted) return;
    final s = state;
    final queue = _queue;
    if (s is! OnDuty || queue == null) return;
    // The fix's own time; the clock only when the platform gave none.
    final at = p.timestamp.millisecondsSinceEpoch > 0 ? p.timestamp : ref.read(dutyClockProvider)();
    final point = QueuedPoint.at(
      at,
      latitude: p.latitude,
      longitude: p.longitude,
      accuracyM: p.accuracy.isFinite && p.accuracy > 0 ? p.accuracy.round() : null,
      speed: p.speed.isFinite && p.speed >= 0 ? p.speed : null,
    );
    unawaited(queue.add(point));
    _scheduleHeartbeat(dutyHeartbeatAfter);
    state = s.copyWith(
      lastFix: DutyFix(lat: p.latitude, lng: p.longitude, accuracyM: point.accuracyM, at: at),
      queued: queue.length,
      warning: null,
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
    _heartbeat?.cancel();
    _heartbeat = null;
  }
}
