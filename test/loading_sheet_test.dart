import 'dart:async';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/loading_sheet/data/loading_sheet_repository.dart';
import 'package:branch_ops/features/shipments/data/shipment_models.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

ShipmentSummary _s({
  String status = 'BOOKED',
  String? at = 'branch-1',
  String? next,
  String? delivery,
  String? manifestId,
}) => ShipmentSummary(
  id: 'x',
  shipmentNumber: 'S',
  trackingNumber: 'A',
  status: status,
  currentLocationId: at,
  nextLocationId: next,
  deliveryBranchId: delivery,
  manifestId: manifestId,
);

Map<String, dynamic> _shipmentJson(String id, String awb, {int pkg = 1, num weight = 5}) => {
  'id': id,
  'shipmentNumber': 'BK-$id',
  'trackingNumber': awb,
  'status': 'BOOKED',
  'currentLocationId': 'branch-1',
  'numberOfPackages': pkg,
  'chargeableWeight': weight,
  'fromCity': 'Pune',
  'toCity': 'Satara',
};

void main() {
  group('eligibility check after scan', () {
    const b = 'branch-1';
    test('unrouted booked shipment at this branch can be loaded', () {
      expect(loadingIneligibility(_s(), branchId: b, mode: LoadingMode.branch), isNull);
    });
    test('already on a sheet', () {
      expect(
        loadingIneligibility(
          _s(status: 'MANIFEST_CREATED', manifestId: 'm1'),
          branchId: b,
          mode: LoadingMode.branch,
        ),
        'Already on a manifest.',
      );
    });
    test('at another branch', () {
      expect(
        loadingIneligibility(
          _s(at: 'other'),
          branchId: b,
          mode: LoadingMode.branch,
        ),
        'Not at your branch.',
      );
    });
    test('routed shipment must use next stop, and match it', () {
      expect(
        loadingIneligibility(
          _s(next: 'b9'),
          branchId: b,
          mode: LoadingMode.branch,
        ),
        contains('Next stop'),
      );
      expect(
        loadingIneligibility(
          _s(next: 'b9'),
          branchId: b,
          mode: LoadingMode.nextStop,
          destinationId: 'b9',
        ),
        isNull,
      );
      expect(
        loadingIneligibility(
          _s(next: 'b9'),
          branchId: b,
          mode: LoadingMode.nextStop,
          destinationId: 'b7',
        ),
        'Headed to a different branch.',
      );
    });
  });

  /// Shipment pages of [per] rows: [total] rows numbered s0, s1, ...
  FakeAdapter pages(int total, {int per = 100}) => FakeAdapter((r) async {
    final page = int.parse('${r.queryParameters['page'] ?? 0}');
    final from = page * per;
    final rows = [
      for (var i = from; i < total && i < from + per; i++)
        {'id': 's$i', 'shipmentNumber': 'N$i', 'trackingNumber': 'A$i', 'status': 'BOOKED'},
    ];
    return (
      status: 200,
      body: ok({
        'content': rows,
        'page': page,
        'size': per,
        'totalElements': total,
        'totalPages': (total + per - 1) ~/ per,
        'hasNext': from + per < total,
      }),
    );
  });

  group('requests', () {
    late FakeAdapter adapter;
    late LoadingSheetRepository repo;
    setUp(() {
      adapter = FakeAdapter(
        (r) async => (
          status: 200,
          body: ok(
            r.method == 'POST' ? {'id': 'm1', 'manifestNumber': 'LS-1', 'status': 'CREATED'} : {'content': <Object>[]},
          ),
        ),
      );
      repo = LoadingSheetRepository(
        ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter),
      );
    });

    test('branch mode asks only for unrouted shipments at this branch', () async {
      await repo.eligible(branchId: 'branch-1', mode: LoadingMode.branch);
      final q = adapter.requests.single.queryParameters;
      expect(q['currentLocationId'], 'branch-1');
      expect(q['unassignedDeliveryBranch'], true);
      expect(q['status'], ['BOOKED', 'READY_FOR_MANIFEST']);
    });

    test('more than one page waiting: every page is loaded, so a new booking can be scanned on', () async {
      final paged = pages(250);
      final all = await LoadingSheetRepository(
        ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = paged),
      ).eligible(branchId: 'branch-1', mode: LoadingMode.branch);
      expect(all, hasLength(250));
      expect(all.last.shipmentNumber, 'N249', reason: 'the newest bookings are on the last page');
      expect(paged.requests.map((r) => r.queryParameters['page']), [0, 1, 2]);
    });

    test('next-stop mode filters by the next location', () async {
      await repo.eligible(branchId: 'hub-1', mode: LoadingMode.nextStop, nextLocationId: 'b9');
      final q = adapter.requests.single.queryParameters;
      expect(q['nextLocationId'], 'b9');
      expect(q.containsKey('unassignedDeliveryBranch'), isFalse);
    });

    test('create marks hub transfers', () async {
      await repo.create(branchId: 'branch-1', destinationId: 'hub-1', toHub: true, shipmentIds: ['s1']);
      final body = adapter.requests.single.data as Map<String, dynamic>;
      expect(body['hubTransfer'], true);
      expect(body['deliveryMode'], 'BRANCH_DELIVERY');
      expect(body['shipmentIds'], ['s1']);
    });
  });

  testWidgets('new sheet: search the branch, scan adds, totals, create once', (tester) async {
    final creates = <RequestOptions>[];
    final container = await pumpSignedInApp(tester, (r) async {
      switch (r.path) {
        case '/api/v1/branches/directory':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'branch-1', 'branchCode': 'PUN', 'branchName': 'Pune', 'branchType': 'BRANCH'},
                {'id': 'hub-1', 'branchCode': 'HUB', 'branchName': 'Central Hub', 'branchType': 'HUB'},
                {
                  'id': 'b2',
                  'branchCode': 'SAT',
                  'branchName': 'Satara',
                  'branchType': 'BRANCH',
                  'postalCode': '415001',
                },
              ],
            }),
          );
        case '/api/v1/shipments':
          return (
            status: 200,
            body: ok({
              'content': [
                _shipmentJson('s1', 'AWB1', pkg: 2, weight: 10),
                _shipmentJson('s2', 'AWB2', pkg: 1, weight: 4.5),
              ],
            }),
          );
        case '/api/v1/shipments/track/AWB7':
          // Booked here after the list was loaded.
          return (status: 200, body: ok(_shipmentJson('s7', 'AWB7')));
        case '/api/v1/shipments/track/AWB9':
          return (status: 200, body: ok({..._shipmentJson('s9', 'AWB9'), 'currentLocationId': 'elsewhere'}));
        case '/api/v1/manifests' when r.method == 'POST':
          creates.add(r);
          return (
            status: 201,
            body: ok({'id': 'm1', 'manifestNumber': 'LS-1', 'status': 'CREATED', 'shipmentCount': 2}),
          );
        case '/api/v1/manifests/m1':
          return (
            status: 200,
            body: ok({'id': 'm1', 'manifestNumber': 'LS-1', 'status': 'CREATED', 'shipmentCount': 2}),
          );
        case '/api/v1/manifests/m1/shipments':
          return (status: 200, body: ok([_shipmentJson('s1', 'AWB1'), _shipmentJson('s2', 'AWB2')]));
        default:
          return (status: 200, body: ok(null));
      }
    });
    unawaited(container.read(routerProvider).push('/loading-sheets/new'));
    await tester.pumpAndSettle();

    expect(find.text('To hub'), findsNothing);
    final branch = find.widgetWithText(TextField, 'Destination branch');
    await tester.enterText(branch, '4150');
    await tester.pumpAndSettle();
    expect(find.text('Satara'), findsOneWidget, reason: 'found by pincode');
    expect(find.text('Central Hub'), findsNothing);

    await tester.enterText(branch, 'sat');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Satara'));
    await tester.pumpAndSettle();
    expect(find.text('Eligible shipments (2)'), findsOneWidget);
    expect(tester.widget<TextField>(branch).readOnly, isTrue, reason: 'a stray key must not drop the scans');

    await tester.tap(find.byTooltip('Change branch'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Eligible shipments'), findsNothing);
    await tester.enterText(branch, 'central');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Central Hub'));
    await tester.pumpAndSettle();
    expect(find.text('Eligible shipments (2)'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Scan or type shipment no. to add'), 'AWB2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('BK-s2 added.'), findsOneWidget, reason: 'the shipment number, not the scanned AWB');
    expect(find.text('4.5 kg'), findsWidgets);

    await tester.enterText(find.widgetWithText(TextField, 'Scan or type shipment no. to add'), 'AWB9');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('BK-s9 cannot be loaded: Not at your branch.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Scan or type shipment no. to add'), 'AWB7');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('BK-s7 added.'), findsOneWidget, reason: 'booked after the list loaded, still loadable');
    expect(find.text('Eligible shipments (3)'), findsOneWidget);

    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('19.5 kg'), findsOneWidget, reason: 'total weight of all three');

    // Let the message snackbar (it floats over the action bar) time out first.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create manifest'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();

    expect(creates, hasLength(1));
    expect((creates.single.data as Map)['shipmentIds'], ['s1', 's2', 's7']);
    expect((creates.single.data as Map)['deliveryBranchId'], 'hub-1');
    expect((creates.single.data as Map)['hubTransfer'], isTrue, reason: 'a hub is only a stop on the way');
    expect(find.text('LS-1'), findsWidgets, reason: 'opens the new sheet');
    expect(find.text('Finalize Manifest'), findsOneWidget);
  });
}
