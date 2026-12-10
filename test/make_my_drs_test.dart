import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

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
  });
}
