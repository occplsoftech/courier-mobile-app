import 'package:branch_ops/features/drs/presentation/my_deliveries_tabs.dart';

import 'dart:async';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:branch_ops/features/drs/presentation/drs_camera.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

WidgetTester tester(WidgetTester t) => t;

void main() {
  group('repository', () {
    test('check and start hit the right endpoints', () async {
      final adapter = FakeAdapter(
        (r) async => switch (r.path) {
          '/api/v1/me/drs/check' => (
            status: 200,
            body: ok({
              'ok': true,
              'mine': false,
              'shipmentId': 's-1',
              'trackingNumber': 'AWB1',
              'kind': 'LOCAL_BOOKING',
              'receiverName': 'Asha',
              'area': '411038',
              'codAmount': 250,
            }),
          ),
          '/api/v1/me/drs' => (
            status: 200,
            body: ok({
              'drsNumber': 'DRS-9',
              'rows': [
                {'shipmentId': 's-1', 'trackingNumber': 'AWB1', 'ok': true},
                {'shipmentId': 's-2', 'trackingNumber': 'AWB2', 'ok': false, 'reason': 'Already on another DRS.'},
              ],
            }),
          ),
          _ => (status: 404, body: errorBody('nope')),
        },
      );
      final repo = MyWorkRepository(
        ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter),
      );

      final c = await repo.checkSelfDrs('AWB1');
      expect(c.ok, isTrue);
      expect(c.mine, isFalse);
      expect(c.shipmentId, 's-1');
      expect(c.number, 'AWB1');
      expect(c.kind, 'LOCAL_BOOKING');
      expect(c.codAmount, 250);
      expect(adapter.requests.last.queryParameters['number'], 'AWB1');

      final r = await repo.startSelfDrs(['s-1', 's-2'], vehicleId: 'v-1');
      expect(adapter.requests.last.method, 'POST');
      expect(adapter.requests.last.data, {
        'shipmentIds': ['s-1', 's-2'],
        'vehicleId': 'v-1',
      });
      expect(r.drsNumber, 'DRS-9');
      expect(r.rows.map((x) => x.ok), [true, false]);
      expect(r.rows.last.reason, 'Already on another DRS.');
    });

    test('shows the shipment no., not the AWB, when the server sends both', () {
      final c = SelfDrsCheck.fromJson({'ok': true, 'trackingNumber': 'AWB1', 'shipmentNumber': 'S-1'}, 'AWB1-001');
      expect(c.number, 'S-1');
      final r = SelfDrsResult.fromJson({
        'drsNumber': 'DRS-9',
        'rows': [
          {'shipmentId': 's-1', 'trackingNumber': 'AWB1', 'shipmentNumber': 'S-1', 'ok': true},
          {'shipmentId': 's-2', 'trackingNumber': 'AWB2', 'ok': true},
        ],
      });
      expect(r.rows.map((x) => x.number), ['S-1', 'AWB2'], reason: 'an older server without it: the AWB');
    });
  });

  group('screen', () {
    const perms = [
      'SHIPMENT_READ',
      'MANIFEST_READ',
      'DELIVERY_READ',
      'DELIVERY_UPLOAD',
      'DELIVERY_DELIVER',
      'DASHBOARD_READ',
    ];
    final today = DateTime.now();
    String day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    late List<RequestOptions> seen;
    late int posts;
    late bool loseFirstPost;
    late bool onDuty;
    late bool taken;

    Map<String, dynamic> check(String n) => switch (n) {
      'AWB1' => {
        'ok': !taken,
        'mine': taken,
        'shipmentId': 's-1',
        'trackingNumber': 'AWB1',
        'kind': 'LOCAL_BOOKING',
        'receiverName': 'Asha',
        'area': '411038',
        'codAmount': 250,
        'reason': taken ? 'Already on your DRS.' : null,
      },
      'AWB2' || 'S-2' => {
        'ok': true,
        'shipmentId': 's-2',
        'trackingNumber': 'AWB2',
        'kind': 'IN_SCANNED',
        'receiverName': 'Vikas',
        'area': '411007',
      },
      _ => {'ok': false, 'trackingNumber': n, 'reason': 'Not at your branch.'},
    };

    FakeHandler server() {
      seen = [];
      return (r) async {
        seen.add(r);
        if (r.path == '/api/v1/me/drs' && r.method == 'POST') {
          posts++;
          taken = true;
          if (loseFirstPost && posts == 1) throw DioException.connectionError(requestOptions: r, reason: 'lost');
          final ids = (r.data as Map)['shipmentIds'] as List;
          return (
            status: 200,
            body: ok({
              'drsNumber': ids.contains('s-1') ? 'DRS-9' : null,
              'rows': [
                for (final id in ids)
                  {
                    'shipmentId': id,
                    'trackingNumber': id == 's-1' ? 'AWB1' : 'AWB2',
                    'ok': id == 's-1',
                    'reason': id == 's-1' ? null : 'Already on another DRS.',
                  },
              ],
            }),
          );
        }
        return switch (r.path) {
          '/api/v1/me/drs/check' => (status: 200, body: ok(check(r.queryParameters['number'] as String))),
          '/api/v1/me/drs' => (
            status: 200,
            body: ok([
              if (taken)
                {
                  'deliveryUserId': 'u-1',
                  'deliveryBranchId': 'branch-1',
                  'runDate': day(today),
                  'drsNumber': 'DRS-9',
                  'shipmentCount': 1,
                },
            ]),
          ),
          '/api/v1/me/duty' => (status: 200, body: ok(onDuty ? dutyJson() : null)),
          '/api/v1/me/locations' => (status: 200, body: ok({'accepted': 0, 'dropped': 0})),
          '/api/v1/me/thc' => (status: 200, body: ok([])),
          '/api/v1/shipment-movement/drs/detail' => (status: 200, body: ok({'drsNumber': 'DRS-9', 'shipments': []})),
          _ => (status: 200, body: ok(null)),
        };
      };
    }

    late void Function(String code) scanCode;

    Future<void> scan(WidgetTester t, String code) async {
      scanCode(code);
      await t.pumpAndSettle();
    }

    Future<ProviderContainer> open(WidgetTester t, {List<String> roles = const ['DELIVERY_OPERATOR']}) async {
      final c = await pumpSignedInApp(
        t,
        server(),
        roles: roles,
        permissions: perms,
        overrides: [
          dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation()),
          // No real camera in tests: the strip shows a marker and hands its callback to the test.
          drsCameraProvider.overrideWithValue((onCode) {
            scanCode = onCode;
            return const Text('camera on');
          }),
        ],
      );
      return c;
    }

    setUp(() {
      posts = 0;
      loseFirstPost = false;
      onDuty = true;
      taken = false;
    });

    Future<void> type(WidgetTester t, String n) async {
      if (find.byKey(const Key('self-drs-number')).evaluate().isEmpty) {
        await t.tap(find.text('Type no.'));
        await t.pumpAndSettle();
      }
      await t.enterText(find.byKey(const Key('self-drs-number')), n);
      await t.tap(find.text('Add'));
      await t.pumpAndSettle();
    }

    Future<void> openScreen(WidgetTester t) async {
      await t.tap(find.text('Make my DRS'));
      await t.pumpAndSettle();
    }

    testWidgets('my work shows Make my DRS and opens it', (t) async {
      await open(t);
      expect(find.text('Make my DRS'), findsOneWidget);
      await openScreen(t);
      expect(find.text('camera on'), findsOneWidget);
    });

    testWidgets('Make my DRS sits above the assigned shipments list, right under the duty card', (t) async {
      await open(t);
      final button = t.getTopLeft(find.text('Make my DRS')).dy;
      expect(button, lessThan(t.getTopLeft(find.byType(MyDeliveriesTabs)).dy));
    });

    testWidgets('opens on the camera with a big counter; typing is one tap away', (t) async {
      await open(t);
      await openScreen(t);
      expect(find.text('camera on'), findsOneWidget);
      expect(find.byKey(const Key('self-drs-number')), findsNothing, reason: 'the field opens on Type no.');
      expect(tester(t).widget<Text>(find.byKey(const Key('self-drs-count'))).data, '0');
      expect(find.text('ready for your DRS'), findsOneWidget);
      expect(find.text('Type no.'), findsOneWidget);
      expect(find.text('Take 0 on my DRS'), findsOneWidget);
    });

    testWidgets('a camera scan adds the shipment, shows what it is and counts it', (t) async {
      await open(t);
      await openScreen(t);
      await scan(t, ' awb1 ');
      expect(seen.last.queryParameters['number'], 'AWB1');
      expect(tester(t).widget<Text>(find.byKey(const Key('self-drs-count'))).data, '1');
      expect(find.text('AWB1 added · Asha'), findsOneWidget);
      expect(find.text('camera on'), findsOneWidget, reason: 'the camera stays on for the next one');
      await scan(t, 'AWB1');
      expect(find.text('Already in the list'), findsOneWidget);
      await scan(t, 'AWB7');
      expect(find.text('AWB7: Not at your branch.'), findsOneWidget);
      expect(tester(t).widget<Text>(find.byKey(const Key('self-drs-count'))).data, '1');
    });

    testWidgets('Type no. pauses the camera; Add clears the field for the next; Scan brings the camera back', (
      t,
    ) async {
      await open(t);
      await openScreen(t);
      await t.tap(find.text('Type no.'));
      await t.pumpAndSettle();
      expect(find.text('camera on'), findsNothing);
      expect(find.text('Camera paused · tap to scan'), findsOneWidget);
      await type(t, 'AWB1');
      expect(tester(t).widget<TextField>(find.byKey(const Key('self-drs-number'))).controller!.text, isEmpty);
      expect(find.byKey(const Key('self-drs-number')), findsOneWidget, reason: 'stays open for the next number');
      expect(find.textContaining('typed'), findsOneWidget);
      await t.tap(find.text('Scan'));
      await t.pumpAndSettle();
      expect(find.text('camera on'), findsOneWidget);
      expect(find.byKey(const Key('self-drs-number')), findsNothing);
      await t.tap(find.text('Type no.'));
      await t.pumpAndSettle();
      await t.tap(find.text('Camera paused · tap to scan'));
      await t.pumpAndSettle();
      expect(find.text('camera on'), findsOneWidget);
    });

    testWidgets('typed number shows green row', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, ' awb1 ');
      expect(seen.last.queryParameters['number'], 'AWB1');
      expect(find.text('AWB1'), findsOneWidget);
      expect(find.text('Booked here'), findsOneWidget);
      expect(find.textContaining('Asha ·'), findsOneWidget, reason: 'the row; the banner says AWB1 added · Asha');
      expect(find.text('AWB1 added · Asha'), findsOneWidget);
      expect(find.text('Take 1 on my DRS'), findsOneWidget);
    });

    testWidgets('bad number shows red row with reason', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'AWB7');
      expect(find.text('Not at your branch. · typed'), findsOneWidget);
      expect(find.text('Take 0 on my DRS'), findsOneWidget);
      await t.tap(find.text('Take 0 on my DRS'));
      await t.pump();
      expect(find.text('Scan a shipment first'), findsOneWidget);
    });

    testWidgets('duplicate scan shows Already in the list', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'AWB1');
      await type(t, 'awb1');
      expect(find.text('Already in the list'), findsOneWidget);
      expect(find.text('AWB1'), findsOneWidget);
    });

    testWidgets('confirm sends only ok ids and opens run', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'AWB1');
      await type(t, 'AWB7');
      await t.tap(find.text('Take 1 on my DRS'));
      await t.pumpAndSettle();
      expect(find.text('1 shipment goes out with you'), findsOneWidget);
      expect(find.textContaining('250'), findsWidgets);
      await t.tap(find.text('Confirm and go'));
      await t.pumpAndSettle();
      final post = seen.firstWhere((r) => r.method == 'POST' && r.path == '/api/v1/me/drs');
      expect((post.data as Map)['shipmentIds'], ['s-1']);
      final detail = seen.lastWhere((r) => r.path == '/api/v1/shipment-movement/drs/detail');
      expect(detail.queryParameters['drsNumber'] ?? detail.queryParameters['drs'], anyOf('DRS-9', isNull));
    });

    testWidgets('new DRS refreshes the My Deliveries tabs', (t) async {
      // Tall screen, like a phone: the tabs are built on home under Make my DRS.
      t.view.physicalSize = const Size(1080, 6000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await open(t);
      await openScreen(t);
      await type(t, 'AWB1');
      await t.tap(find.text('Take 1 on my DRS'));
      await t.pumpAndSettle();
      final before = seen.where((r) => r.path == '/api/v1/me/deliveries').length;
      await t.tap(find.text('Confirm and go'));
      await t.pumpAndSettle();
      await t.pageBack(); // from the run back to home
      await t.pumpAndSettle();
      final post = seen.indexWhere((r) => r.method == 'POST' && r.path == '/api/v1/me/drs');
      expect(
        seen.skip(post).where((r) => r.path == '/api/v1/me/deliveries').length,
        greaterThan(0),
        reason: 'Pending count on home must include the shipments just taken (before: $before)',
      );
    });

    testWidgets('partial result lists failed rows', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'AWB1');
      await type(t, 'AWB2');
      await t.tap(find.text('Take 2 on my DRS'));
      await t.pumpAndSettle();
      await t.tap(find.text('Confirm and go'));
      await t.pumpAndSettle();
      expect(find.text('Already on another DRS.'), findsOneWidget);
      expect(find.text('Open my run'), findsOneWidget);
    });

    testWidgets('lost answer is not sent twice', (t) async {
      loseFirstPost = true;
      await open(t);
      await openScreen(t);
      await type(t, 'AWB1');
      await t.tap(find.text('Take 1 on my DRS'));
      await t.pumpAndSettle();
      await t.tap(find.text('Confirm and go'));
      await t.pumpAndSettle();
      expect(posts, 1, reason: 'the answer was lost but AWB1 is now on my DRS: no second POST');
      expect(seen.where((r) => r.path == '/api/v1/me/drs/check').length, greaterThanOrEqualTo(2));
      expect(find.text('Take 1 on my DRS'), findsNothing);
    });

    testWidgets('route blocked when off duty', (t) async {
      onDuty = false;
      final c = await open(t);
      unawaited(c.read(routerProvider).push('/drs/self'));
      await t.pumpAndSettle();
      expect(c.read(routerProvider).state.matchedLocation, '/home');
    });

    testWidgets('office user cannot open /drs/self', (t) async {
      final c = await open(t, roles: const ['BOOKING_OPERATOR']);
      unawaited(c.read(routerProvider).push('/drs/self'));
      await t.pumpAndSettle();
      expect(c.read(routerProvider).state.matchedLocation, isNot('/drs/self'));
    });

    testWidgets('same shipment by two numbers is one row', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'AWB2');
      await type(t, 'S-2');
      expect(find.text('Already in the list'), findsOneWidget);
      expect(find.text('Take 1 on my DRS'), findsOneWidget);
    });

    testWidgets('failed row typed by shipment number stays red', (t) async {
      await open(t);
      await openScreen(t);
      await type(t, 'S-2');
      await t.tap(find.text('Take 1 on my DRS'));
      await t.pumpAndSettle();
      await t.tap(find.text('Confirm and go'));
      await t.pumpAndSettle();
      await t.tap(find.text('OK'));
      await t.pumpAndSettle();
      expect(find.text('AWB2'), findsOneWidget);
      expect(find.text('Already on another DRS. · typed'), findsOneWidget);
      expect(find.text('Take 0 on my DRS'), findsOneWidget);
    });
  });
}
