import 'dart:convert';

import 'package:branch_ops/core/theme/app_theme.dart';
import 'package:branch_ops/features/attendance/application/attendance_controller.dart';
import 'package:branch_ops/features/attendance/presentation/attendance_button.dart';
import 'package:branch_ops/features/attendance/presentation/attendance_page.dart';
import 'package:branch_ops/features/duty/application/duty_controller.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/features/pod/data/pod_stamp.dart';
import 'package:dio/dio.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _meKey = 'attendance.me.user-1';
const _outKey = 'attendance.out.user-1';
const _noticeKey = 'duty.notice.user-1';

/// December 2026 as courier-service answers it on the 8th: the 4th late, the 5th absent, Sundays off.
Map<String, dynamic> _month({
  Map<String, dynamic>? open,
  Map<String, dynamic>? today,
  bool viaDuty = false,
  bool canSeeStaff = false,
}) => {
  'month': '2026-12',
  'today': '2026-12-08',
  'shiftStart': '09:00',
  'shiftEnd': '17:15',
  'viaDuty': viaDuty,
  'canSeeStaff': canSeeStaff,
  'open': ?open,
  'totals': {'present': 5, 'absent': 1, 'late': 1, 'workedMinutes': 2400, 'early': 1, 'overtimeMinutes': 45},
  'days': [
    for (var d = 1; d <= 31; d++)
      if (d == 8 && today != null)
        {'date': '2026-12-08', ...today}
      else
        {
          'date': '2026-12-${'$d'.padLeft(2, '0')}',
          'status': d % 7 == 6
              ? 'WEEKLY_OFF'
              : d == 5
              ? 'ABSENT'
              : d < 8
              ? 'PRESENT'
              : 'NONE',
          if (d == 2) 'earlyMinutes': 20,
          if (d == 4) ...{
            'lateMinutes': 80,
            'overtimeMinutes': 45,
            'in': '2026-12-04T04:50:00Z',
            'out': '2026-12-04T12:30:00Z',
            'workedMinutes': 460,
            'marks': [
              {'in': '2026-12-04T04:50:00Z', 'out': '2026-12-04T12:30:00Z', 'inPlace': 'Shaniwar Peth, Pune'},
            ],
          },
        },
  ],
};

class _Server {
  bool offline = false;
  int meStatus = 200;
  bool viaDuty = false;
  bool canSeeStaff = false;
  num? wallet;
  String? openId;
  String openIn = '2026-12-08T03:35:00Z'; // 9:05 AM in India
  bool leftToday = false;
  final requests = <RequestOptions>[];

  List<RequestOptions> sent(String path) => [
    for (final r in requests)
      if (r.path == path) r,
  ];

  Future<FakeResponse> handle(RequestOptions r) async {
    requests.add(r);
    if (offline) throw DioException(requestOptions: r, type: DioExceptionType.connectionError);
    switch (r.path) {
      case '/api/v1/branch-wallet':
        return (status: 200, body: ok(wallet == null ? null : {'availableBalance': wallet}));
      case '/api/v1/me/attendance':
        if (meStatus != 200) return (status: meStatus, body: errorBody('Attendance is for company staff.'));
        final row = {'status': 'PRESENT', 'in': openIn, 'lateMinutes': 5};
        return (
          status: 200,
          body: ok(
            _month(
              viaDuty: viaDuty,
              canSeeStaff: canSeeStaff,
              open: openId == null ? null : {'id': openId, 'in': openIn, 'inPlace': 'Shaniwar Peth, Pune'},
              today: openId != null
                  ? {
                      ...row,
                      'marks': [
                        {'in': openIn, 'inPlace': 'Shaniwar Peth, Pune'},
                      ],
                    }
                  : leftToday
                  ? {
                      ...row,
                      'out': '2026-12-08T08:00:00Z',
                      'workedMinutes': 265,
                      'marks': [
                        {'in': openIn, 'out': '2026-12-08T08:00:00Z'},
                      ],
                    }
                  : null,
            ),
          ),
        );
      case '/api/v1/me/duty':
        if (meStatus != 200) return (status: meStatus, body: errorBody('Attendance is for company staff.'));
        return (status: 200, body: ok(openId == null ? null : dutyJson(id: openId!, startedAt: openIn)));
      case '/api/v1/me/duty/start':
        openId = 'session-1';
        return (status: 200, body: ok(dutyJson(id: openId!, startedAt: openIn)));
      case '/api/v1/me/duty/end':
        openId = null;
        leftToday = true;
        return (status: 200, body: ok(null));
      case '/api/v1/attendance':
        final second = r.queryParameters['page'] == 1;
        return (
          status: 200,
          body: ok({
            'totals': {'present': 4, 'absent': 0, 'late': 2, 'notIn': 1, 'notMarkedOut': 0},
            'rows': {
              'content': second
                  ? [
                      {'userId': 'u3', 'name': 'Neha Joshi', 'status': 'PRESENT', 'in': '2026-12-08T03:20:00Z'},
                    ]
                  : [
                      {'userId': 'u1', 'name': 'Sunil Patil', 'status': 'NONE'},
                      {
                        'userId': 'u2',
                        'name': 'Ravi Shinde',
                        'status': 'PRESENT',
                        'in': '2026-12-08T04:50:00Z',
                        'lateMinutes': 80,
                      },
                    ],
              'hasNext': !second,
              'totalElements': 3,
            },
          }),
        );
      default:
        return (status: 200, body: ok(null));
    }
  }
}

void main() {
  late _Server server;
  late DateTime now;
  late FakeDutyLocation gps;
  PodFix? fix;

  setUp(() {
    server = _Server();
    gps = FakeDutyLocation();
    now = DateTime.utc(2026, 12, 8, 3, 28); // 8:58 AM in India
    fix = const PodFix(lat: 18.519, lng: 73.855, accuracyM: 12);
  });

  Future<ProviderContainer> pump(
    WidgetTester t, {
    List<String> roles = const ['BOOKING_OPERATOR'],
    Map<String, Object> prefs = const {},
    bool noticeSeen = true,
  }) => pumpSignedInApp(
    t,
    server.handle,
    roles: roles,
    prefs: {if (noticeSeen) _noticeKey: true, ...prefs},
    overrides: [
      attendanceClockProvider.overrideWithValue(() => now),
      dutyClockProvider.overrideWithValue(() => now),
      dutyLocationSourceProvider.overrideWithValue(gps),
      podLocationProvider.overrideWithValue(() async => fix),
      phoneAddressProvider.overrideWithValue((_) async => 'Shaniwar Peth, Pune'),
    ],
  );

  Future<void> open(WidgetTester t) async {
    await t.tap(find.byType(AttendanceButton));
    await t.pumpAndSettle();
    expect(find.byType(AttendancePage), findsOneWidget);
  }

  Finder inButton(String text) => find.descendant(of: find.byType(AttendanceButton), matching: find.text(text));

  group('small button', () {
    testWidgets('says Mark In, then the hours so far, and only opens the page', (t) async {
      await pump(t);
      expect(inButton('Mark In'), findsOneWidget);
      await open(t);
      expect(server.sent('/api/v1/me/duty/start'), isEmpty);
    });

    testWidgets('counts the hours while In', (t) async {
      server.openId = 'session-1';
      now = DateTime.utc(2026, 12, 8, 8);
      await pump(t);
      expect(inButton('In · 4 h 25 m'), findsOneWidget);
      now = now.add(const Duration(minutes: 1));
      await t.pump(const Duration(minutes: 1));
      expect(inButton('In · 4 h 26 m'), findsOneWidget);
    });

    testWidgets('says Out after Out', (t) async {
      server.leftToday = true;
      now = DateTime.utc(2026, 12, 8, 9);
      await pump(t);
      expect(inButton('Out'), findsOneWidget);
    });

    testWidgets('is only an icon beside the wallet', (t) async {
      server.wallet = 500;
      await pump(t);
      expect(find.byType(AttendanceButton), findsOneWidget);
      expect(inButton('Mark In'), findsNothing);
      await open(t);
    });

    testWidgets('is not there for a vendor login, nor in the menu', (t) async {
      server.meStatus = 403;
      await pump(t, prefs: {_meKey: jsonEncode(_month())});
      expect(inButton('Mark In'), findsNothing);
      await t.tap(find.byTooltip('Menu'));
      await t.pumpAndSettle();
      expect(find.text('Attendance'), findsNothing);
      expect((await SharedPreferences.getInstance()).getString(_meKey), isNull);
    });
  });

  group('In and Out', () {
    testWidgets('Mark In sends place and address', (t) async {
      await pump(t);
      await open(t);
      expect(find.text('8:58 AM'), findsOneWidget);
      expect(find.textContaining('Shift 9:00 AM to 5:15 PM'), findsOneWidget);
      await t.tap(find.text('Mark In'));
      now = DateTime.utc(2026, 12, 8, 3, 35);
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/duty/start').single.data, {
        'latitude': 18.519,
        'longitude': 73.855,
        'accuracyM': 12,
        'address': 'Shaniwar Peth, Pune',
        'source': 'APP',
      });
      expect(find.text('You are In'), findsOneWidget);
      expect(find.text('In 9:05 AM'), findsOneWidget);
      expect(find.text('5 m late'), findsOneWidget);
      expect(find.text('Mark Out'), findsOneWidget);
    });

    testWidgets('Mark In works without a location', (t) async {
      fix = null;
      await pump(t);
      await open(t);
      await t.tap(find.text('Mark In'));
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/duty/start').single.data, {'source': 'APP'});
      expect(find.text('You are In'), findsOneWidget);
    });

    testWidgets('Mark In without internet says so and stays not In', (t) async {
      await pump(t);
      await open(t);
      server.offline = true;
      await t.tap(find.text('Mark In'));
      await t.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('You are In'), findsNothing);
      expect(find.text('Mark In'), findsOneWidget);
    });

    testWidgets('Mark Out with internet leaves the time to the server', (t) async {
      server.openId = 'session-1';
      now = DateTime.utc(2026, 12, 8, 8);
      await pump(t);
      await open(t);
      await t.tap(find.text('Mark Out'));
      await t.pumpAndSettle();
      final body = server.sent('/api/v1/me/duty/end').single.data as Map;
      expect(body['sessionId'], 'session-1');
      expect(body, isNot(contains('at')));
      expect(find.textContaining('Out at 1:30 PM'), findsOneWidget);
      expect(find.text('Mark In again'), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getString(_outKey), isNull);
    });

    testWidgets('Out without internet is kept and sent later with its session and time', (t) async {
      server.openId = 'session-1';
      now = DateTime.utc(2026, 12, 8, 8);
      await pump(t);
      await open(t);
      server.offline = true;
      await t.tap(find.text('Mark Out'));
      await t.pumpAndSettle();
      expect(find.textContaining('Out at 1:30 PM'), findsOneWidget);
      expect(find.textContaining('will be sent'), findsOneWidget);
      expect((await SharedPreferences.getInstance()).getString(_outKey), isNotNull);

      server.offline = false;
      now = DateTime.utc(2026, 12, 8, 10);
      await t.pump(const Duration(seconds: 61));
      await t.pumpAndSettle();
      final body = server.sent('/api/v1/me/duty/end').last.data as Map;
      expect(body['sessionId'], 'session-1');
      expect(body['at'], '2026-12-08T08:00:00.000Z');
      expect(body['latitude'], 18.519);
      expect(find.textContaining('will be sent'), findsNothing);
      expect((await SharedPreferences.getInstance()).getString(_outKey), isNull);
    });

    testWidgets('Out can be pressed when the app was opened without internet', (t) async {
      now = DateTime.utc(2026, 12, 8, 8);
      final kept = _month(open: {'id': 'session-1', 'in': server.openIn});
      server.offline = true;
      await pump(t, prefs: {_meKey: jsonEncode(kept)});
      expect(inButton('In · 4 h 25 m'), findsOneWidget);
      await open(t);
      await t.tap(find.text('Mark Out'));
      await t.pumpAndSettle();
      expect(find.textContaining('Out at 1:30 PM'), findsOneWidget);
    });

    testWidgets('an Out kept by an earlier run is sent at app start', (t) async {
      server.openId = 'session-1';
      now = DateTime.utc(2026, 12, 8, 10);
      await pump(
        t,
        prefs: {
          _outKey: jsonEncode({'sessionId': 'session-1', 'at': '2026-12-08T08:00:00.000Z'}),
        },
      );
      expect((server.sent('/api/v1/me/duty/end').single.data as Map)['at'], '2026-12-08T08:00:00.000Z');
      expect(inButton('Out'), findsOneWidget);
    });

    testWidgets('a kept Out goes before the next In', (t) async {
      server.openId = 'session-1';
      now = DateTime.utc(2026, 12, 8, 8);
      await pump(t);
      await open(t);
      server.offline = true;
      await t.tap(find.text('Mark Out'));
      await t.pumpAndSettle();
      server.offline = false;
      await t.tap(find.text('Mark In again'));
      await t.pumpAndSettle();
      final order = [
        for (final r in server.requests)
          if (r.path.contains('/me/duty/')) r.path.split('/').last,
      ];
      expect(order, ['end', 'end', 'start']);
      expect(find.text('You are In'), findsOneWidget);
    });
  });

  group('location while In', () {
    testWidgets('the notice comes before the first In, then sharing runs until Out', (t) async {
      await pump(t, noticeSeen: false);
      await open(t);
      await t.tap(find.text('Mark In'));
      await t.pumpAndSettle();
      expect(find.text('Location sharing while In'), findsOneWidget);
      expect(server.sent('/api/v1/me/duty/start'), isEmpty);
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/duty/start'), hasLength(1));
      expect(find.text('You are In.'), findsOneWidget);
      expect(gps.tracking, isTrue);
      expect((await SharedPreferences.getInstance()).getBool(_noticeKey), isTrue);

      gps.emit(18.52, 73.86);
      await t.pump();
      now = DateTime.utc(2026, 12, 8, 8);
      await t.tap(find.text('Mark Out'));
      await t.pumpAndSettle();
      expect(gps.tracking, isFalse);
      final order = [
        for (final r in server.requests)
          if (r.path == '/api/v1/me/locations' || r.path == '/api/v1/me/duty/end') r.path.split('/').last,
      ];
      expect(order, ['locations', 'end']);

      await t.tap(find.text('Mark In again'));
      await t.pumpAndSettle();
      expect(find.text('Location sharing while In'), findsNothing);
      expect(gps.tracking, isTrue);
    });

    testWidgets('Not now on the notice still marks In, without sharing', (t) async {
      await pump(t, noticeSeen: false);
      await open(t);
      await t.tap(find.text('Mark In'));
      await t.pumpAndSettle();
      await t.tap(find.text('Not now'));
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/duty/start'), hasLength(1));
      expect(find.text(notSharingMessage), findsOneWidget);
      expect(gps.tracking, isFalse);
    });

    testWidgets('location refused still marks In, and says the manager cannot see you', (t) async {
      gps.permission = LocationPermission.denied;
      gps.onRequest = LocationPermission.denied;
      await pump(t);
      await open(t);
      await t.tap(find.text('Mark In'));
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/duty/start'), hasLength(1));
      expect(find.text(notSharingMessage), findsOneWidget);
      expect(find.text('Mark Out'), findsOneWidget);
      expect(gps.tracking, isFalse);
    });

    testWidgets('an app opened while In (also In on the website) resumes sharing', (t) async {
      server.openId = 'session-1';
      await pump(t);
      expect(gps.tracking, isTrue);
      expect(server.sent('/api/v1/me/duty/start'), isEmpty);
    });

    testWidgets('no sharing at app start without the notice', (t) async {
      server.openId = 'session-1';
      await pump(t, noticeSeen: false);
      expect(gps.tracking, isFalse);
    });

    testWidgets('a vendor login is never tracked', (t) async {
      server.meStatus = 403;
      server.openId = 'session-1';
      await pump(t);
      expect(gps.tracking, isFalse);
    });
  });

  testWidgets('delivery people get the duty card in place of Mark In', (t) async {
    server.viaDuty = true;
    await pump(t, roles: const ['DELIVERY_PERSON']);
    expect(inButton('Attendance'), findsOneWidget);
    await open(t);
    expect(find.text('Start duty'), findsWidgets);
    expect(find.text('Mark In'), findsNothing);
  });

  group('month', () {
    Color? colour(WidgetTester t, int day) {
      final box = t.widget<Ink>(find.descendant(of: find.byKey(ValueKey('day-$day')), matching: find.byType(Ink)));
      return (box.decoration! as BoxDecoration).color;
    }

    testWidgets('days have their colours and open their detail', (t) async {
      await pump(t);
      await open(t);
      expect(find.text('December 2026'), findsOneWidget);
      expect(colour(t, 1), AppColors.tint(AppColors.green));
      expect(colour(t, 4), AppColors.tint(AppColors.orange));
      expect(colour(t, 5), AppColors.tint(AppColors.danger));
      expect(colour(t, 6), AppColors.tint(AppColors.neutral));
      expect(colour(t, 20), AppColors.tint(AppColors.neutral));
      expect(colour(t, 9), isNull);
      await t.ensureVisible(find.byKey(const ValueKey('day-4')));
      await t.tap(find.byKey(const ValueKey('day-4')));
      await t.pumpAndSettle();
      expect(find.textContaining('1 h 20 m late'), findsOneWidget);
      expect(find.textContaining('10:20 AM – 6:00 PM'), findsOneWidget);
      expect(find.text('5 Present'), findsOneWidget);
      expect(find.text('45 m overtime'), findsWidgets);
      expect(find.text('1 Left early'), findsOneWidget);
    });

    testWidgets('a day left early says how early', (t) async {
      await pump(t);
      await open(t);
      await t.ensureVisible(find.byKey(const ValueKey('day-2')));
      await t.tap(find.byKey(const ValueKey('day-2')));
      await t.pumpAndSettle();
      expect(find.text('Left 20 m early'), findsOneWidget);
    });

    testWidgets('earlier months are asked for; there is none after this one', (t) async {
      await pump(t);
      await open(t);
      expect(t.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.chevron_right)).onPressed, isNull);
      await t.ensureVisible(find.byIcon(Icons.chevron_left));
      await t.tap(find.byIcon(Icons.chevron_left));
      await t.pumpAndSettle();
      expect(server.sent('/api/v1/me/attendance').last.queryParameters['month'], '2026-11');
    });
  });

  group('My staff', () {
    testWidgets('only for those who may see it', (t) async {
      await pump(t);
      await open(t);
      expect(find.text('My staff'), findsNothing);
      expect(server.sent('/api/v1/attendance'), isEmpty);
    });

    testWidgets('counts and people of today, more on request', (t) async {
      server.canSeeStaff = true;
      await pump(t);
      await open(t);
      await t.tap(find.text('My staff'));
      await t.pumpAndSettle();
      final q = server.sent('/api/v1/attendance').single.queryParameters;
      expect((q['from'], q['to']), ('2026-12-08', '2026-12-08'));
      expect(find.text('Sunil Patil'), findsOneWidget);
      expect(find.text('Not In'), findsOneWidget);
      expect(find.text('1 h 20 m late'), findsOneWidget);
      await t.tap(find.text('Show more'));
      await t.pumpAndSettle();
      expect(find.text('Neha Joshi'), findsOneWidget);
      expect(find.text('Sunil Patil'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
    });
  });

  testWidgets('fits a small phone with large text', (t) async {
    server
      ..openId = 'session-1'
      ..canSeeStaff = true
      ..wallet = 123456;
    now = DateTime.utc(2026, 12, 8, 14);
    await pump(t);
    t.view.physicalSize = const Size(320, 640);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpAndSettle();
    await open(t);
    expect(t.takeException(), isNull);
    await t.tap(find.text('My staff'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
