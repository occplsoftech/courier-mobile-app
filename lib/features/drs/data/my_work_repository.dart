import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../auth/application/auth_controller.dart';
import 'drs_repository.dart';
import 'my_deliveries.dart';

/// A manifest (THC) the signed-in delivery person is driving. Read-only.
class MyThc {
  const MyThc({
    required this.id,
    required this.manifestNumber,
    required this.status,
    this.destinationCity,
    this.dispatchedAt,
    this.shipmentCount = 0,
  });

  final String id;
  final String manifestNumber;
  final String status;
  final String? destinationCity;
  final DateTime? dispatchedAt;
  final int shipmentCount;

  factory MyThc.fromJson(Map<String, dynamic> j) => MyThc(
    id: j['id']?.toString() ?? '',
    manifestNumber: jStr(j['manifestNumber']) ?? '',
    status: jStr(j['status']) ?? '',
    destinationCity: jStr(j['destinationCity']),
    dispatchedAt: jTime(j['dispatchedAt']),
    shipmentCount: jInt(j['shipmentCount']) ?? 0,
  );
}

/// Make my DRS: can one scanned or typed number go on the delivery boy's own DRS?
class SelfDrsCheck {
  const SelfDrsCheck({
    required this.ok,
    required this.number,
    this.mine = false,
    this.shipmentId,
    this.kind,
    this.receiverName,
    this.area,
    this.codAmount,
    this.reason,
  });

  final bool ok;

  /// Already on this delivery boy's own DRS (counts as done after a lost answer).
  final bool mine;
  final String number;
  final String? shipmentId;

  /// `LOCAL_BOOKING` (booked here) or `IN_SCANNED` (in-scanned here).
  final String? kind;
  final String? receiverName;
  final String? area;
  final num? codAmount;
  final String? reason;

  factory SelfDrsCheck.fromJson(Map<String, dynamic> j, String typed) => SelfDrsCheck(
    ok: j['ok'] == true,
    mine: j['mine'] == true,
    number: shipmentNo(jStr(j['shipmentNumber']), jStr(j['trackingNumber']) ?? typed),
    shipmentId: jStr(j['shipmentId']),
    kind: jStr(j['kind']),
    receiverName: jStr(j['receiverName']),
    area: jStr(j['area']),
    codAmount: jNum(j['codAmount']),
    reason: jStr(j['reason']),
  );
}

/// What `POST /me/drs` did: the new DRS number (null when nothing went) and one row per shipment.
class SelfDrsResult {
  const SelfDrsResult({required this.drsNumber, required this.rows});

  final String? drsNumber;
  final List<({String shipmentId, String number, bool ok, String? reason})> rows;

  factory SelfDrsResult.fromJson(Map<String, dynamic> j) => SelfDrsResult(
    drsNumber: jStr(j['drsNumber']),
    rows: [
      for (final r in jList(j['rows']))
        (
          shipmentId: jStr(r['shipmentId']) ?? '',
          number: shipmentNo(jStr(r['shipmentNumber']), jStr(r['trackingNumber']) ?? ''),
          ok: r['ok'] == true,
          reason: jStr(r['reason']),
        ),
    ],
  );
}

/// The signed-in delivery person's own work (`/api/v1/me/...`).
class MyWorkRepository {
  MyWorkRepository(this._api);

  final ApiClient _api;

  /// Runs for [date] and the day before it (the server buckets runs by UTC day), newest first.
  Future<List<DrsRun>> runs(DateTime date) => _api.get(
    '/api/v1/me/drs',
    query: {'date': Fmt.apiDate(date)},
    parse: (d) => jList(d).map(DrsRun.fromJson).toList()..sort((a, b) => b.runDate.compareTo(a.runDate)),
  );

  Future<SelfDrsCheck> checkSelfDrs(String number) =>
      _api.get('/api/v1/me/drs/check', query: {'number': number}, parse: (d) => SelfDrsCheck.fromJson(jMap(d), number));

  /// Not idempotent: each call that takes something makes a new DRS number.
  Future<SelfDrsResult> startSelfDrs(List<String> shipmentIds, {String? vehicleId}) => _api.post(
    '/api/v1/me/drs',
    body: {'shipmentIds': shipmentIds, 'vehicleId': vehicleId},
    parse: (d) => SelfDrsResult.fromJson(jMap(d)),
  );

  /// My Deliveries: pending, delivered in the last 7 days, and POD still to upload.
  Future<MyDeliveries> deliveries() => _api.get(
    '/api/v1/me/deliveries',
    parse: (d) => MyDeliveries.fromJson(d is Map ? d.cast<String, dynamic>() : null),
  );

  Future<List<MyThc>> thcs() => _api.get('/api/v1/me/thc', parse: (d) => jList(d).map(MyThc.fromJson).toList());
}

final myWorkRepositoryProvider = Provider<MyWorkRepository>((ref) => MyWorkRepository(ref.watch(apiClientProvider)));

final myRunsProvider = FutureProvider.autoDispose<List<DrsRun>>((ref) {
  ref.watch(sessionProvider.select((s) => s?.userId));
  return ref.watch(myWorkRepositoryProvider).runs(DateTime.now());
});

final myThcsProvider = FutureProvider.autoDispose<List<MyThc>>((ref) {
  ref.watch(sessionProvider.select((s) => s?.userId));
  return ref.watch(myWorkRepositoryProvider).thcs();
});
