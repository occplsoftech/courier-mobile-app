import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../loading_sheet/data/loading_sheet_repository.dart';
import 'shipment_models.dart';
import '../../../core/scan_code.dart';

final shipmentRepositoryProvider = Provider<ShipmentRepository>(
  (ref) => ShipmentRepository(ref.watch(apiClientProvider)),
);

/// Everything the detail / tracking screen shows, loaded together.
class ShipmentView {
  const ShipmentView({
    required this.shipment,
    required this.history,
    this.exceptions = const [],
    this.charges,
    this.deliveryRun,
    this.pod,
    this.files = const [],
    this.sheets = const [],
  });

  /// Uploaded documents, E-Way Bill document and shipment photo.
  final List<ShipmentFile> files;

  /// Loading sheets the shipment has been on (a dispatched one is its THC), newest first.
  final List<LoadingSheet> sheets;

  final ShipmentDetail shipment;

  /// Newest first.
  final List<StatusEvent> history;
  final List<ShipmentExceptionEvent> exceptions;

  /// Null when the user may not see charges or the call failed.
  final Charges? charges;
  final DeliveryRun? deliveryRun;
  final PodInfo? pod;

  /// Last failed delivery attempt and the count so far; null when none.
  DeliveryAttempt? get lastFailedAttempt => DeliveryAttempt.ofShipment(shipment);
}

class ShipmentRepository {
  ShipmentRepository(this._api);

  final ApiClient _api;

  Future<PageResponse<ShipmentSummary>> list({
    required String bookingBranchId,
    String? search,
    Set<String>? statuses,
    int page = 0,
  }) => _api.get(
    '/api/v1/shipments',
    query: {
      'bookingBranchId': bookingBranchId,
      if (search != null && search.isNotEmpty) 'search': search,
      if (statuses != null && statuses.isNotEmpty) 'status': statuses.toList(),
      'page': page,
      'size': 20,
      'sort': 'createdDate,desc',
    },
    parse: (d) => PageResponse.fromJson(jMap(d), ShipmentSummary.fromJson),
  );

  Future<ShipmentDetail> byId(String id) =>
      _api.get('/api/v1/shipments/$id', parse: (d) => ShipmentDetail.fromJson(jMap(d)));

  /// Finds a shipment from a scanned or typed value: AWB, label package id
  /// (`<AWB>-001`), a tracking link, or a shipment number (QR codes on
  /// consignment notes carry the shipment number). The server's track lookup
  /// matches AWB and package id only, so a shipment number is found through
  /// the shipment search with an exact match.
  Future<ShipmentDetail> byAwb(String awb) async {
    ApiException? notFound;
    for (final candidate in scanCandidates(awb)) {
      try {
        return await _api.get(
          '/api/v1/shipments/track/${Uri.encodeComponent(candidate)}',
          parse: (d) => ShipmentDetail.fromJson(jMap(d)),
        );
      } on ApiException catch (e) {
        if (e.kind != ApiErrorKind.notFound) rethrow;
        notFound = e;
      }
    }
    final number = scanCandidates(awb).first;
    final List<ShipmentSummary> hits;
    try {
      hits = await _api.get(
        '/api/v1/shipments',
        query: {'search': number, 'size': 5},
        parse: (d) => PageResponse.fromJson(jMap(d), ShipmentSummary.fromJson).content,
      );
    } on ApiException catch (e) {
      // A delivery person may not search shipments (403); for them the track lookup above is the whole answer.
      if (e.kind == ApiErrorKind.forbidden) throw notFound ?? e;
      rethrow;
    }
    final match = hits
        .where(
          (s) =>
              s.shipmentNumber.toLowerCase() == number.toLowerCase() ||
              s.trackingNumber.toLowerCase() == number.toLowerCase(),
        )
        .firstOrNull;
    if (match == null) throw notFound ?? const ApiException(ApiErrorKind.notFound, 'Not found.');
    return byId(match.id);
  }

  Future<List<StatusEvent>> history(String id) => _api.get(
    '/api/v1/shipments/$id/history',
    parse: (d) => jList(d).map(StatusEvent.fromJson).toList()..sort((a, b) => b.at.compareTo(a.at)),
  );

  Future<Charges> charges(String id) =>
      _api.get('/api/v1/shipments/$id/charges', parse: (d) => Charges.fromJson(jMap(d)));

  Future<DeliveryRun?> deliveryRun(String id) =>
      _api.get('/api/v1/shipments/$id/delivery-run', parse: (d) => d == null ? null : DeliveryRun.fromJson(jMap(d)));

  Future<PodInfo?> pod(String id) =>
      _api.get('/api/v1/shipments/$id/pod/verification', parse: (d) => d == null ? null : PodInfo.fromJson(jMap(d)));

  Future<List<ShipmentExceptionEvent>> exceptions(String id) => _api.get(
    '/api/v1/hub-operations/exceptions',
    query: {'shipmentId': id, 'size': 50},
    parse: (d) => jList(jMap(d)['content']).map(ShipmentExceptionEvent.fromJson).toList(),
  );

  Future<List<ShipmentFile>> documents(String id) => _api.get(
    '/api/v1/shipments/$id/documents',
    parse: (d) => jList(d).map(ShipmentFile.fromDocumentJson).where((f) => f.url.isNotEmpty).toList(),
  );

  Future<LoadingSheet> sheet(String manifestId) =>
      _api.get('/api/v1/manifests/$manifestId', parse: (d) => LoadingSheet.fromJson(jMap(d)));

  /// Shipment plus history (required) and the optional sections, each of which
  /// may be missing (no permission, nothing yet) without failing the screen.
  Future<ShipmentView> view(ShipmentDetail shipment, {required bool withCharges}) async {
    Future<T?> optional<T>(Future<T?> call) async {
      try {
        return await call;
      } on ApiException {
        return null;
      }
    }

    final id = shipment.id;
    final delivered = shipment.status == 'DELIVERED';
    final results = await Future.wait(<Future<Object?>>[
      history(id),
      optional(exceptions(id)),
      withCharges ? optional(charges(id)) : Future.value(),
      optional(deliveryRun(id)),
      delivered ? optional(pod(id)) : Future.value(),
      optional(documents(id)),
    ]);
    final events = results[0]! as List<StatusEvent>;
    // Every sheet it has been on: the current one and those in its history (multi-hop).
    final sheetIds = {?shipment.s('manifestId'), for (final e in events) ?e.manifestId};
    final sheets = (await Future.wait([for (final m in sheetIds) optional(sheet(m))])).nonNulls.toList()
      ..sort((a, b) => (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0)));
    final eway = jMap(shipment.raw['ewayBill']);
    final files = <ShipmentFile>[
      ...?(results[5] as List<ShipmentFile>?),
      if (jStr(eway['documentUrl']) case final url?)
        ShipmentFile(label: ['E-Way Bill', ?jStr(eway['ewayBillNumber'])].join(' '), url: url, type: 'EWAY_BILL'),
      if (shipment.s('shipmentImageUrl') case final url?)
        ShipmentFile(label: 'Shipment photo', url: url, type: 'PHOTO'),
    ];
    return ShipmentView(
      shipment: shipment,
      history: events,
      exceptions: (results[1] as List<ShipmentExceptionEvent>?) ?? const [],
      charges: results[2] as Charges?,
      deliveryRun: results[3] as DeliveryRun?,
      // Delivered from the staff web with a photo: no verification record, only the shipment's POD photo.
      pod: delivered ? PodInfo.merge(results[4] as PodInfo?, shipment) : null,
      files: files,
      sheets: sheets,
    );
  }
}

/// Shipment screen data by id.
final shipmentViewByIdProvider = FutureProvider.autoDispose.family<ShipmentView, ({String id, bool withCharges})>((
  ref,
  arg,
) async {
  final repo = ref.watch(shipmentRepositoryProvider);
  return repo.view(await repo.byId(arg.id), withCharges: arg.withCharges);
});
