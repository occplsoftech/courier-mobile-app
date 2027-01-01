import 'dart:async';

import 'package:branch_ops/core/config/env.dart';
import 'package:branch_ops/features/shipments/data/shipment_models.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> _shipment(String status, {Map<String, dynamic> extra = const {}}) => {
  'id': 's1',
  'shipmentNumber': 'BK-1',
  'trackingNumber': 'AWB1',
  'status': status,
  'receiverName': 'Ravi Kumar',
  ...extra,
};

Future<FakeResponse> _server(
  RequestOptions r, {
  required String status,
  Object? collection,
  int collectionStatus = 200,
  Map<String, dynamic> extra = const {},
}) async {
  switch (r.path) {
    case '/api/v1/shipments/s1':
      return (status: 200, body: ok(_shipment(status, extra: extra)));
    case '/api/v1/shipments/s1/pod/verification':
      return (status: 404, body: errorBody('No POD', code: 'NOT_FOUND'));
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
    Map<String, dynamic> extra = const {},
  }) async {
    final c = await pumpSignedInApp(
      t,
      (r) => _server(r, status: status, collection: collection, collectionStatus: collectionStatus, extra: extra),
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

  testWidgets('booked at the customer: At customer until the hub receives it', (t) async {
    await open(t, status: 'BOOKED', extra: {'bookedAt': 'CUSTOMER', 'pickupReceivedAt': null});
    expect(find.text('At customer'), findsOneWidget);
  });

  testWidgets('received at the hub: no At customer badge', (t) async {
    await open(
      t,
      status: 'READY_FOR_MANIFEST',
      extra: {'bookedAt': 'CUSTOMER', 'pickupReceivedAt': '2027-01-01T10:00:00Z'},
    );
    expect(find.text('At customer'), findsNothing);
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

  group('proof of delivery', () {
    testWidgets('delivered from the web with a photo only: the card shows the shipment POD photo with the token', (
      t,
    ) async {
      await open(
        t,
        status: 'DELIVERED',
        extra: {'podPhotoUrl': '/api/v1/files/pod-1.jpg', 'deliveredAt': '2026-12-10T06:00:00Z'},
      );
      await t.scrollUntilVisible(find.text('Proof of delivery'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Proof of delivery'), findsWidgets);
      final image = t.widget<Image>(find.byType(Image).last).image as NetworkImage;
      expect(image.url, '${Env.apiBaseUrl}/api/v1/files/pod-1.jpg');
      expect(image.headers?['Authorization'], startsWith('Bearer '));
    });

    testWidgets('delivered with no POD anywhere: no card', (t) async {
      await open(t, status: 'DELIVERED');
      expect(find.text('POD image could not be loaded.'), findsNothing);
      expect(find.byType(Image), findsNothing);
    });
  });

  group('PodInfo.merge', () {
    ShipmentDetail shipment(Map<String, dynamic> extra) =>
        ShipmentDetail.fromJson(_shipment('DELIVERED', extra: extra));

    test('no verification: built from the shipment POD photo, signature and delivered date', () {
      final p = PodInfo.merge(
        null,
        shipment({
          'podPhotoUrl': 'https://cdn/p.jpg',
          'podSignatureUrl': '/sig.png',
          'deliveredAt': '2026-12-10T06:00:00Z',
        }),
      )!;
      expect(p.photoUrl, 'https://cdn/p.jpg');
      expect(p.signatureUrl, '/sig.png');
      expect(p.deliveryDate, DateTime.utc(2026, 12, 10, 6));
      expect(p.verificationStatus, isNull);
    });

    test('no verification and nothing on the shipment: null', () {
      expect(PodInfo.merge(null, shipment({})), isNull);
    });

    test('a verification keeps its own values and borrows only what it lacks', () {
      final p = PodInfo.merge(
        const PodInfo(photoUrl: '/v.jpg', verificationStatus: 'PASS'),
        shipment({'podPhotoUrl': '/s.jpg', 'podSignatureUrl': '/sig.png'}),
      )!;
      expect(p.photoUrl, '/v.jpg');
      expect(p.signatureUrl, '/sig.png');
      expect(p.verificationStatus, 'PASS');
    });
  });
}
