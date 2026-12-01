import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../auth/application/auth_controller.dart';
import 'drs_repository.dart';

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
