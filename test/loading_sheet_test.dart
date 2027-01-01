import 'dart:async';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/loading_sheet/data/loading_sheet_repository.dart';
import 'package:branch_ops/features/masters/data/masters.dart';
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
  String? bookedAt,
  DateTime? pickupReceivedAt,
  String? bookedBy,
}) => ShipmentSummary(
  id: 'x',
  shipmentNumber: 'S',
  trackingNumber: 'A',
  status: status,
  currentLocationId: at,
  nextLocationId: next,
  deliveryBranchId: delivery,
  manifestId: manifestId,
  bookedAt: bookedAt,
  pickupReceivedAt: pickupReceivedAt,
  bookingBranchId: bookedBy ?? at,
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

  group('booked at customer', () {
    const hub = 'branch-1';
    test('awaiting pickup: booked at the customer and not yet received at the hub', () {
      expect(_s(bookedAt: 'CUSTOMER').awaitingPickup, isTrue);
      expect(_s(bookedAt: 'CUSTOMER', pickupReceivedAt: DateTime(2027)).awaitingPickup, isFalse);
      expect(_s(bookedAt: 'HUB').awaitingPickup, isFalse);
      expect(_s().awaitingPickup, isFalse, reason: 'absent = HUB (older server)');
      final json = ShipmentSummary.fromJson({
        'id': 'x',
        'bookedAt': 'CUSTOMER',
        'pickupReceivedAt': null,
        'bookingBranchId': hub,
      });
      expect(json.awaitingPickup, isTrue);
      expect(json.bookingBranchId, hub);
    });

    test('a parcel still at the customer cannot go on a normal sheet', () {
      for (final mode in [LoadingMode.branch, LoadingMode.nextStop]) {
        expect(
          loadingIneligibility(
            _s(bookedAt: 'CUSTOMER', next: 'b9'),
            branchId: hub,
            mode: mode,
            destinationId: 'b9',
          ),
          'Still at the customer — receive it at the hub first.',
        );
      }
      expect(
        loadingIneligibility(
          _s(bookedAt: 'CUSTOMER', pickupReceivedAt: DateTime(2027), status: 'READY_FOR_MANIFEST'),
          branchId: hub,
          mode: LoadingMode.branch,
        ),
        isNull,
        reason: 'received at the hub: today\'s flow',
      );
    });

    test('pickup sheet takes only this hub\'s parcels still at the customer', () {
      expect(
        loadingIneligibility(
          _s(bookedAt: 'CUSTOMER', at: null, bookedBy: hub),
          branchId: hub,
          mode: LoadingMode.pickup,
        ),
        isNull,
      );
      expect(
        loadingIneligibility(
          _s(bookedAt: 'HUB'),
          branchId: hub,
          mode: LoadingMode.pickup,
        ),
        'Not booked at the customer.',
      );
      expect(
        loadingIneligibility(
          _s(bookedAt: 'CUSTOMER', pickupReceivedAt: DateTime(2027), status: 'READY_FOR_MANIFEST'),
          branchId: hub,
          mode: LoadingMode.pickup,
        ),
        'Already received at the hub.',
      );
      expect(
        loadingIneligibility(
          _s(bookedAt: 'CUSTOMER', bookedBy: 'hub-2'),
          branchId: hub,
          mode: LoadingMode.pickup,
        ),
        'Booked at another hub.',
      );
      expect(
        loadingIneligibility(
          _s(bookedAt: 'CUSTOMER', status: 'MANIFEST_CREATED', manifestId: 'm1'),
          branchId: hub,
          mode: LoadingMode.pickup,
        ),
        'Already on a manifest.',
      );
    });

    test('a pickup sheet reads its customers as From; falls back to the branch', () {
      final branches = {'hub-1': const Branch(id: 'hub-1', code: 'HUB', name: 'Central Hub')};
      final pickup = LoadingSheet.fromJson({
        'id': 'm1',
        'manifestNumber': 'LS-1',
        'status': 'DISPATCHED',
        'bookingBranchId': 'hub-1',
        'deliveryBranchId': 'hub-1',
        'pickupToHub': true,
        'pickupFromName': 'Asha Traders, Ravi Stores',
      });
      expect(pickup.pickupToHub, isTrue);
      expect(pickup.fromLabel(branches), 'Asha Traders, Ravi Stores');
      final plain = LoadingSheet.fromJson({'id': 'm2', 'bookingBranchId': 'hub-1', 'pickupFromName': ''});
      expect(plain.pickupToHub, isFalse);
      expect(plain.fromLabel(branches), 'Central Hub');
      expect(manifestFrom(pickupFromName: null, bookingBranchId: 'nope', branches: branches), isNull);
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
      expect(q['awaitingPickup'], false, reason: 'parcels still at the customer never go on a normal sheet');
    });

    test('pickup mode asks for this hub\'s parcels still at the customer', () async {
      await repo.eligible(branchId: 'hub-1', mode: LoadingMode.pickup);
      final q = adapter.requests.single.queryParameters;
      expect(q['awaitingPickup'], true);
      expect(q['status'], 'BOOKED');
      expect(q['bookingBranchId'], 'hub-1');
      expect(q.containsKey('currentLocationId'), isFalse);
      expect(q.containsKey('unassignedDeliveryBranch'), isFalse);
    });

    test('pickup sheet: hub to the same hub, optional vehicle and driver only when filled', () async {
      await repo.createPickup(hubId: 'hub-1', shipmentIds: ['s1', 's2'], driverName: '  ', driverMobile: '');
      final body = adapter.requests.single.data as Map<String, dynamic>;
      expect(body['pickupToHub'], true);
      expect(body['bookingBranchId'], 'hub-1');
      expect(body['deliveryBranchId'], 'hub-1');
      expect(body['hubTransfer'], false);
      expect(body['deliveryMode'], 'BRANCH_DELIVERY');
      expect(body['shipmentIds'], ['s1', 's2']);
      for (final k in ['vehicleId', 'driverName', 'driverMobile', 'remarks']) {
        expect(body.containsKey(k), isFalse, reason: '$k not filled');
      }

      await repo.createPickup(
        hubId: 'hub-1',
        shipmentIds: ['s1'],
        vehicleId: 'v1',
        driverName: ' Ramesh ',
        driverMobile: '9876543210',
      );
      final second = adapter.requests.last.data as Map<String, dynamic>;
      expect(second['vehicleId'], 'v1');
      expect(second['driverName'], 'Ramesh');
      expect(second['driverMobile'], '9876543210');
    });

    test('a normal sheet never says pickup', () async {
      await repo.create(branchId: 'branch-1', destinationId: 'b2', toHub: false, shipmentIds: ['s1']);
      expect((adapter.requests.single.data as Map).containsKey('pickupToHub'), isFalse);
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
      expect(q['awaitingPickup'], false);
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

  testWidgets('pickup to my hub: own hub fixed, customer parcels, optional vehicle, created and dispatched', (
    tester,
  ) async {
    final creates = <RequestOptions>[];
    final lists = <RequestOptions>[];
    final container = await pumpSignedInApp(tester, (r) async {
      switch (r.path) {
        case '/api/v1/branches/directory':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'branch-1', 'branchCode': 'HUB', 'branchName': 'Central Hub', 'branchType': 'HUB'},
                {'id': 'b2', 'branchCode': 'SAT', 'branchName': 'Satara', 'branchType': 'BRANCH'},
              ],
            }),
          );
        case '/api/v1/vehicles':
          return (
            status: 200,
            body: ok([
              {'id': 'v1', 'vehicleNumber': 'MH12AB1234'},
            ]),
          );
        case '/api/v1/shipments':
          lists.add(r);
          return (
            status: 200,
            body: ok({
              'content': [
                {
                  ..._shipmentJson('s1', 'AWB1', pkg: 2),
                  'bookedAt': 'CUSTOMER',
                  'bookingBranchId': 'branch-1',
                  'currentLocationId': null,
                },
              ],
            }),
          );
        case '/api/v1/manifests' when r.method == 'POST':
          creates.add(r);
          return (
            status: 201,
            body: ok({
              'id': 'm1',
              'manifestNumber': 'LS-9',
              'status': 'DISPATCHED',
              'bookingBranchId': 'branch-1',
              'deliveryBranchId': 'branch-1',
              'pickupToHub': true,
              'pickupFromName': 'Asha Traders',
              'shipmentCount': 1,
            }),
          );
        case '/api/v1/manifests/m1':
          return (
            status: 200,
            body: ok({
              'id': 'm1',
              'manifestNumber': 'LS-9',
              'status': 'DISPATCHED',
              'bookingBranchId': 'branch-1',
              'deliveryBranchId': 'branch-1',
              'pickupToHub': true,
              'pickupFromName': 'Asha Traders',
              'shipmentCount': 1,
            }),
          );
        case '/api/v1/manifests/m1/shipments':
          return (status: 200, body: ok([_shipmentJson('s1', 'AWB1')]));
        default:
          return (status: 200, body: ok(null));
      }
    });
    unawaited(container.read(routerProvider).push('/loading-sheets/new'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Pickup to my hub'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Destination branch'), findsNothing, reason: 'always your own hub');
    expect(find.text('To Central Hub (your hub)'), findsOneWidget);
    expect(lists.single.queryParameters['awaitingPickup'], true);
    expect(find.text('Eligible shipments (1)'), findsOneWidget);

    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Driver name (optional)'), 'Ramesh');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create manifest'));
    await tester.pumpAndSettle();
    expect(find.textContaining('dispatched at once'), findsOneWidget);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();

    final body = creates.single.data as Map;
    expect(body['pickupToHub'], true);
    expect(body['deliveryBranchId'], 'branch-1');
    expect(body['bookingBranchId'], 'branch-1');
    expect(body['driverName'], 'Ramesh');
    expect(body.containsKey('vehicleId'), isFalse);
    expect(body.containsKey('driverMobile'), isFalse);
    expect(find.text('Pickup manifest LS-9 created and dispatched. Receive it at Manifest Receive.'), findsOneWidget);
    expect(find.text('Asha Traders'), findsWidgets, reason: 'From shows the customers');
  });

  testWidgets('not at a hub: no pickup choice', (tester) async {
    final container = await pumpSignedInApp(tester, (r) async {
      if (r.path == '/api/v1/branches/directory') {
        return (
          status: 200,
          body: ok({
            'content': [
              {'id': 'branch-1', 'branchCode': 'PUN', 'branchName': 'Pune', 'branchType': 'BRANCH'},
            ],
          }),
        );
      }
      return (status: 200, body: ok(null));
    });
    unawaited(container.read(routerProvider).push('/loading-sheets/new'));
    await tester.pumpAndSettle();
    expect(find.text('Pickup to my hub'), findsNothing);
  });
}
