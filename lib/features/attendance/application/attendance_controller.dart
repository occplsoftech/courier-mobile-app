import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../auth/application/auth_controller.dart';
import '../../duty/application/duty_controller.dart';
import '../../duty/data/duty_location.dart';
import '../../duty/data/duty_place.dart';
import '../../duty/data/duty_repository.dart';
import '../data/attendance.dart';

/// The server closes an In without an Out after this long.
const _maxSession = Duration(hours: 16);

/// How often the hours shown are counted again.
const _tickEvery = Duration(seconds: 20);

/// How often a waiting Out is tried again.
const _retryEvery = Duration(seconds: 60);

/// Overridable in tests.
final attendanceClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

const _keep = Object();

class AttendanceState {
  const AttendanceState({required this.now, this.me, this.out, this.outSent = false, this.marking = false, this.error});

  final DateTime now;

  /// The last answer, maybe from an earlier run; null for anyone without attendance, or while not known yet.
  final MyAttendance? me;

  /// An Out pressed on this phone that [me] does not show yet.
  final DutyMark? out;

  /// [out] has reached the server.
  final bool outSent;
  final bool marking;

  /// Why the last load failed.
  final ApiException? error;

  bool get outWaiting => out != null && !outSent;

  AttendanceDay? get today => me?.day(istDate(now));

  /// The running In, unless it was ended on this phone or is so old that the server has closed it.
  OpenIn? get open {
    final o = me?.open;
    return o == null || o.id == out?.sessionId || now.difference(o.at) >= _maxSession ? null : o;
  }

  /// The last Out of today, also one the server does not know yet.
  DateTime? get outAt {
    if (open != null) return null;
    final at = out?.at;
    return at != null && istDate(at) == istDate(now) ? at : today?.outAt;
  }

  /// Minutes worked on the running day, earlier sessions of it included.
  int get minutes {
    if (open case final o?) return (me!.dayOf(o)?.workedMinutes ?? 0) + minutesBetween(o.at, now);
    final before = today?.workedMinutes ?? 0;
    final ended = me?.open;
    final at = out?.at;
    return at != null && ended != null && ended.id == out!.sessionId ? before + minutesBetween(ended.at, at) : before;
  }

  AttendanceState copyWith({
    DateTime? now,
    Object? me = _keep,
    Object? out = _keep,
    bool? outSent,
    bool? marking,
    Object? error = _keep,
  }) => AttendanceState(
    now: now ?? this.now,
    me: identical(me, _keep) ? this.me : me as MyAttendance?,
    out: identical(out, _keep) ? this.out : out as DutyMark?,
    outSent: outSent ?? this.outSent,
    marking: marking ?? this.marking,
    error: identical(error, _keep) ? this.error : error as ApiException?,
  );
}

final attendanceControllerProvider = NotifierProvider<AttendanceController, AttendanceState>(AttendanceController.new);

/// Another month than the current one.
final attendanceMonthProvider = FutureProvider.autoDispose.family<MyAttendance?, String>((ref, month) {
  ref.watch(sessionProvider.select((s) => s?.userId));
  return ref.watch(attendanceRepositoryProvider).mine(month);
});

/// Own attendance of the signed-in user. The last answer and an Out that could not be sent are kept on the phone, so
/// Out works without internet; In needs it.
class AttendanceController extends Notifier<AttendanceState> {
  SharedPreferences? _prefs;
  String? _userId;

  /// Counts loads and changes: an answer asked for before a newer one is dropped.
  int _asked = 0;
  Future<bool>? _sending;

  DateTime get _now => ref.read(attendanceClockProvider)();

  /// Still the same user as before an await.
  bool _is(String user) => ref.mounted && _userId == user;

  @override
  AttendanceState build() {
    final user = _userId = ref.watch(sessionProvider.select((s) => s?.userId));
    _asked++;
    _sending = null;
    if (user != null) {
      final lifecycle = AppLifecycleListener(onResume: () => unawaited(refresh()));
      final tick = Timer.periodic(_tickEvery, (_) => state = state.copyWith(now: _now));
      final retry = Timer.periodic(_retryEvery, (_) {
        if (state.out != null && !state.marking) unawaited(refresh());
      });
      ref.onDispose(() {
        lifecycle.dispose();
        tick.cancel();
        retry.cancel();
      });
      // Duty is a delivery person's In and Out: read again once the server knows of the change.
      ref.listen(dutyControllerProvider, (before, after) {
        final started = after is OnDuty && before is! OnDuty;
        final ended =
            after is OffDuty && !after.pendingEnd && (before is OnDuty || (before is OffDuty && before.pendingEnd));
        if (started || ended) unawaited(load());
      });
      unawaited(Future.microtask(() => _restore(user)));
    }
    return AttendanceState(now: _now);
  }

  Future<void> _restore(String user) async {
    try {
      _prefs ??= await ref.read(sharedPreferencesProvider.future);
    } catch (_) {
      // No device storage: works from memory.
    }
    if (!_is(user)) return;
    final out = _read(_outKey(user));
    state = state.copyWith(
      me: MyAttendance.parse(_read(_meKey(user))),
      out: out == null ? null : DutyMark.fromJson(out),
    );
    await refresh();
  }

  /// Sends a waiting Out, then reads the month.
  Future<void> refresh() async {
    final user = _userId;
    if (user == null) return;
    state = state.copyWith(now: _now);
    if (state.outWaiting && !state.marking) await _sendOut(user);
    if (_is(user)) await load();
  }

  Future<void> load() async {
    final user = _userId;
    if (user == null) return;
    final asked = ++_asked;
    try {
      final me = await ref.read(attendanceRepositoryProvider).mine();
      if (!_is(user) || asked != _asked) return;
      // The answer was asked for after the Out was sent, so it shows it.
      state = state.copyWith(now: _now, me: me, out: state.outSent ? null : _keep, outSent: false, error: null);
      await _write(_meKey(user), me?.json);
    } on ApiException catch (e) {
      if (!_is(user) || asked != _asked) return;
      final notStaff = e.statusCode == 403 || e.statusCode == 404;
      state = state.copyWith(me: notStaff ? null : _keep, error: e);
      if (notStaff) await _write(_meKey(user), null);
    }
  }

  /// Returns what went wrong, or null.
  Future<String?> markIn() async {
    final user = _userId;
    if (user == null || state.marking) return null;
    state = state.copyWith(marking: true);
    try {
      if (state.outWaiting && !await _sendOut(user)) {
        return 'Your last Out has not been sent yet. Check the internet and try again.';
      }
      final place = await ref.read(dutyPlaceProvider)();
      if (!_is(user)) return null;
      final duty = await ref.read(dutyRepositoryProvider).start(place.toBody(_now));
      if (!_is(user)) return null;
      final sharing = await ref.read(dutyControllerProvider.notifier).follow(duty);
      if (!_is(user)) return null;
      _asked++;
      final open = OpenIn(id: duty.id, at: duty.startedAt, place: place.address);
      state = state.copyWith(now: _now, me: state.me?.withOpen(open), out: null, outSent: false);
      await _write(_meKey(user), state.me?.json);
      if (_is(user)) await load();
      return sharing ? null : notSharingMessage;
    } on ApiException catch (e) {
      // It may have arrived although no answer came back.
      if (_is(user) && e.outcomeUnknown) unawaited(load());
      return e.message;
    } catch (_) {
      return 'Could not mark In. Please try again.';
    } finally {
      if (_is(user)) state = state.copyWith(marking: false);
    }
  }

  /// Out counts from the press, also when it can only be sent later. False: it is kept and will be sent.
  Future<bool> markOut() async {
    final user = _userId;
    final open = state.open;
    if (user == null || open == null || state.marking) return true;
    final pressed = DutyMark(sessionId: open.id, at: _now);
    ref.read(dutyControllerProvider.notifier).unfollow();
    state = state.copyWith(marking: true);
    try {
      // Kept before the place is looked for: the app may be closed meanwhile.
      await _write(_outKey(user), pressed.toJson());
      var mark = pressed;
      try {
        mark = pressed.placedAt(await ref.read(dutyPlaceProvider)());
      } catch (_) {
        // Goes without a place.
      }
      if (!_is(user)) return false;
      state = state.copyWith(now: _now, out: mark, outSent: false);
      await _write(_outKey(user), mark.toJson());
      if (!_is(user)) return false;
      final sent = await _sendOut(user);
      if (sent && _is(user)) await load();
      return sent;
    } finally {
      if (_is(user)) state = state.copyWith(marking: false);
    }
  }

  /// One run at a time. True when the server has it, or will never take it.
  Future<bool> _sendOut(String user) => _sending ??= _doSendOut(user).whenComplete(() => _sending = null);

  Future<bool> _doSendOut(String user) async {
    final out = state.out;
    if (out == null) return true;
    try {
      // Points shared while In go first: the server takes none once the session is closed.
      await ref.read(dutyControllerProvider.notifier).flush();
      await ref.read(dutyRepositoryProvider).end(out.toBody(_now));
    } on ApiException catch (e) {
      if (DutyRepository.retryable(e)) return false;
      if (_is(user)) state = state.copyWith(out: null);
    } catch (_) {
      return false;
    }
    await _write(_outKey(user), null);
    if (!_is(user)) return false;
    _asked++;
    state = state.copyWith(outSent: state.out != null);
    return true;
  }

  static String _meKey(String user) => 'attendance.me.$user';

  static String _outKey(String user) => 'attendance.out.$user';

  Map<String, dynamic>? _read(String key) {
    try {
      final kept = _prefs?.getString(key);
      return kept == null ? null : jsonDecode(kept) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> _write(String key, Map<String, dynamic>? value) async {
    try {
      value == null ? await _prefs?.remove(key) : await _prefs?.setString(key, jsonEncode(value));
    } catch (_) {
      // Kept in memory for this run.
    }
  }
}
