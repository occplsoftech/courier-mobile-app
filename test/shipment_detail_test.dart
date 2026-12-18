import 'dart:async';

import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> _shipment(String status) => {
  'id': 's1',
  'shipmentNumber': 'BK-1',
  'trackingNumber': 'AWB1',
  'status': status,
  'receiverName': 'Ravi Kumar',
};

Future<FakeResponse> _server(
  RequestOptions r, {
  required String status,
  Object? collection,
  int collectionStatus = 200,
}) async {
  switch (r.path) {
    case '/api/v1/shipments/s1':
      return (status: 200, body: ok(_shipment(status)));
    case '/api/v1/shipment-movement/s1/collection':
      return collectionStatus == 200
          ? (status: 200, body: ok(collection))
          : (status: collectionStatus, body: errorBody('down'));
    default:
      return (status: 200, body: ok(<Object>[]));
  }
}

const _paid = {
  'kind': 'TO_PAY',
  'amount': 900,
  'onlineAvailable': true,
  'method': 'ONLINE',
  'status': 'PAID',
  'paidAt': '2026-12-09T09:30:00Z',
  'paymentId': 'pay_1',
};

void main() {
  Future<void> open(
    WidgetTester t, {
    required String status,
    Object? collection = _paid,
    int collectionStatus = 200,
  }) async {
    final c = await pumpSignedInApp(
      t,
      (r) => _server(r, status: status, collection: collection, collectionStatus: collectionStatus),
      permissions: const ['SHIPMENT_READ'],
    );
    unawaited(c.read(routerProvider).push('/shipments/s1'));
    await t.pumpAndSettle();
  }

  testWidgets('paid online but not delivered shows the warning', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY');
    expect(find.text('BK-1'), findsWidgets);
    expect(find.text('Paid online, not delivered'), findsOneWidget);
    expect(find.textContaining('₹900.00'), findsWidgets);
  });

  testWidgets('the warning shows the amount actually received online', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY', collection: {..._paid, 'paidAmount': 950});
    expect(find.textContaining('₹950.00 received'), findsOneWidget);
  });

  testWidgets('money captured online on a reopened (PENDING) row still shows the warning', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY', collection: {..._paid, 'status': 'PENDING', 'paidAmount': 420});
    expect(find.text('Paid online, not delivered'), findsOneWidget);
    expect(find.textContaining('₹420.00 received'), findsOneWidget);
  });

  testWidgets('a cash row is never shown as paid online', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY', collection: {..._paid, 'method': 'CASH', 'paidAmount': 900});
    expect(find.text('Paid online, not delivered'), findsNothing);
  });

  testWidgets('no warning once delivered', (t) async {
    await open(t, status: 'DELIVERED');
    expect(find.text('Paid online, not delivered'), findsNothing);
  });

  testWidgets('no warning when nothing is paid yet', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY', collection: {..._paid, 'status': 'PENDING'});
    expect(find.text('Paid online, not delivered'), findsNothing);
  });

  testWidgets('a failed collection call shows no banner and does not block the page', (t) async {
    await open(t, status: 'OUT_FOR_DELIVERY', collectionStatus: 500);
    expect(find.text('Paid online, not delivered'), findsNothing);
    expect(find.text('BK-1'), findsWidgets);
  });
}
