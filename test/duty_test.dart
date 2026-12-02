import 'dart:async';
import 'dart:convert';

import 'package:branch_ops/features/duty/application/duty_controller.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/duty/data/duty_repository.dart';
import 'package:branch_ops/features/duty/data/location_queue.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _perms = [
  'SHIPMENT_READ',
  'MANIFEST_READ',
  'DELIVERY_READ',
  'DELIVERY_DELIVER',
  'DELIVERY_UPLOAD',
  'DASHBOARD_READ',
];
const _queueKey = 'duty.locationQueue.user-1';
const _startedAt = '2026-12-02T10:00:00Z';

enum _Locations { ok, offline, timeout, notOnDuty, duplicate }

class _Server {
  bool onDuty = false;
  _Locations locations = _Locations.ok;

  /// POST /me/duty/end cannot reach the server.
  bool endOffline = false;
  final requests = <RequestOptions>[];

  /// Every POST /me/locations body as sent, including ones that failed.
  final batches = <List<Map<String, dynamic>>>[];

  List<String> get paths => [for (final r in requests) '${r.method} ${r.path}'];

  Future<FakeResponse> handle(RequestOptions r) async {
    requests.add(r);
    switch (r.path) {
      case '/api/v1/me/duty':
        return (status: 200, body: ok(onDuty ? dutyJson(startedAt: _startedAt) : null));
      case '/api/v1/me/duty/start':
        onDuty = true;
        return (status: 200, body: ok(dutyJson(startedAt: _startedAt)));
      case '/api/v1/me/duty/end':
        if (endOffline) throw DioException(requestOptions: r, type: DioExceptionType.connectionError);
        onDuty = false;
        return (status: 200, body: ok(null));
      case '/api/v1/me/locations':
        final points = ((r.data as Map)['points'] as List).cast<Map<String, dynamic>>();
        batches.add(points);
        if (!onDuty) return (status: 409, body: errorBody('Not on duty', code: 'NOT_ON_DUTY'));
        switch (locations) {
          case _Locations.offline:
            throw DioException(requestOptions: r, type: DioExceptionType.connectionError);
          case _Locations.timeout:
            locations = _Locations.ok; // the next attempt gets through
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          case _Locations.notOnDuty:
            return (status: 409, body: errorBody('Not on duty', code: 'NOT_ON_DUTY'));
          case _Locations.duplicate:
            return (status: 409, body: errorBody('Duplicate', code: 'DUPLICATE_RESOURCE'));
          case _Locations.ok:
            return (status: 200, body: ok({'accepted': points.length, 'dropped': 0}));
        }
      case '/api/v1/me/drs':
        return (
          status: 200,
          body: ok([
            {
              'deliveryUserId': 'u-1',
              'deliveryBranchId': 'branch-1',
              'runDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
              'drsNumber': 'DRS-001',
              'shipmentCount': 1,
              'deliveredCount': 0,
              'pendingCount': 1,
            },
          ]),
        );
      case '/api/v1/me/thc':
        return (status: 200, body: ok(<Object>[]));
      default:
        return (status: 200, body: ok(null));
    }
  }
}

void main() {
  late FakeDutyLocation gps;
  late _Server server;
  late int tick;

  setUp(() {
    gps = FakeDutyLocation();
    server = _Server();
    tick = 0;
  });

  /// Each reading of the clock is one second later, so every point has its own time.
  DateTime clock() => DateTime.utc(2026, 12, 2, 10, 1).add(Duration(seconds: tick++));

  Future<ProviderContainer> pump(
    WidgetTester t, {
    List<String> roles = const ['DELIVERY_PERSON'],
    Map<String, Object> prefs = const {},
  }) => pumpSignedInApp(
    t,
    server.handle,
    roles: roles,
    permissions: _perms,
    prefs: prefs,
    overrides: [dutyLocationSourceProvider.overrideWithValue(gps), dutyClockProvider.overrideWithValue(clock)],
  );

  Future<void> emit(WidgetTester t, int n) async {
    for (var i = 0; i < n; i++) {
      gps.emit(12.97 + i / 1000, 77.59);
      await t.pump();
    }
    await t.pumpAndSettle();
  }

  int queued(ProviderContainer c) => switch (c.read(dutyControllerProvider)) {
    OnDuty(:final queued) => queued,
    _ => -1,
  };

  /// The app goes to the background and comes back.
  Future<void> resume(WidgetTester t) async {
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
  }

  Future<void> endDuty(WidgetTester t) async {
    await t.tap(find.text('End duty'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('End duty')));
    await t.pumpAndSettle();
  }

  Future<void> startDuty(WidgetTester t) async {
    await t.tap(find.text('Start duty'));
    await t.pumpAndSettle();
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
  }

  testWidgets('startDutyShowsDisclosureThenOnDuty', (t) async {
    final c = await pump(t);
    expect(find.text('Start duty'), findsOneWidget);
    expect(gps.tracking, isFalse);

    // Not now: nothing starts.
    await t.tap(find.text('Start duty'));
    await t.pumpAndSettle();
    expect(find.textContaining('only while you are on duty'), findsOneWidget);
    await t.tap(find.text('Not now'));
    await t.pumpAndSettle();
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/start')));

    await startDuty(t);
    expect(server.paths, contains('POST /api/v1/me/duty/start'));
    expect(gps.notificationRequests, 1, reason: 'Android 13+ notification permission asked at start');
    expect(gps.tracking, isTrue);
    expect(c.read(dutyControllerProvider), isA<OnDuty>());
    final since = DateFormat('HH:mm').format(DateTime.parse(_startedAt).toLocal());
    expect(find.text('On duty since $since'), findsOneWidget);
    expect(find.text('Waiting for location…'), findsOneWidget);
    expect(find.text('End duty'), findsOneWidget);

    gps.emit(12.971599, 77.594566, accuracy: 12.4);
    await t.pumpAndSettle();
    expect(find.textContaining('12.971599, 77.594566 ±12 m'), findsOneWidget);

    // Sampling and the notification are exactly as agreed; no background location.
    final s = dutyLocationSettings;
    expect(s.intervalDuration, const Duration(seconds: 60));
    expect(s.distanceFilter, 25);
    expect(s.foregroundNotificationConfig?.notificationTitle, 'On duty');
    expect(s.foregroundNotificationConfig?.notificationText, 'Sharing your location with your branch');
    expect(s.foregroundNotificationConfig?.enableWakeLock, isTrue);
  });

  testWidgets('permissionDeniedDutyNotStarted', (t) async {
    gps.permission = LocationPermission.denied;
    gps.onRequest = LocationPermission.denied;
    final c = await pump(t);
    await startDuty(t);

    expect(gps.permissionRequests, 1);
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/start')));
    expect(gps.tracking, isFalse);
    expect(c.read(dutyControllerProvider), isA<DutyError>());
    expect(find.textContaining('location permission'), findsOneWidget);
    expect(find.text('Start duty'), findsOneWidget, reason: 'can try again');
  });

  testWidgets('locationOffBlocksDuty', (t) async {
    gps.enabled = false;
    await pump(t);
    await startDuty(t);

    expect(gps.permissionRequests, 0);
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/start')));
    expect(gps.tracking, isFalse);
    expect(find.textContaining('Turn on location'), findsOneWidget);
  });

  testWidgets('positionsQueuedAndFlushedInBatches', (t) async {
    server.onDuty = true;
    final c = await pump(t);

    await emit(t, 19);
    expect(server.batches, isEmpty, reason: 'waits for 20 points or 60 s');
    expect(queued(c), 19);
    expect(find.text('19 queued'), findsOneWidget);

    await emit(t, 1);
    expect(server.batches.single, hasLength(20));
    expect(queued(c), 0);
    final p = server.batches.single.first;
    expect(p['at'], '2026-12-02T10:01:00.000Z', reason: "the fix's own time, UTC, millisecond precision");
    expect(p['latitude'], 12.97);
    expect(p['longitude'], 77.59);
    expect(p['accuracyM'], 12);
    expect(p['speed'], 2.5);

    await emit(t, 3);
    expect(server.batches, hasLength(1));
    await t.pump(const Duration(seconds: 60));
    await t.pumpAndSettle();
    expect(server.batches, hasLength(2), reason: 'flushed by the 60 s timer');
    expect(server.batches.last, hasLength(3));
  });

  testWidgets('offlineKeepsQueueThenFlushes', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    server.locations = _Locations.offline;

    await emit(t, 130);
    expect(queued(c), 130);
    expect(find.text('130 queued'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect((jsonDecode(prefs.getString(_queueKey)!) as List), hasLength(130), reason: 'kept on the phone');

    // Back online, first send times out (the server may have stored it): resent with the same times.
    server.locations = _Locations.timeout;
    server.batches.clear();
    await t.pump(const Duration(seconds: 60));
    await t.pumpAndSettle();
    expect([for (final b in server.batches) b.length], [100], reason: 'a failed send waits for the next flush');
    expect(queued(c), 130);
    await t.pump(const Duration(seconds: 60));
    await t.pumpAndSettle();
    expect([for (final b in server.batches) b.length], [100, 100, 30], reason: 'at most 100 per POST');
    expect(
      [for (final p in server.batches[1]) p['at']],
      [for (final p in server.batches[0]) p['at']],
      reason: 'retry carries identical timestamps',
    );
    expect(queued(c), 0);
    expect(prefs.getString(_queueKey), isNull);
  });

  test('queueCapDropsOldest', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    QueuedPoint point(int i) =>
        QueuedPoint.at(DateTime.utc(2026, 12, 2).add(Duration(seconds: i)), latitude: i.toDouble(), longitude: 0);

    final q = await LocationQueue.open(prefs, 'user-1');
    for (var i = 0; i < 2005; i++) {
      await q.add(point(i));
    }
    expect(q.length, 2000);
    expect(q.takeBatch(1).single.latitude, 5, reason: 'oldest dropped first');

    final reopened = await LocationQueue.open(prefs, 'user-1');
    expect(reopened.length, 2000, reason: 'survives a restart');
    expect(reopened.takeBatch(1).single.at, point(5).at);

    // Points dropped by the cap while a batch is in flight are not removed twice.
    final batch = reopened.takeBatch(100);
    expect(batch.first.latitude, 5);
    for (var i = 2005; i < 2008; i++) {
      await reopened.add(point(i));
    }
    await reopened.remove(batch.length);
    expect(reopened.length, 1903);
    expect(reopened.takeBatch(1).single.latitude, 105);

    await reopened.clear();
    expect((await LocationQueue.open(prefs, 'user-1')).length, 0);
    expect((await LocationQueue.open(prefs, 'user-2')).length, 0, reason: 'one queue per user');
  });

  testWidgets('notOnDuty409ClearsQueue', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    server.locations = _Locations.notOnDuty;

    await emit(t, 20);
    expect(server.batches, hasLength(1));
    expect(c.read(dutyControllerProvider), isA<OffDuty>());
    expect(gps.tracking, isFalse, reason: 'service stopped');
    expect(find.text('Start duty'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_queueKey), isNull);
  });

  testWidgets('duplicate409KeepsDutyAndDropsBatch', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    server.locations = _Locations.duplicate;

    await emit(t, 20);
    expect(server.batches, hasLength(1));
    expect(c.read(dutyControllerProvider), isA<OnDuty>());
    expect(queued(c), 0, reason: 'already stored by the request that won the race');
    expect(gps.tracking, isTrue);

    server.locations = _Locations.ok;
    await t.pump(const Duration(seconds: 60));
    await t.pumpAndSettle();
    expect(server.batches, hasLength(1), reason: 'not resent');
  });

  testWidgets('endDutyFlushesThenEnds', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    await emit(t, 3);

    await t.tap(find.text('End duty'));
    await t.pumpAndSettle();
    expect(find.text('End duty?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/end')));

    await t.tap(find.text('End duty'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('End duty')));
    await t.pumpAndSettle();

    final send = server.paths.indexOf('POST /api/v1/me/locations');
    final end = server.paths.indexOf('POST /api/v1/me/duty/end');
    expect(send, isNonNegative);
    expect(end, greaterThan(send), reason: 'queued points sent before the session closes');
    expect(server.batches.single, hasLength(3));
    expect(c.read(dutyControllerProvider), isA<OffDuty>());
    expect(gps.tracking, isFalse);
    expect(find.text('Start duty'), findsOneWidget);

    // Off duty: nothing is collected or sent.
    gps.emit(1, 2);
    await t.pump(const Duration(seconds: 120));
    await t.pumpAndSettle();
    expect(server.batches, hasLength(1));
  });

  testWidgets('reopenWhileOnDutyRestartsTracking', (t) async {
    server.onDuty = true;
    final left = QueuedPoint.at(DateTime.utc(2026, 12, 2, 10, 0, 30, 123), latitude: 1, longitude: 2);
    final c = await pump(
      t,
      prefs: {
        _queueKey: jsonEncode([left.toJson()]),
      },
    );

    expect(server.paths, contains('GET /api/v1/me/duty'));
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/start')));
    expect(find.text('Continue'), findsNothing, reason: 'no disclosure on reopen');
    expect(gps.tracking, isTrue);
    expect(c.read(dutyControllerProvider), isA<OnDuty>());
    expect(find.textContaining('On duty since'), findsOneWidget);
    expect(server.batches.single.single['at'], '2026-12-02T10:00:30.123Z', reason: 'left-over points sent on start');
  });

  testWidgets('runBlockedOffDuty', (t) async {
    final c = await pump(t);
    await t.tap(find.text('DRS-001'));
    await t.pumpAndSettle();
    expect(find.text('Start duty to open your runs.'), findsOneWidget);
    expect(server.paths, isNot(contains('GET /api/v1/shipment-movement/drs/detail')));

    // Direct links are blocked as well.
    rootMessengerKey.currentState!.removeCurrentSnackBar();
    await t.pumpAndSettle();
    unawaited(c.read(routerProvider).push('/pod?shipmentId=s1')); // as the shipment page opens it
    await t.pumpAndSettle();
    expect(c.read(routerProvider).state.matchedLocation, '/home');
    expect(find.text('Start duty to open your runs.'), findsOneWidget);

    // On duty the run opens.
    rootMessengerKey.currentState!.removeCurrentSnackBar();
    await t.pumpAndSettle();
    await startDuty(t);
    await t.tap(find.text('DRS-001'));
    await t.pumpAndSettle();
    expect(server.paths, contains('GET /api/v1/shipment-movement/drs/detail'));
  });

  testWidgets('notificationsRefusedBlocksDuty', (t) async {
    gps.notificationsAllowed = false;
    final c = await pump(t);
    await startDuty(t);

    expect(gps.notificationRequests, 1);
    expect(server.paths, isNot(contains('POST /api/v1/me/duty/start')));
    expect(gps.tracking, isFalse);
    expect(c.read(dutyControllerProvider), isA<DutyError>());
    expect(find.textContaining('allow notifications'), findsOneWidget);
    expect(find.textContaining('Settings'), findsOneWidget);
  });

  testWidgets('endOfflineStopsTrackingImmediately', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    await emit(t, 3);
    server.locations = _Locations.offline;
    server.endOffline = true;

    await endDuty(t);
    expect(gps.tracking, isFalse, reason: 'service stopped even though the server is unreachable');
    expect(c.read(dutyControllerProvider), isA<OffDuty>().having((s) => s.pendingEnd, 'pendingEnd', isTrue));
    expect(find.text(pendingEndMessage), findsWidgets);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('duty.pendingEnd.user-1'), isTrue, reason: 'survives a restart');
    expect((jsonDecode(prefs.getString(_queueKey)!) as List), hasLength(3), reason: 'unsent points kept');

    // Nothing collected while the end is pending; runs stay closed.
    gps.emit(1, 2);
    await t.pump(const Duration(seconds: 120));
    await t.pumpAndSettle();
    expect(jsonDecode(prefs.getString(_queueKey)!) as List, hasLength(3));
    rootMessengerKey.currentState!.removeCurrentSnackBar();
    await t.pumpAndSettle();
    await t.tap(find.text('DRS-001'));
    await t.pumpAndSettle();
    expect(find.text(dutyRequiredMessage), findsOneWidget);
  });

  testWidgets('pendingEndRetriedOnResume', (t) async {
    server.onDuty = true;
    final c = await pump(t);
    await emit(t, 3);
    server.locations = _Locations.offline;
    server.endOffline = true;
    await endDuty(t);
    final ends = server.paths.where((p) => p == 'POST /api/v1/me/duty/end').length;

    server.locations = _Locations.ok;
    server.endOffline = false;
    server.requests.clear();
    await resume(t);

    final send = server.paths.indexOf('POST /api/v1/me/locations');
    final end = server.paths.indexOf('POST /api/v1/me/duty/end');
    expect(send, isNonNegative, reason: 'queued points sent first');
    expect(end, greaterThan(send));
    expect(ends, 1);
    expect(c.read(dutyControllerProvider), isA<OffDuty>().having((s) => s.pendingEnd, 'pendingEnd', isFalse));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('duty.pendingEnd.user-1'), isNull);
    expect(prefs.getString(_queueKey), isNull);
    expect(gps.tracking, isFalse);
  });

  testWidgets('pendingEndRetriedAtAppStart', (t) async {
    server.onDuty = true;
    final c = await pump(t, prefs: {'duty.pendingEnd.user-1': true});

    expect(server.paths, contains('POST /api/v1/me/duty/end'));
    expect(server.paths, isNot(contains('GET /api/v1/me/duty')), reason: 'does not resume the session being ended');
    expect(gps.tracking, isFalse);
    expect(c.read(dutyControllerProvider), isA<OffDuty>().having((s) => s.pendingEnd, 'pendingEnd', isFalse));
  });

  testWidgets('locationOffShowsWarningThenClears', (t) async {
    server.onDuty = true;
    await pump(t);

    gps.fail(const LocationServiceDisabledException());
    await t.pumpAndSettle();
    expect(find.text(locationOffWarning), findsOneWidget);

    gps.emit(12.97, 77.59);
    await t.pumpAndSettle();
    expect(find.text(locationOffWarning), findsNothing);

    gps.fail(const PermissionDeniedException('revoked'));
    await t.pumpAndSettle();
    expect(find.text(permissionOffWarning), findsOneWidget);
  });

  testWidgets('restoreWithPermissionRevokedShowsWarning', (t) async {
    server.onDuty = true;
    gps.permission = LocationPermission.denied;
    final c = await pump(t);

    expect(c.read(dutyControllerProvider), isA<OnDuty>());
    expect(find.text(permissionOffWarning), findsOneWidget);
    expect(gps.tracking, isFalse);
    expect(gps.permissionRequests, 0, reason: 'never prompts from the background');

    // Allowed again in Settings, back to the app: stream resubscribed, warning gone.
    gps.permission = LocationPermission.whileInUse;
    await resume(t);
    expect(gps.tracking, isTrue);
    expect(find.text(permissionOffWarning), findsNothing);
  });

  testWidgets('signOutWhileOnDutyEndsDutyFirst', (t) async {
    server.onDuty = true;
    await pump(t);
    await t.tap(find.byTooltip('Menu'));
    await t.pumpAndSettle();
    await t.tap(find.text('Sign out'));
    await t.pumpAndSettle();
    expect(find.text('End duty and sign out?'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'End duty and sign out'));
    await t.pumpAndSettle();

    final end = server.paths.indexOf('POST /api/v1/me/duty/end');
    final logout = server.paths.indexOf('POST /api/v1/auth/logout');
    expect(end, isNonNegative);
    expect(logout, greaterThan(end), reason: 'ended while the token is still valid');
    expect(gps.tracking, isFalse);
    expect(find.text('Sign in with your branch account'), findsOneWidget);
  });

  testWidgets('signOutWhenEndFailsOffersSignOutAnyway', (t) async {
    server.onDuty = true;
    await pump(t);
    server.endOffline = true;
    await t.tap(find.byTooltip('Menu'));
    await t.pumpAndSettle();
    await t.tap(find.text('Sign out'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'End duty and sign out'));
    await t.pumpAndSettle();

    expect(gps.tracking, isFalse);
    expect(find.text('Duty not closed on the server'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Sign out anyway'));
    await t.pumpAndSettle();
    expect(find.text('Sign in with your branch account'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('duty.pendingEnd.user-1'), isTrue, reason: 'retried at next sign-in');
  });

  testWidgets('branchManagerHomeUnchanged', (t) async {
    await pump(t, roles: const ['BRANCH_MANAGER']);
    expect(find.text('Start duty'), findsNothing);
    expect(find.textContaining('On duty'), findsNothing);
    expect(server.paths, isNot(contains('GET /api/v1/me/duty')));
    expect(gps.streamsOpened, 0);
  });
}
