import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/api_exception.dart';
import 'package:branch_ops/features/pod/data/delivery_collection.dart';
import 'package:branch_ops/features/pod/data/pod_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> collectionJson({
  num amount = 1200,
  String kind = 'TO_PAY',
  bool onlineAvailable = true,
  String? method,
  String? status,
  String? qrImageUrl,
  String? qrCloseBy,
  num? paidAmount,
  String? paidAt,
  String? paymentId,
}) => {
  'amount': amount,
  'kind': kind,
  'onlineAvailable': onlineAvailable,
  'method': method,
  'status': status,
  'qrImageUrl': qrImageUrl,
  'qrCloseBy': qrCloseBy,
  'paidAmount': paidAmount,
  'paidAt': paidAt,
  'paymentId': paymentId,
};

PodRepository repo(FakeAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  return PodRepository(ApiClient(dio));
}

void main() {
  test('collection parses a pending To-Pay shipment', () async {
    final adapter = FakeAdapter((r) async => (status: 200, body: ok(collectionJson())));
    final c = await repo(adapter).collection('s1');
    expect(adapter.requests.single.method, 'GET');
    expect(adapter.requests.single.path, '/api/v1/shipment-movement/s1/collection');
    expect(c.amount, 1200);
    expect(c.kind, CollectionKind.toPay);
    expect(c.onlineAvailable, isTrue);
    expect(c.method, isNull);
    expect(c.paid, isFalse);
    expect(c.dueNow, isTrue);
    expect(c.qrImageUrl, isNull);
    expect(c.qrCloseBy, isNull);
  });

  test('podPhotoRequired: false only when the server says false; missing reads as required', () {
    expect(DeliveryCollection.fromJson({...collectionJson(), 'podPhotoRequired': false}).podPhotoRequired, isFalse);
    expect(DeliveryCollection.fromJson({...collectionJson(), 'podPhotoRequired': true}).podPhotoRequired, isTrue);
    expect(DeliveryCollection.fromJson(collectionJson()).podPhotoRequired, isTrue);
  });

  test('NONE kind and zero amount are not due', () async {
    final none = DeliveryCollection.fromJson(collectionJson(amount: 0, kind: 'NONE', onlineAvailable: false));
    expect(none.kind, CollectionKind.none);
    expect(none.dueNow, isFalse);
    expect(DeliveryCollection.fromJson(collectionJson(amount: 0, kind: 'COD')).dueNow, isFalse);
    expect(DeliveryCollection.fromJson(collectionJson(amount: 50, kind: 'NONE')).dueNow, isFalse);
    expect(DeliveryCollection.fromJson(collectionJson(kind: 'COD')).kind, CollectionKind.cod);
  });

  test('openQr posts and parses the open QR', () async {
    final adapter = FakeAdapter(
      (r) async => (
        status: 200,
        body: ok(
          collectionJson(
            kind: 'COD',
            method: 'ONLINE',
            status: 'PENDING',
            qrImageUrl: 'https://rzp.test/qr.png',
            qrCloseBy: '2026-12-17T10:30:00Z',
          ),
        ),
      ),
    );
    final c = await repo(adapter).openQr('s1');
    expect(adapter.requests.single.method, 'POST');
    expect(adapter.requests.single.path, '/api/v1/shipment-movement/s1/collection/qr');
    expect(c.kind, CollectionKind.cod);
    expect(c.method, 'ONLINE');
    expect(c.paid, isFalse);
    expect(c.qrImageUrl, 'https://rzp.test/qr.png');
    expect(c.qrCloseBy, DateTime.utc(2026, 12, 17, 10, 30));
  });

  test('collectionStatus parses a paid collection', () async {
    final adapter = FakeAdapter(
      (r) async => (
        status: 200,
        body: ok(
          collectionJson(
            method: 'ONLINE',
            status: 'PAID',
            paidAmount: 1250,
            paidAt: '2026-12-17T10:05:00Z',
            paymentId: 'pay_123',
          ),
        ),
      ),
    );
    final c = await repo(adapter).collectionStatus('s1');
    expect(adapter.requests.single.method, 'GET');
    expect(adapter.requests.single.path, '/api/v1/shipment-movement/s1/collection/status');
    expect(c.paid, isTrue);
    expect(c.paidAt, DateTime.utc(2026, 12, 17, 10, 5));
    expect(c.paymentId, 'pay_123');
    expect(c.paidAmount, 1250);
  });

  test('paidNotDelivered parses the list', () async {
    final adapter = FakeAdapter(
      (r) async => (
        status: 200,
        body: ok([
          {
            'shipmentId': 's9',
            'shipmentNumber': 'SH-9',
            'amount': 300.5,
            'paidAt': '2026-12-17T09:00:00Z',
            'paymentId': 'pay_9',
            'shipmentStatus': 'OUT_FOR_DELIVERY',
          },
        ]),
      ),
    );
    final list = await repo(adapter).paidNotDelivered();
    expect(adapter.requests.single.path, '/api/v1/shipment-movement/collections/paid-not-delivered');
    expect(list.single.shipmentId, 's9');
    expect(list.single.shipmentNumber, 'SH-9');
    expect(list.single.amount, 300.5);
    expect(list.single.shipmentStatus, 'OUT_FOR_DELIVERY');
  });

  Future<void> expectBroken(Map<String, dynamic> json) async {
    final adapter = FakeAdapter((r) async => (status: 200, body: ok(json)));
    await expectLater(repo(adapter).collection('s1'), throwsA(isA<ApiException>()));
  }

  test('unknown kind is an error, never "nothing due"', () => expectBroken(collectionJson(kind: 'WHAT')));

  test('TO_PAY or COD without a numeric amount is an error', () async {
    await expectBroken(collectionJson()..remove('amount'));
    await expectBroken(collectionJson(kind: 'COD')..['amount'] = 'abc');
  });

  test('NONE without an amount parses as not due', () async {
    final adapter = FakeAdapter((r) async => (status: 200, body: ok(collectionJson(kind: 'NONE')..remove('amount'))));
    final c = await repo(adapter).collection('s1');
    expect(c.dueNow, isFalse);
  });

  Map<String, dynamic> body(FakeAdapter a) => a.requests.single.data as Map<String, dynamic>;

  FakeAdapter deliverAdapter() =>
      FakeAdapter((r) async => (status: 200, body: ok({'id': 's1', 'status': 'DELIVERED'})));

  test('deliver sends collectionMode when given', () async {
    final adapter = deliverAdapter();
    await repo(adapter).deliver(shipmentId: 's1', receiverName: 'Ravi', collectionMode: 'ONLINE');
    expect(body(adapter)['collectionMode'], 'ONLINE');
  });

  test('deliver omits collectionMode when null', () async {
    final adapter = deliverAdapter();
    await repo(adapter).deliver(shipmentId: 's1', receiverName: 'Ravi');
    expect(body(adapter).containsKey('collectionMode'), isFalse);
  });
}
