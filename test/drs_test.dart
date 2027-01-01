import 'dart:async';

import 'package:branch_ops/features/loading_sheet/presentation/loading_sheet_detail_page.dart';
import 'package:branch_ops/core/format.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/widgets/result_animation.dart';
import 'package:branch_ops/features/drs/data/drs_repository.dart';
import 'package:branch_ops/features/drs/data/pickup_receipt.dart';
import 'package:branch_ops/features/quick_scan/data/package_tally.dart';
import 'package:branch_ops/features/shipments/data/shipment_models.dart';
import 'package:branch_ops/features/drs/presentation/delivery_page.dart';
import 'package:branch_ops/features/drs/presentation/drs_widgets.dart';
import 'package:branch_ops/features/masters/data/masters.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _perms = [
  'DASHBOARD_READ',
  'SHIPMENT_READ',
  'MANIFEST_READ',
  'MANIFEST_RECEIVE',
  'DELIVERY_ASSIGN',
  'DELIVERY_READ',
];

final _paymentModes = ok({
  'content': [
    {'id': 'paid', 'code': 'PAID', 'name': 'Paid'},
    {'id': 'cod', 'code': 'COD', 'name': 'Cash on delivery', 'cashOnDelivery': true, 'collectAtDelivery': true},
    {'id': 'topay', 'code': 'TOPAY', 'name': 'To pay', 'collectAtDelivery': true},
  ],
});

void main() {
  test('collect label follows the payment mode flags', () {
    const modes = [
      Option(id: 'paid', code: 'PAID', name: 'Paid'),
      Option(id: 'cod', code: 'COD', name: 'COD', flags: {'cashOnDelivery': true, 'collectAtDelivery': true}),
      Option(id: 'topay', code: 'TOPAY', name: 'To pay', flags: {'collectAtDelivery': true}),
    ];
    String? label(String mode, {num? net, num? cod}) =>
        collectLabel(mode, netAmount: net, codAmount: cod, modes: modes);
    expect(label('paid', net: 100), isNull);
    expect(label('cod', net: 250, cod: 4999), 'Collect ₹4,999.00 (COD)', reason: 'the goods value, not our freight');
    expect(label('cod', net: 250), 'Collect ₹250.00 (COD)', reason: 'counter COD: the freight, as the server debits');
    expect(label('cod', net: 250, cod: 0), 'Collect ₹250.00 (COD)');
    expect(label('topay', net: 99.5, cod: 10), 'Collect ₹99.50 (To-Pay)');
    expect(label('unknown', net: 1), isNull);
    expect(label('topay'), 'Collect at delivery (To-Pay): amount not available');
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
    late DrsRepository repo;
    setUp(() {
      adapter = FakeAdapter((_) async => (status: 200, body: ok({'content': <Object>[], 'results': <Object>[]})));
      repo = DrsRepository(ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter));
    });

    test('branch DRS lists received shipments for this delivery branch', () async {
      await repo.readyForDelivery('b1', DrsSource.branch);
      final q = adapter.requests.single.queryParameters;
      expect(q['deliveryBranchId'], 'b1');
      expect(q['status'], 'IN_SCAN');
    });

    test('more than one page ready: every page is loaded', () async {
      final paged = pages(130);
      final all = await DrsRepository(
        ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = paged),
      ).readyForDelivery('b1', DrsSource.branch);
      expect(all, hasLength(130));
      expect(paged.requests.map((r) => r.queryParameters['page']), [0, 1]);
    });

    test('in-scan sends package scans only when given', () async {
      await repo.inScan(branchId: 'hub', received: ['AWB1'], manifestNumber: 'LS-9');
      expect((adapter.requests.last.data as Map).containsKey('scannedPackages'), isFalse);
      await repo.inScan(branchId: 'hub', received: ['AWB1'], scannedPackages: ['AWB1-001', 'AWB1-002']);
      expect((adapter.requests.last.data as Map)['scannedPackages'], ['AWB1-001', 'AWB1-002']);
    });

    test('hub direct lists unrouted shipments at the hub', () async {
      await repo.readyForDelivery('hub', DrsSource.hubDirect);
      final q = adapter.requests.single.queryParameters;
      expect(q['currentLocationId'], 'hub');
      expect(q['unassignedDeliveryBranch'], true);
      expect(q['status'], 'READY_FOR_MANIFEST');
    });
  });

  testWidgets('receive: scan one of two, the other is reported missing', (tester) async {
    RequestOptions? inScan;
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/manifests/m1' => (
          status: 200,
          body: ok({'id': 'm1', 'manifestNumber': 'THC-1', 'status': 'DISPATCHED', 'bookingBranchId': 'b0'}),
        ),
        '/api/v1/manifests/m1/shipments' => (
          status: 200,
          body: ok([
            {'id': 's1', 'shipmentNumber': 'B1', 'trackingNumber': 'AWB1', 'status': 'DISPATCHED'},
            {'id': 's2', 'shipmentNumber': 'B2', 'trackingNumber': 'AWB2', 'status': 'DISPATCHED'},
          ]),
        ),
        '/api/v1/shipment-movement/in-scan' => () {
          inScan = r;
          return (
            status: 200,
            body: ok({
              'results': [
                {'reference': 'AWB1', 'success': true},
              ],
              'successCount': 1,
              'failureCount': 0,
              'shortageTicketNumber': 'TKT-9',
            }),
          );
        }(),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/receive/m1'));
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, 'Or type the shipment no.'), 'AWB1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('1 parcel left'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm 1 parcel'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 will be reported missing'), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    final body = inScan!.data as Map<String, dynamic>;
    expect(body['trackingNumbers'], ['AWB1']);
    expect(body['missingTrackingNumbers'], ['AWB2']);
    expect(body['manifestNumber'], 'THC-1');
    expect(find.textContaining('TKT-9'), findsOneWidget);
  });

  group('pickup receipt', () {
    ShipmentSummary s(String awb, int pkg) =>
        ShipmentSummary(id: awb, shipmentNumber: 'N-$awb', trackingNumber: awb, status: 'DISPATCHED', packages: pkg);

    test('counts package labels per shipment; shipment codes never tick a parcel of many', () {
      final r = PickupReceipt([s('AWB1', 2), s('AWB2', 1), s('AWB3', 1)]);
      expect(r.scan('AWB1').ack, ScanAck.needsPackage);
      expect(r.scan('AWB1-001').ack, ScanAck.added);
      expect(r.scan('AWB1-001').ack, ScanAck.duplicate);
      expect(r.scan('AWB2').ack, ScanAck.added, reason: 'one package: its code is its label');
      expect(r.scan('XYZ-001').ack, ScanAck.wrongShipment);
      expect(r.received, ['AWB1', 'AWB2']);
      expect(r.missing, ['AWB3']);
      expect(r.scannedPackages, ['AWB1-001', 'AWB2-001']);
      expect(r.complete, 1);
      r.scan('AWB1-002');
      expect(r.complete, 2);
      expect(r.scannedCount, 3);
      expect(r.totalPackages, 4);
    });
  });

  testWidgets('receive a pickup manifest: From the customers, package scans only, no ticks', (tester) async {
    RequestOptions? inScan;
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/manifests/m1' => (
          status: 200,
          body: ok({
            'id': 'm1',
            'manifestNumber': 'LS-9',
            'status': 'DISPATCHED',
            'bookingBranchId': 'branch-1',
            'deliveryBranchId': 'branch-1',
            'pickupToHub': true,
            'pickupFromName': 'Asha Traders',
          }),
        ),
        '/api/v1/manifests/m1/shipments' => (
          status: 200,
          body: ok([
            {
              'id': 's1',
              'shipmentNumber': 'B1',
              'trackingNumber': 'AWB1',
              'status': 'DISPATCHED',
              'numberOfPackages': 2,
            },
            {
              'id': 's2',
              'shipmentNumber': 'B2',
              'trackingNumber': 'AWB2',
              'status': 'DISPATCHED',
              'numberOfPackages': 1,
            },
            {
              'id': 's3',
              'shipmentNumber': 'B3',
              'trackingNumber': 'AWB3',
              'status': 'DISPATCHED',
              'numberOfPackages': 1,
            },
          ]),
        ),
        '/api/v1/shipment-movement/in-scan' => () {
          inScan = r;
          return (
            status: 200,
            body: ok({
              'results': [
                {'reference': 'AWB1', 'success': true},
                {'reference': 'AWB2', 'success': true},
              ],
              'successCount': 2,
              'failureCount': 0,
              'shortageTicketNumber': 'TKT-3',
            }),
          );
        }(),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/receive/m1'));
    await tester.pumpAndSettle();

    expect(find.text('From Asha Traders'), findsOneWidget);
    expect(find.text('All arrived'), findsNothing, reason: 'pickup parcels cannot be ticked');
    await tester.tap(find.text('B3'));
    await tester.pumpAndSettle();
    expect(find.text('Scan a package to start'), findsOneWidget, reason: 'a tap receives nothing');

    Future<void> type(String v) async {
      await tester.enterText(find.widgetWithText(TextField, 'Or type the package no.'), v);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    await type('AWB1');
    expect(find.text('That is the shipment code. Scan the label on each package.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await type('AWB1-001');
    await type('AWB1-002');
    await type('AWB2-001');
    expect(find.text('2/4'), findsNothing);
    expect(find.text('3/4'), findsOneWidget, reason: 'packages scanned of all packages');

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm 3 packages'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 will be reported missing'), findsOneWidget);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    final body = inScan!.data as Map<String, dynamic>;
    expect(body['trackingNumbers'], ['AWB1', 'AWB2']);
    expect(body['scannedPackages'], ['AWB1-001', 'AWB1-002', 'AWB2-001']);
    expect(body['missingTrackingNumbers'], ['AWB3']);
    expect(body['manifestNumber'], 'LS-9');
    expect(find.textContaining('TKT-3'), findsOneWidget);
  });

  group('pickup receipt results', () {
    Map<String, dynamic> sheet() => {
      'id': 'm1',
      'manifestNumber': 'LS-9',
      'status': 'DISPATCHED',
      'bookingBranchId': 'branch-1',
      'deliveryBranchId': 'branch-1',
      'pickupToHub': true,
      'pickupFromName': 'Asha Traders',
    };
    List<Map<String, dynamic>> rows() => [
      {'id': 's1', 'shipmentNumber': 'B1', 'trackingNumber': 'AWB1', 'status': 'DISPATCHED', 'numberOfPackages': 2},
      {'id': 's2', 'shipmentNumber': 'B2', 'trackingNumber': 'AWB2', 'status': 'DISPATCHED', 'numberOfPackages': 1},
    ];

    Future<void> scan(WidgetTester tester, String v) async {
      await tester.enterText(find.widgetWithText(TextField, 'Or type the package no.'), v);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    }

    Future<void> confirm(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
    }

    testWidgets('a part-scanned parcel is shown short, not as a clean receipt', (tester) async {
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        return switch (r.path) {
          '/api/v1/manifests/m1' => (status: 200, body: ok(sheet())),
          '/api/v1/manifests/m1/shipments' => (status: 200, body: ok(rows())),
          '/api/v1/shipment-movement/in-scan' => (
            status: 200,
            body: ok({
              'results': [
                {'reference': 'AWB2', 'success': true},
              ],
              'successCount': 1,
              'failureCount': 0,
              'shortageTicketNumber': 'TKT-4',
            }),
          ),
          _ => (status: 200, body: ok(null)),
        };
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'AWB1-001');
      await scan(tester, 'AWB2-001');
      await confirm(tester, 'Confirm 2 packages');

      expect(tester.widget<ResultSceneView>(find.byType(ResultSceneView)).kind, ResultKind.warning);
      expect(find.text('B1: 1 of 2 packages scanned. Not received: it stays on the manifest.'), findsOneWidget);
      expect(find.textContaining('TKT-4'), findsOneWidget);
    });

    testWidgets('answer lost with no parcel complete, then one more package scanned: still warned', (tester) async {
      var sent = 0;
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok(sheet()));
          case '/api/v1/manifests/m1/shipments':
            return (status: 200, body: ok(rows()));
          case '/api/v1/shipment-movement/in-scan':
            sent++;
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'AWB1-001');
      await confirm(tester, 'Confirm 1 package');
      expect(sent, 1);
      await closeResultCard(tester);

      // Now one parcel is complete, but the lost request had none: it still cannot be checked.
      await scan(tester, 'AWB2-001');
      await confirm(tester, 'Confirm 2 packages');
      expect(find.text('Send again?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sent, 1, reason: 'sending again may raise a second shortage ticket');
    });

    testWidgets('a package scanned while the lost request is still out does not make it checkable', (tester) async {
      var sent = 0;
      final pending = Completer<void>();
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok(sheet()));
          case '/api/v1/manifests/m1/shipments':
            return (status: 200, body: ok(rows()));
          case '/api/v1/shipment-movement/in-scan':
            sent++;
            if (sent == 1) await pending.future;
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'AWB1-001');
      await tester.tap(find.text('Confirm 1 package'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sent, 1, reason: 'the request is out, its answer not back yet');

      // The last package of B1 is scanned while waiting: that scan is not taken, and the request stays uncheckable.
      await tester.enterText(find.widgetWithText(TextField, 'Or type the package no.'), 'AWB1-002');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 100));
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.text('Receipt not confirmed'), findsOneWidget);
      await closeResultCard(tester);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining(RegExp(r'Confirm \d packages?')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Send again?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sent, 1);
    });

    testWidgets('lost answer found saved: a short parcel is listed once, as short', (tester) async {
      var saved = false;
      var sent = 0;
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok(sheet()));
          case '/api/v1/manifests/m1/shipments':
            final list = rows();
            if (saved) list[1] = {...list[1], 'status': 'READY_FOR_MANIFEST'};
            return (status: 200, body: ok(list));
          case '/api/v1/shipment-movement/in-scan':
            sent++;
            saved = true;
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'AWB1-001');
      await scan(tester, 'AWB2-001');
      await confirm(tester, 'Confirm 2 packages');

      expect(sent, 1);
      expect(tester.widget<ResultSceneView>(find.byType(ResultSceneView)).kind, ResultKind.warning);
      expect(find.text('B1: 1 of 2 packages scanned. Not received: it stays on the manifest.'), findsOneWidget);
      expect(find.text('Not received. Scan it again.'), findsNothing, reason: 'the short parcel is listed once');
      expect(find.text('1 received'), findsOneWidget);
    });

    testWidgets('labels typed by shipment no.: the exact AWB goes in trackingNumbers', (tester) async {
      RequestOptions? inScan;
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok(sheet()));
          case '/api/v1/manifests/m1/shipments':
            return (status: 200, body: ok(rows()));
          case '/api/v1/shipment-movement/in-scan':
            inScan = r;
            return (
              status: 200,
              body: ok({
                'results': [
                  {'reference': 'AWB1', 'success': true},
                ],
                'successCount': 1,
                'failureCount': 0,
              }),
            );
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'B1-001');
      await scan(tester, 'b1-002');
      await confirm(tester, 'Confirm 2 packages');
      final body = inScan!.data as Map<String, dynamic>;
      expect(body['trackingNumbers'], ['AWB1'], reason: 'never a label or shipment no.');
      expect(body['scannedPackages'], ['AWB1-001', 'AWB1-002']);
      expect(body['missingTrackingNumbers'], ['AWB2']);
    });

    testWidgets('answer lost with no parcel complete: not sent again without a warning', (tester) async {
      var sent = 0;
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok(sheet()));
          case '/api/v1/manifests/m1/shipments':
            // Saved or not, a short parcel stays DISPATCHED: nothing to check against.
            return (status: 200, body: ok(rows()));
          case '/api/v1/shipment-movement/in-scan':
            sent++;
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await scan(tester, 'AWB1-001');
      await confirm(tester, 'Confirm 1 package');
      expect(sent, 1);
      expect(find.text('Receipt not confirmed'), findsOneWidget);
      expect(find.textContaining('shortage ticket may already be recorded'), findsOneWidget);
      await closeResultCard(tester);

      await confirm(tester, 'Confirm 1 package');
      expect(find.text('Send again?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(sent, 1, reason: 'sending again may raise a second shortage ticket');

      await confirm(tester, 'Confirm 1 package');
      await tester.tap(find.text('Send again'));
      await tester.pumpAndSettle();
      expect(sent, 2, reason: 'only when the user says so');
      await tester.pumpAndSettle(const Duration(seconds: 10));
    });
  });

  testWidgets('hub direct: a customer parcel received at the hub is listed, scanned and put on a DRS', (tester) async {
    final lists = <RequestOptions>[];
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/shipments' => () {
          lists.add(r);
          final hub = r.queryParameters['unassignedDeliveryBranch'] == true;
          return (
            status: 200,
            body: ok({
              'content': [
                if (hub)
                  {
                    'id': 's5',
                    'shipmentNumber': 'B5',
                    'trackingNumber': 'AWB5',
                    'status': 'READY_FOR_MANIFEST',
                    'currentLocationId': 'branch-1',
                    'bookingBranchId': 'branch-1',
                    'bookedAt': 'CUSTOMER',
                    'pickupReceivedAt': '2027-01-01T10:00:00Z',
                    'receiverName': 'Neha',
                  },
              ],
            }),
          );
        }(),
        '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
        '/api/v1/branches/directory' => (
          status: 200,
          body: ok({
            'content': [
              {'id': 'branch-1', 'branchCode': 'HUB', 'branchName': 'Central Hub', 'branchType': 'HUB'},
            ],
          }),
        ),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/drs/new'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hub direct'));
    await tester.pumpAndSettle();
    expect(lists.last.queryParameters['status'], 'READY_FOR_MANIFEST');
    expect(find.text('B5'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Scan or type shipment no. to add'), 'AWB5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('B5 added.'), findsOneWidget);
    expect(find.text('Generate DRS (1)'), findsOneWidget);
  });

  testWidgets('receive: a parcel received earlier is not asked for again nor reported missing', (tester) async {
    RequestOptions? inScan;
    var secondStatus = 'DISPATCHED';
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/manifests/m1' => (
          status: 200,
          body: ok({'id': 'm1', 'manifestNumber': 'THC-1', 'status': 'DISPATCHED', 'bookingBranchId': 'b0'}),
        ),
        '/api/v1/manifests/m1/shipments' => (
          status: 200,
          body: ok([
            {'id': 's1', 'shipmentNumber': 'B1', 'trackingNumber': 'AWB1', 'status': 'IN_SCAN'},
            {'id': 's2', 'shipmentNumber': 'B2', 'trackingNumber': 'AWB2', 'status': secondStatus},
          ]),
        ),
        '/api/v1/shipment-movement/in-scan' => () {
          inScan = r;
          secondStatus = 'IN_SCAN';
          return (
            status: 200,
            body: ok({
              'results': [
                {'reference': 'AWB2', 'success': true},
              ],
              'successCount': 1,
              'failureCount': 0,
            }),
          );
        }(),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/receive/m1'));
    await tester.pumpAndSettle();
    expect(find.text('1 parcel left'), findsOneWidget);
    expect(find.text('Received'), findsOneWidget, reason: 'B1 is listed with its status');

    await tester.enterText(find.widgetWithText(TextField, 'Or type the shipment no.'), 'AWB1');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('1 parcel left'), findsOneWidget);
    expect(find.textContaining('B1 needs no receipt'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 10));

    await tester.tap(find.text('All arrived'));
    await tester.pumpAndSettle();
    expect(find.text('Confirm 1 parcel'), findsOneWidget);
    await tester.tap(find.text('Confirm 1 parcel'));
    await tester.pumpAndSettle();
    expect(find.textContaining('reported missing'), findsNothing);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    final body = inScan!.data as Map<String, dynamic>;
    expect(body['trackingNumbers'], ['AWB2']);
    expect(body['missingTrackingNumbers'] ?? const <String>[], isEmpty);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    container.invalidate(loadingSheetDetailProvider('m1'));
    unawaited(container.read(routerProvider).push('/receive/m1'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing is left to receive on this manifest.'), findsOneWidget);
    expect(find.textContaining('Confirm '), findsNothing);
  });

  for (final (lands, offline) in [(true, false), (false, false), (true, true)]) {
    testWidgets('receive, answer lost: saved $lands, offline after it $offline', (tester) async {
      var sent = 0;
      var saved = false;
      var down = false;
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        if (down) throw DioException.connectionError(requestOptions: r, reason: 'offline');
        switch (r.path) {
          case '/api/v1/manifests/m1':
            return (status: 200, body: ok({'id': 'm1', 'manifestNumber': 'THC-1', 'status': 'DISPATCHED'}));
          case '/api/v1/manifests/m1/shipments':
            return (
              status: 200,
              body: ok([
                {
                  'id': 's1',
                  'shipmentNumber': 'B1',
                  'trackingNumber': 'AWB1',
                  'status': saved ? 'IN_SCAN' : 'DISPATCHED',
                },
                {'id': 's2', 'shipmentNumber': 'B2', 'trackingNumber': 'AWB2', 'status': 'DISPATCHED'},
              ]),
            );
          case '/api/v1/shipment-movement/in-scan':
            sent++;
            saved = lands;
            down = offline;
            throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          default:
            return (status: 200, body: ok(null));
        }
      });
      unawaited(container.read(routerProvider).push('/receive/m1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('B1'));
      await tester.pumpAndSettle();

      Future<void> confirm() async {
        await tester.tap(find.text('Confirm 1 parcel'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
      }

      await confirm();
      expect(find.text('Receipt not saved'), findsNothing);
      if (offline) {
        expect(find.text('Receipt not confirmed'), findsOneWidget);
        await closeResultCard(tester);
        down = false;
        await confirm();
        expect(sent, 1, reason: 'sending it again would raise a second shortage ticket');
      }
      if (lands) {
        expect(find.text('1 received'), findsOneWidget);
        expect(find.textContaining('shortage ticket'), findsOneWidget);
      } else {
        expect(find.text('Receipt not confirmed'), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 10));
      }
    });
  }

  testWidgets('new DRS: partner, select all, generate, refused shipment listed', (tester) async {
    final calls = <RequestOptions>[];
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/shipments' => (
          status: 200,
          body: ok({
            'content': [
              {
                'id': 's1',
                'shipmentNumber': 'B1',
                'trackingNumber': 'AWB1',
                'status': 'IN_SCAN',
                'receiverName': 'Ravi',
                'paymentModeId': 'cod',
                'netAmount': 250,
                'codAmount': 4999,
              },
              {
                'id': 's2',
                'shipmentNumber': 'B2',
                'trackingNumber': 'AWB2',
                'status': 'IN_SCAN',
                'receiverName': 'Asha',
              },
            ],
          }),
        ),
        '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
        '/api/v1/users' => (
          status: 200,
          body: ok({
            'content': [
              {'id': 'u9', 'displayName': 'Partner Pat', 'mobile': '9000000009'},
            ],
          }),
        ),
        '/api/v1/vehicles' => (status: 200, body: ok(<Object>[])),
        '/api/v1/shipment-movement/out-for-delivery' => () {
          calls.add(r);
          return (
            status: 200,
            body: ok({
              'drsNumber': 'DRS-77',
              'successCount': 1,
              'failureCount': 1,
              'results': [
                {'reference': 'B1', 'success': true},
                {'reference': 'B2', 'success': false, 'message': 'Not at this branch'},
              ],
            }),
          );
        }(),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/drs/new'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Collect ₹4,999.00 (COD)'), findsOneWidget);
    await tester.tap(find.text('Pick delivery partner'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Partner Pat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate DRS (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    final body = calls.single.data as Map<String, dynamic>;
    expect(body['deliveryUserId'], 'u9');
    expect(body['shipmentIds'], ['s1', 's2']);
    expect(find.text('DRS-77'), findsOneWidget);
    expect(find.text('Not at this branch'), findsOneWidget);
  });

  group('new DRS: scanning a parcel not in-scanned yet', () {
    Future<List<RequestOptions>> pumpScan(
      WidgetTester tester,
      String status, {
      bool inScanOk = true,
      Map<String, dynamic> extra = const {},
    }) async {
      final calls = <RequestOptions>[];
      var received = false;
      Map<String, dynamic> row(String st) => {
        'id': 's9',
        'shipmentNumber': 'B9',
        'trackingNumber': 'AWB9',
        'status': st,
        'receiverName': 'Neha',
        ...extra,
      };
      final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
        calls.add(r);
        return switch (r.path) {
          '/api/v1/shipments' => (
            status: 200,
            body: ok({
              'content': [if (received) row('IN_SCAN')],
            }),
          ),
          '/api/v1/shipments/track/AWB9' => (status: 200, body: ok(row(status))),
          '/api/v1/shipment-movement/in-scan' => () {
            received = inScanOk;
            return (
              status: 200,
              body: ok({
                'successCount': inScanOk ? 1 : 0,
                'failureCount': inScanOk ? 0 : 1,
                'results': [
                  {'reference': 'AWB9', 'success': inScanOk, if (!inScanOk) 'message': 'Delivery branch is Nashik'},
                ],
              }),
            );
          }(),
          '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
          _ => (status: 200, body: ok(null)),
        };
      });
      unawaited(container.read(routerProvider).push('/drs/new'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Scan or type shipment no. to add'), 'AWB9');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      return calls;
    }

    List<RequestOptions> inScans(List<RequestOptions> calls) => [
      for (final c in calls)
        if (c.path == '/api/v1/shipment-movement/in-scan') c,
    ];

    testWidgets('dispatched to this branch: in-scanned, then added', (tester) async {
      final calls = await pumpScan(tester, 'DISPATCHED');
      final body = inScans(calls).single.data as Map<String, dynamic>;
      expect(body['receivingBranchId'], 'branch-1');
      expect(body['trackingNumbers'], ['AWB9']);
      expect(body['missingTrackingNumbers'], isEmpty);
      expect(find.text('B9 in-scanned and added.'), findsOneWidget);
      expect(find.text('Generate DRS (1)'), findsOneWidget);
    });

    testWidgets('the server refuses the in-scan: its reason is shown, nothing added', (tester) async {
      final calls = await pumpScan(tester, 'DISPATCHED', inScanOk: false);
      expect(inScans(calls), hasLength(1));
      expect(find.textContaining('Delivery branch is Nashik'), findsOneWidget);
      expect(find.text('Generate DRS (1)'), findsNothing);
    });

    testWidgets('booked here for a local address: added for local delivery, no manifest or in-scan', (tester) async {
      final calls = await pumpScan(
        tester,
        'BOOKED',
        extra: {'bookingBranchId': 'branch-1', 'currentLocationId': 'branch-1'},
      );
      expect(inScans(calls), isEmpty);
      expect(find.text('B9 added (local delivery).'), findsOneWidget);
      expect(find.text('Generate DRS (1)'), findsOneWidget);
    });

    testWidgets('booked at the customer: not added, brought in on a pickup sheet first', (tester) async {
      final calls = await pumpScan(tester, 'BOOKED', extra: {'bookingBranchId': 'branch-1', 'bookedAt': 'CUSTOMER'});
      expect(inScans(calls), isEmpty);
      expect(
        find.text('B9 is still at the customer. Bring it in on a Pickup to my hub manifest and receive it first.'),
        findsOneWidget,
      );
      expect(find.text('Generate DRS (1)'), findsNothing);
    });

    testWidgets('picked up and on its way: received by package scans, not by the shipment no.', (tester) async {
      final calls = await pumpScan(
        tester,
        'DISPATCHED',
        extra: {'bookingBranchId': 'branch-1', 'bookedAt': 'CUSTOMER'},
      );
      expect(inScans(calls), isEmpty);
      expect(
        find.text('B9 is picked up from the customer. Receive it at Manifest Receive by scanning every package label.'),
        findsOneWidget,
      );
    });

    testWidgets('booked at the customer and received at the hub: added like any local parcel', (tester) async {
      final calls = await pumpScan(
        tester,
        'READY_FOR_MANIFEST',
        extra: {
          'bookingBranchId': 'branch-1',
          'currentLocationId': 'branch-1',
          'bookedAt': 'CUSTOMER',
          'pickupReceivedAt': '2027-01-01T10:00:00Z',
        },
      );
      expect(inScans(calls), isEmpty);
      expect(find.text('B9 added (local delivery).'), findsOneWidget);
      expect(find.text('Generate DRS (1)'), findsOneWidget);
    });

    testWidgets('booked at another branch: still says it is not dispatched', (tester) async {
      final calls = await pumpScan(
        tester,
        'BOOKED',
        extra: {'bookingBranchId': 'branch-2', 'currentLocationId': 'branch-2'},
      );
      expect(inScans(calls), isEmpty);
      expect(find.textContaining('not dispatched yet'), findsOneWidget);
    });

    testWidgets('not dispatched by the sending branch: no in-scan, says why', (tester) async {
      final calls = await pumpScan(tester, 'MANIFEST_CREATED');
      expect(inScans(calls), isEmpty);
      expect(find.textContaining('not dispatched yet'), findsOneWidget);
    });
  });

  testWidgets('run view: next parcel, finished ones and COD amount from the server rows', (tester) async {
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/shipment-movement/drs/detail' => (
          status: 200,
          body: ok({
            'drsNumber': 'DRS-77',
            'shipments': [
              {
                'shipmentId': 's1',
                'shipmentNumber': 'BK-1',
                'trackingNumber': 'AWB1',
                'status': 'OUT_FOR_DELIVERY',
                'receiverName': 'Ravi',
                'receiverAddress': 'MG Road',
                'receiverContact': '9123456780',
                'paymentModeId': 'cod',
                'netAmount': 250,
                'codAmount': 4999,
              },
              {'shipmentId': 's2', 'trackingNumber': 'AWB2', 'status': 'DELIVERED', 'receiverName': 'Asha'},
              {'shipmentId': 's3', 'trackingNumber': 'AWB3', 'status': 'IN_SCAN', 'receiverName': 'Kiran'},
            ],
          }),
        ),
        '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/drs/run?user=u9&branch=branch-1&date=2026-10-23'));
    await tester.pumpAndSettle();

    expect(find.text('DRS-77'), findsOneWidget);
    expect(find.text('BK-1'), findsOneWidget, reason: 'rows show the shipment number');
    expect(find.text('AWB1'), findsNothing);
    expect(find.text('Next parcel'), findsOneWidget);
    expect(find.text('After that'), findsNothing);
    expect(find.text('₹4,999.00'), findsOneWidget, reason: 'to collect');
    expect(find.text('Delivered (1)'), findsOneWidget);
    expect(find.text('Not delivered (1)'), findsOneWidget);
    expect(find.text('Collect ₹4,999.00 (COD)'), findsOneWidget);
    expect(find.text('Map'), findsOneWidget);
    expect(find.text('Could not deliver'), findsNothing, reason: 'needs DELIVERY_DELIVER or DELIVERY_UPLOAD');
  });

  testWidgets('run view: later parcels open on a tap, and the run is read again after POD', (tester) async {
    var delivered = false;
    var offline = false;
    final container = await pumpSignedInApp(tester, permissions: [..._perms, 'DELIVERY_UPLOAD'], (r) async {
      if (offline) throw DioException.connectionError(requestOptions: r, reason: 'offline');
      return switch (r.path) {
        '/api/v1/shipment-movement/drs/detail' => (
          status: 200,
          body: ok({
            'drsNumber': 'DRS-77',
            'shipments': [
              for (final (id, name) in [('s1', 'Ravi'), ('s2', 'Asha')])
                {
                  'shipmentId': id,
                  'shipmentNumber': 'BK-$id',
                  'status': delivered && id == 's1' ? 'DELIVERED' : 'OUT_FOR_DELIVERY',
                  'receiverName': name,
                },
            ],
          }),
        ),
        _ => (status: 200, body: ok(null)),
      };
    });
    final router = container.read(routerProvider);
    unawaited(router.push('/drs/run?user=u9&branch=branch-1&date=2026-10-23'));
    await tester.pumpAndSettle();
    expect(find.text('After that'), findsOneWidget);
    expect(find.text('Deliver'), findsOneWidget, reason: 'only the next parcel is open');
    await tester.tap(find.text('Asha'));
    await tester.pumpAndSettle();
    expect(find.text('Deliver'), findsNWidgets(2));

    await tester.tap(find.text('Deliver').first);
    await tester.pumpAndSettle();
    delivered = true;
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Delivered (1)'), findsOneWidget);
    expect(find.text('After that'), findsNothing);

    await tester.tap(find.text('Deliver').first);
    await tester.pumpAndSettle();
    offline = true;
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Asha'), findsOneWidget, reason: 'the list read earlier stays');
    expect(find.textContaining('Could not refresh'), findsOneWidget);
  });

  test('run summary reads failedCount', () {
    final run = DrsRun.fromJson({
      'deliveryUserId': 'u9',
      'deliveryBranchId': 'b1',
      'runDate': '2026-10-23',
      'shipmentCount': 5,
      'deliveredCount': 2,
      'pendingCount': 1,
      'failedCount': 2,
    });
    expect(run.failedCount, 2);
    expect(DrsRun.fromJson({'deliveryUserId': 'u', 'deliveryBranchId': 'b', 'runDate': '2026-10-23'}).failedCount, 0);
  });

  testWidgets('runs list: delivery boy, vendor and co-loader runs show and open', (tester) async {
    final day = Fmt.apiDate(DateTime.now());
    final details = <Map<String, dynamic>>[];
    // Null ids are left out of the reply, as courier-service does.
    Map<String, dynamic> run(String number, Map<String, dynamic> who) => {
      ...who,
      'deliveryBranchId': 'branch-1',
      'runDate': day,
      'drsNumber': number,
      'shipmentCount': 1,
      'deliveredCount': 0,
      'pendingCount': 1,
      'failedCount': 0,
    };
    final container = await pumpSignedInApp(tester, permissions: _perms, (r) async {
      return switch (r.path) {
        '/api/v1/shipment-movement/drs' => (
          status: 200,
          body: ok([
            run('DRS-1', {'deliveryUserId': 'u9'}),
            run('DRS-2', {'vendorBranchId': 'v1'}),
            run('DRS-3', {'coLoaderId': 'c1'}),
          ]),
        ),
        '/api/v1/shipment-movement/drs/detail' => () {
          details.add(r.queryParameters);
          return (
            status: 200,
            body: ok({
              'drsNumber': r.queryParameters['drsNumber'],
              'shipments': [
                {'shipmentId': 's1', 'trackingNumber': 'AWB1', 'status': 'OUT_FOR_DELIVERY', 'receiverName': 'Ravi'},
              ],
            }),
          );
        }(),
        '/api/v1/users' => (
          status: 200,
          body: ok({
            'content': [
              {'id': 'u9', 'displayName': 'Partner Pat', 'mobile': '9000000009'},
            ],
          }),
        ),
        '/api/v1/branches/directory' => (
          status: 200,
          body: ok({
            'content': [
              {'id': 'branch-1', 'branchCode': 'KOP', 'branchName': 'Kolhapur', 'branchType': 'BRANCH'},
              {'id': 'v1', 'branchCode': 'VEN', 'branchName': 'Shree Vendor', 'branchType': 'BRANCH'},
            ],
          }),
        ),
        '/api/v1/co-loaders' => (
          status: 200,
          body: ok([
            {'id': 'c1', 'name': 'Fast Cargo', 'phone': '9000000001', 'active': false},
          ]),
        ),
        '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(
      Navigator.of(tester.element(find.byType(Scaffold).first))
          .push(MaterialPageRoute<void>(builder: (_) => const DeliveryPage(initialTab: 1))),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Partner Pat'), findsOneWidget);
    expect(find.textContaining('Shree Vendor (vendor)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('Fast Cargo (co-loader)'),
      100,
      scrollable: find.byType(Scrollable).last,
    );

    final router = container.read(routerProvider);
    for (final (key, name) in [
      ((user: 'u9', coLoader: null, vendor: null, drs: 'DRS-1'), 'Partner Pat'),
      ((user: null, coLoader: null, vendor: 'v1', drs: 'DRS-2'), 'Shree Vendor (vendor)'),
      ((user: null, coLoader: 'c1', vendor: null, drs: 'DRS-3'), 'Fast Cargo (co-loader)'),
    ]) {
      final run = DrsRun(
        deliveryUserId: key.user,
        coLoaderId: key.coLoader,
        vendorBranchId: key.vendor,
        deliveryBranchId: 'branch-1',
        runDate: DateTime.parse(day),
        drsNumber: key.drs,
      );
      router.go('/home');
      await tester.pumpAndSettle();
      unawaited(router.push(run.route));
      await tester.pumpAndSettle();
      expect(find.text(name), findsOneWidget);
      expect(details.last, {
        'deliveryUserId': ?key.user,
        'coLoaderId': ?key.coLoader,
        'deliveryBranchId': 'branch-1',
        'runDate': day,
        'drsNumber': key.drs,
      });
    }
  });

  testWidgets('run view: failed delivery from an out-for-delivery row, then reloads', (tester) async {
    var status = 'OUT_FOR_DELIVERY';
    final fails = <RequestOptions>[];
    final container = await pumpSignedInApp(tester, permissions: [..._perms, 'DELIVERY_DELIVER'], (r) async {
      return switch (r.path) {
        '/api/v1/shipment-movement/drs/detail' => (
          status: 200,
          body: ok({
            'drsNumber': 'DRS-77',
            'shipments': [
              {'shipmentId': 's1', 'trackingNumber': 'AWB1', 'status': status, 'receiverName': 'Ravi'},
              {'shipmentId': 's2', 'trackingNumber': 'AWB2', 'status': 'DELIVERED', 'receiverName': 'Asha'},
            ],
          }),
        ),
        '/api/v1/shipment-movement/s1/undelivered' => () {
          fails.add(r);
          status = 'IN_SCAN';
          return (
            status: 200,
            body: ok({
              'id': 's1',
              'shipmentNumber': 'BK-1',
              'trackingNumber': 'AWB1',
              'status': 'IN_SCAN',
              'undelivered': {'attempts': 1, 'reason': 'COD_NOT_READY', 'open': true, 'returnDue': false},
            }),
          );
        }(),
        '/api/v1/master/payment-modes' => (status: 200, body: _paymentModes),
        _ => (status: 200, body: ok(null)),
      };
    });
    unawaited(container.read(routerProvider).push('/drs/run?user=u9&branch=branch-1&date=2026-10-23'));
    await tester.pumpAndSettle();

    expect(find.text('Could not deliver'), findsOneWidget, reason: 'only on the out-for-delivery row');
    await tester.tap(find.text('Could not deliver'));
    await tester.pumpAndSettle();
    // A reason that needs no photo at the address (the photo rule is covered in pod_test).
    await tester.ensureVisible(find.text('COD amount not ready'));
    await tester.tap(find.text('COD amount not ready'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Record'));
    await tester.pumpAndSettle();

    expect(fails.single.data, {'reason': 'COD_NOT_READY', 'note': null});
    expect(find.text('Attempt 1 recorded'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('No parcels left on this run.'), findsOneWidget, reason: 'run reloaded from the server');
    expect(find.text('Could not deliver'), findsNothing);
  });
}
