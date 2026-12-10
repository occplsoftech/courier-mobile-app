import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/drs/data/my_deliveries.dart';
import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> item(String id, {String? pod, String? reason, String? deliveredAt, String? contact = '98'}) => {
  'shipmentId': id,
  'trackingNumber': 'AWB-$id',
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
              'delivered': [item('d1', pod: 'REJECTED', reason: 'photo not clear', deliveredAt: '2026-12-09T08:00:00Z')],
              'podPending': [item('d1', pod: 'REJECTED', reason: 'photo not clear', deliveredAt: '2026-12-09T08:00:00Z')],
              'counts': {'pending': 1, 'delivered': 1, 'podPending': 1, 'podRejected': 1},
            }),
          ),
          _ => (status: 404, body: errorBody('nope')),
        },
      );
      final repo = MyWorkRepository(ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter));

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
}
