import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';

// ---- Indian time: attendance days and times are Indian, whatever the phone is set to ----------------------------

DateTime _ist(DateTime at) => at.toUtc().add(const Duration(hours: 5, minutes: 30));

/// yyyy-MM-dd in India.
String istDate(DateTime at) => Fmt.apiDate(_ist(at));

/// 9:05 AM in India.
String istTime(DateTime at) => DateFormat('h:mm a').format(_ist(at));

/// 09:00 is 9:00 AM.
String shiftClock(String hhmm) => DateFormat('h:mm a').format(DateFormat('HH:mm').parse(hhmm));

/// A calendar day (yyyy-MM-dd) or month (yyyy-MM) written out.
String dayText(String date, String pattern) =>
    DateFormat(pattern).format(DateTime.parse(date.length == 7 ? '$date-01' : date));

String addMonths(String month, int months) {
  final d = DateTime.parse('$month-01');
  return DateFormat('yyyy-MM').format(DateTime(d.year, d.month + months));
}

/// 265 is 4 h 25 m.
String hoursText(int minutes) => minutes < 60 ? '$minutes m' : '${minutes ~/ 60} h ${minutes % 60} m';

/// Never negative, for a phone whose clock is behind.
int minutesBetween(DateTime from, DateTime to) {
  final m = to.difference(from).inMinutes;
  return m < 0 ? 0 : m;
}

// ---- Answers of courier-service ---------------------------------------------------------------------------------

enum DayStatus { present, late, absent, weeklyOff, none }

DayStatus _status(Map<String, dynamic> j) => switch (j['status']) {
  'PRESENT' => (jInt(j['lateMinutes']) ?? 0) > 0 ? DayStatus.late : DayStatus.present,
  'ABSENT' => DayStatus.absent,
  'WEEKLY_OFF' => DayStatus.weeklyOff,
  _ => DayStatus.none,
};

/// One In with its Out.
class AttendanceMark {
  AttendanceMark.fromJson(Map<String, dynamic> j)
    : inAt = jTime(j['in']),
      outAt = jTime(j['out']),
      inPlace = jStr(j['inPlace']),
      notMarkedOut = j['notMarkedOut'] == true;

  final DateTime? inAt;
  final DateTime? outAt;
  final String? inPlace;
  final bool notMarkedOut;
}

class AttendanceDay {
  AttendanceDay.fromJson(Map<String, dynamic> j)
    : date = jStr(j['date']) ?? '',
      status = _status(j),
      inAt = jTime(j['in']),
      outAt = jTime(j['out']),
      workedMinutes = jInt(j['workedMinutes']),
      lateMinutes = jInt(j['lateMinutes']) ?? 0,
      earlyMinutes = jInt(j['earlyMinutes']) ?? 0,
      overtimeMinutes = jInt(j['overtimeMinutes']) ?? 0,
      marks = jList(j['marks']).map(AttendanceMark.fromJson).toList();

  final String date;
  final DayStatus status;

  /// The first In and the last Out of the day.
  final DateTime? inAt;
  final DateTime? outAt;

  /// Finished sessions only.
  final int? workedMinutes;
  final int lateMinutes;

  /// The last Out was this long before the shift end.
  final int earlyMinutes;

  /// The last Out was this long after the shift end; on a weekly off every hour worked.
  final int overtimeMinutes;
  final List<AttendanceMark> marks;
}

/// An In without an Out yet.
class OpenIn {
  const OpenIn({required this.id, required this.at, this.place});

  final String id;
  final DateTime at;
  final String? place;
}

/// Own month, `GET /api/v1/me/attendance`.
class MyAttendance {
  MyAttendance._(this.json)
    : month = jStr(json['month'])!,
      shiftStart = jStr(json['shiftStart']) ?? '09:00',
      shiftEnd = jStr(json['shiftEnd']),
      viaDuty = json['viaDuty'] == true,
      canSeeStaff = json['canSeeStaff'] == true,
      open = _open(jMap(json['open'])),
      present = jInt(jMap(json['totals'])['present']) ?? 0,
      absent = jInt(jMap(json['totals'])['absent']) ?? 0,
      late = jInt(jMap(json['totals'])['late']) ?? 0,
      workedMinutes = jInt(jMap(json['totals'])['workedMinutes']) ?? 0,
      early = jInt(jMap(json['totals'])['early']) ?? 0,
      overtimeMinutes = jInt(jMap(json['totals'])['overtimeMinutes']) ?? 0,
      days = [
        for (final d in jList(json['days']))
          if (DateTime.tryParse(jStr(d['date']) ?? '') != null) AttendanceDay.fromJson(d),
      ];

  /// Null when [data] is not a month.
  static MyAttendance? parse(Object? data) {
    final j = jMap(data);
    return RegExp(r'^\d{4}-\d{2}$').hasMatch(jStr(j['month']) ?? '') ? MyAttendance._(j) : null;
  }

  static OpenIn? _open(Map<String, dynamic> j) {
    final id = jStr(j['id']);
    final at = jTime(j['in']);
    return id == null || at == null ? null : OpenIn(id: id, at: at, place: jStr(j['inPlace']));
  }

  /// As the server sent it, to keep on the phone.
  final Map<String, dynamic> json;
  final String month;
  final String shiftStart;

  /// Null from a server without shift ends.
  final String? shiftEnd;

  /// A delivery person: Start and End duty are their In and Out.
  final bool viaDuty;
  final bool canSeeStaff;
  final OpenIn? open;
  final int present;
  final int absent;
  final int late;
  final int workedMinutes;

  /// Days left before the shift end.
  final int early;
  final int overtimeMinutes;
  final List<AttendanceDay> days;

  AttendanceDay? day(String date) => days.where((d) => d.date == date).firstOrNull;

  /// The day an open In belongs to: it can be yesterday after midnight.
  AttendanceDay? dayOf(OpenIn o) => day(istDate(o.at));

  MyAttendance withOpen(OpenIn o) => MyAttendance._({
    ...json,
    'open': {'id': o.id, 'in': o.at.toUtc().toIso8601String(), 'inPlace': ?o.place},
  });
}

/// One person's day in the staff list.
class StaffRow {
  StaffRow.fromJson(Map<String, dynamic> j)
    : userId = jStr(j['userId']) ?? '',
      name = jStr(j['name']) ?? '–',
      status = _status(j),
      inAt = jTime(j['in']),
      outAt = jTime(j['out']),
      lateMinutes = jInt(j['lateMinutes']) ?? 0;

  final String userId;
  final String name;
  final DayStatus status;
  final DateTime? inAt;
  final DateTime? outAt;
  final int lateMinutes;
}

typedef StaffPage = ({int present, int late, int notIn, List<StaffRow> rows, bool hasNext});

class AttendanceRepository {
  AttendanceRepository(this._api);

  final ApiClient _api;

  /// The current month when [month] is null. Throws a 403 for anyone who is not company staff (vendors).
  Future<MyAttendance?> mine([String? month]) =>
      _api.get('/api/v1/me/attendance', query: month == null ? null : {'month': month}, parse: MyAttendance.parse);

  /// Today's staff of the caller's own place, those not In first.
  Future<StaffPage> staff(String date, int page) => _api.get(
    '/api/v1/attendance',
    query: {'from': date, 'to': date, 'page': page, 'size': 50},
    parse: (d) {
      final totals = jMap(jMap(d)['totals']);
      final rows = jMap(jMap(d)['rows']);
      return (
        present: jInt(totals['present']) ?? 0,
        late: jInt(totals['late']) ?? 0,
        notIn: jInt(totals['notIn']) ?? 0,
        rows: jList(rows['content']).map(StaffRow.fromJson).toList(),
        hasNext: rows['hasNext'] == true,
      );
    },
  );
}

final attendanceRepositoryProvider = Provider((ref) => AttendanceRepository(ref.watch(apiClientProvider)));
