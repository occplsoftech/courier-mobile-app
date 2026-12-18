import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/api_exception.dart';
import 'package:branch_ops/features/dashboard/data/dashboard_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  DashboardRepository repo(FakeAdapter adapter) =>
      DashboardRepository(ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter));

  Future<FakeResponse> server(RequestOptions r) async {
    final q = r.queryParameters;
    return switch (r.path) {
      '/api/v1/dashboard/summary' => (
        status: 200,
        body: ok({
          'statistics': {'todayBookings': 12},
          'branchOverview': {
            'readyForManifest': 7,
            'manifestsAwaitingDispatch': 2,
            'podOverview': {'pendingUpload': 4},
          },
        }),
      ),
      '/api/v1/manifests/summary' => (status: 200, body: ok({'totalManifests': q['status'] == 'CREATED' ? 3 : 5})),
      '/api/v1/shipments/summary' when q.containsKey('deliveredDateFrom') => (status: 200, body: ok({'totalCount': 9})),
      '/api/v1/shipments/summary' when q.containsKey('bookingDateFrom') => (
        status: 200,
        body: ok({
          'totalCount': 7,
          'statusCounts': {'BOOKED': 6, 'CANCELLED': 1},
        }),
      ),
      '/api/v1/shipments/summary' => (
        status: 200,
        body: ok({
          'statusCounts': {'IN_SCAN': 6},
        }),
      ),
      _ => (status: 404, body: errorBody('no route')),
    };
  }

  test('maps every card from its documented source, filtered to the branch', () async {
    final adapter = FakeAdapter(server);
    final counts = await repo(adapter).load('branch-1');

    expect(
      counts.todayBookings,
      6,
      reason: 'booked today minus cancelled; statistics.todayBookings (12) is month-to-date',
    );
    expect(counts.pendingLoading, 7);
    expect(counts.loadingSheetsOpen, 3);
    expect(counts.pendingDispatch, 2);
    expect(counts.thcInTransit, 5);
    expect(counts.pendingDrs, 6);
    expect(counts.outForDelivery, 0, reason: 'status absent from counts means none');
    expect(counts.deliveredToday, 9);
    expect(counts.pendingPod, 4);
    expect(counts.failures, isEmpty);

    final branchScoped = adapter.requests.where((r) => r.path != '/api/v1/dashboard/summary');
    expect(
      branchScoped.every(
        (r) =>
            r.queryParameters['bookingBranchId'] == 'branch-1' || r.queryParameters['deliveryBranchId'] == 'branch-1',
      ),
      isTrue,
    );
  });

  test('a failed source leaves its cards empty instead of guessing', () async {
    final counts = await repo(
      FakeAdapter(
        (r) async => r.path == '/api/v1/manifests/summary' ? (status: 500, body: errorBody('boom')) : server(r),
      ),
    ).load('branch-1');

    expect(counts.loadingSheetsOpen, isNull);
    expect(counts.thcInTransit, isNull);
    expect(counts.todayBookings, 6);
    expect(counts.failures, hasLength(2));
  });

  test('every source failing is an error', () async {
    await expectLater(
      repo(FakeAdapter((_) async => (status: 403, body: errorBody('Forbidden')))).load('branch-1'),
      throwsA(isA<ApiException>()),
    );
  });

  group('paid online, not delivered tile', () {
    Future<FakeResponse> home(RequestOptions r, {Object? list, bool fail = false}) async {
      if (r.path == '/api/v1/shipment-movement/collections/paid-not-delivered') {
        return fail ? (status: 500, body: errorBody('down')) : (status: 200, body: ok(list));
      }
      return (status: 200, body: ok(<String, dynamic>{}));
    }

    final two = [
      {
        'shipmentId': 's1',
        'shipmentNumber': 'BK-1',
        'amount': 900,
        'paidAt': '2026-12-09T09:30:00Z',
        'paymentId': 'pay_1',
        'shipmentStatus': 'OUT_FOR_DELIVERY',
      },
      {
        'shipmentId': 's2',
        'shipmentNumber': 'BK-2',
        'amount': 150,
        'paidAt': '2026-12-09T10:30:00Z',
        'paymentId': 'pay_2',
        'shipmentStatus': 'OUT_FOR_DELIVERY',
      },
    ];

    testWidgets('a branch manager sees the count and the list opens', (t) async {
      await pumpSignedInApp(t, (r) => home(r, list: two), roles: const ['BRANCH_MANAGER']);
      expect(find.text('Paid online, not delivered (2)'), findsOneWidget);
      await t.tap(find.text('Paid online, not delivered (2)'));
      await t.pumpAndSettle();
      expect(find.text('BK-1'), findsOneWidget);
      expect(find.text('BK-2'), findsOneWidget);
      expect(find.textContaining('₹900.00'), findsOneWidget);
    });

    testWidgets('an empty list shows no tile', (t) async {
      await pumpSignedInApp(t, (r) => home(r, list: <Object>[]), roles: const ['BRANCH_MANAGER']);
      expect(find.textContaining('Paid online, not delivered'), findsNothing);
    });

    testWidgets('a failed call shows no tile', (t) async {
      await pumpSignedInApp(t, (r) => home(r, fail: true), roles: const ['BRANCH_MANAGER']);
      expect(find.textContaining('Paid online, not delivered'), findsNothing);
    });

    testWidgets('someone without branch cash tiles never asks', (t) async {
      final asked = <String>[];
      await pumpSignedInApp(t, (r) {
        asked.add(r.path);
        return home(r, list: two);
      });
      expect(find.textContaining('Paid online, not delivered'), findsNothing);
      expect(asked, isNot(contains('/api/v1/shipment-movement/collections/paid-not-delivered')));
    });
  });
}
