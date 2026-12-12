import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:branch_ops/features/drs/data/my_deliveries.dart';
import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> item(String id, {String? pod, String? reason, String? deliveredAt, String? contact = '98'}) => {
  'shipmentId': id,
  'trackingNumber': 'AWB-$id',
  'shipmentNumber': 'S-$id',
  'drsNumber': 'DRS-1',
  'receiverName': 'R $id',
  'receiverAddress': 'Addr $id',
  'receiverContact': contact,
  'codAmount': 450,
  'assignedAt': '2026-12-10T04:00:00Z',
  'deliveredAt': deliveredAt,
  'podState': pod,
  'podReason': reason,
};

void main() {
  group('data', () {
    test('deliveries parses lists and counts', () async {
      final adapter = FakeAdapter(
        (r) async => switch (r.path) {
          '/api/v1/me/deliveries' => (
            status: 200,
            body: ok({
              'pending': [item('p1')],
              'delivered': [
                item('d1', pod: 'REJECTED', reason: 'photo not clear', deliveredAt: '2026-12-09T08:00:00Z'),
              ],
              'podPending': [
                item('d1', pod: 'REJECTED', reason: 'photo not clear', deliveredAt: '2026-12-09T08:00:00Z'),
              ],
              'counts': {'pending': 1, 'delivered': 1, 'podPending': 1, 'podRejected': 1},
            }),
          ),
          _ => (status: 404, body: errorBody('nope')),
        },
      );
      final repo = MyWorkRepository(
        ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter),
      );

      final d = await repo.deliveries();

      expect(d.pending.single.shipmentId, 'p1');
      expect(d.pending.single.trackingNumber, 'AWB-p1');
      expect(d.pending.single.receiverContact, '98');
      expect(d.pending.single.codAmount, 450);
      expect(d.pending.single.podState, isNull);
      final del = d.delivered.single;
      expect(del.podState, PodState.rejected);
      expect(del.podReason, 'photo not clear');
      expect(del.deliveredAt, DateTime.utc(2026, 12, 9, 8));
      expect(d.podPending.single.shipmentId, 'd1');
      expect((d.pendingCount, d.deliveredCount, d.podPendingCount, d.podRejectedCount), (1, 1, 1, 1));
    });
  });

  group('tabs', () {
    const perms = ['DELIVERY_READ', 'DELIVERY_UPLOAD', 'DELIVERY_DELIVER', 'DASHBOARD_READ'];
    final now = DateTime.now().toUtc();
    late Map<String, dynamic> body;

    Map<String, dynamic> full() => {
      'pending': [item('p1'), item('p2', contact: null)],
      'delivered': [
        item('d1', pod: 'APPROVED', deliveredAt: now.subtract(const Duration(minutes: 5)).toIso8601String()),
        item(
          'd2',
          pod: 'REJECTED',
          reason: 'photo not clear',
          deliveredAt: now.subtract(const Duration(days: 1)).toIso8601String(),
        ),
        item('d3', pod: 'NONE', deliveredAt: now.subtract(const Duration(days: 2)).toIso8601String()),
      ],
      'podPending': [
        item(
          'd2',
          pod: 'REJECTED',
          reason: 'photo not clear',
          deliveredAt: now.subtract(const Duration(days: 1)).toIso8601String(),
        ),
        item('d3', pod: 'NONE', deliveredAt: now.subtract(const Duration(days: 2)).toIso8601String()),
      ],
      'counts': {'pending': 2, 'delivered': 3, 'podPending': 2, 'podRejected': 1},
    };

    Future<ProviderContainer> open(WidgetTester t, {List<String> roles = const ['DELIVERY_PERSON']}) => pumpSignedInApp(
      t,
      (r) async => switch (r.path) {
        '/api/v1/me/deliveries' => (status: 200, body: ok(body)),
        '/api/v1/me/duty' => (status: 200, body: ok(dutyJson())),
        '/api/v1/me/locations' => (status: 200, body: ok({'accepted': 0, 'dropped': 0})),
        '/api/v1/me/drs' => (status: 200, body: ok([])),
        '/api/v1/me/thc' => (status: 200, body: ok([])),
        _ => (status: 200, body: ok(null)),
      },
      roles: roles,
      permissions: perms,
      overrides: [dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation())],
    );

    setUp(() => body = full());

    testWidgets('shows three tabs with counts', (t) async {
      await open(t);
      expect(find.byKey(const Key('tab-pending')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('tab-pending')), matching: find.text('2')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('tab-delivered')), matching: find.text('3')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('tab-pod')), matching: find.text('2')), findsOneWidget);
    });

    testWidgets('pending card shows Call Map Deliver', (t) async {
      await open(t);
      expect(find.text('R p1'), findsOneWidget);
      expect(find.text('Addr p1'), findsOneWidget);
      expect(find.text('Deliver'), findsNWidgets(2));
      expect(find.text('Map'), findsNWidgets(2));
      expect(find.text('Call'), findsOneWidget);
      expect(find.textContaining('S-p1'), findsOneWidget, reason: 'the shipment no. is shown, not the AWB');
      expect(find.textContaining('AWB-p1'), findsNothing);
    });

    testWidgets('delivered grouped by day', (t) async {
      await open(t);
      await t.tap(find.byKey(const Key('tab-delivered')));
      await t.pumpAndSettle();
      expect(find.text('Today · 1'), findsOneWidget);
      expect(find.text('Yesterday · 1'), findsOneWidget);
      expect(find.text('POD approved'), findsOneWidget);
    });

    testWidgets('POD tab lists rejected first with reason', (t) async {
      await open(t);
      await t.tap(find.byKey(const Key('tab-pod')));
      await t.pumpAndSettle();
      expect(find.text('Rejected: photo not clear'), findsOneWidget);
      expect(find.text('No photo yet'), findsOneWidget);
      expect(t.getTopLeft(find.text('Upload again')).dy, lessThan(t.getTopLeft(find.text('Upload POD')).dy));
    });

    testWidgets('Upload again opens after-delivery POD', (t) async {
      final c = await open(t);
      await t.tap(find.byKey(const Key('tab-pod')));
      await t.pumpAndSettle();
      await t.tap(find.text('Upload again'));
      await t.pumpAndSettle();
      expect(c.read(routerProvider).state.uri.toString(), '/pod?shipmentId=d2&after=1');
    });

    testWidgets('empty POD tab says All photos uploaded', (t) async {
      body = {
        ...full(),
        'podPending': [],
        'counts': {'pending': 2, 'delivered': 3, 'podPending': 0, 'podRejected': 0},
      };
      await open(t);
      await t.tap(find.byKey(const Key('tab-pod')));
      await t.pumpAndSettle();
      expect(find.text('All photos uploaded'), findsOneWidget);
    });

    testWidgets('Delivery Operator gets the upload buttons too', (t) async {
      await open(t, roles: const ['DELIVERY_OPERATOR']);
      await t.tap(find.byKey(const Key('tab-pod')));
      await t.pumpAndSettle();
      expect(find.text('Upload again'), findsOneWidget);
      expect(find.text('Upload POD'), findsOneWidget);
      expect(find.text('Ask the office to upload'), findsNothing);
    });
  });
}
