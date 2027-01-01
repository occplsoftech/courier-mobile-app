import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../../thc/data/thc_repository.dart';

/// Per-shipment result of a bulk movement call (in-scan, out-for-delivery).
class MovementOutcome {
  const MovementOutcome({required this.reference, required this.success, this.message});

  final String reference;
  final bool success;
  final String? message;

  factory MovementOutcome.fromJson(Map<String, dynamic> j) => MovementOutcome(
    reference: j['reference'] as String? ?? '',
    success: j['success'] == true,
    message: jStr(j['message']),
  );
}

class BulkResult {
  const BulkResult({
    required this.results,
    required this.successCount,
    required this.failureCount,
    this.drsNumber,
    this.shortageTicket,
  });

  final List<MovementOutcome> results;
  final int successCount;
  final int failureCount;
  final String? drsNumber;
  final String? shortageTicket;

  factory BulkResult.fromJson(Map<String, dynamic> j) => BulkResult(
    results: jList(j['results']).map(MovementOutcome.fromJson).toList(),
    successCount: jInt(j['successCount']) ?? 0,
    failureCount: jInt(j['failureCount']) ?? 0,
    drsNumber: jStr(j['drsNumber']),
    shortageTicket: jStr(j['shortageTicketNumber']),
  );
}

/// A credit (To Be Billed) booking whose client asked us to collect [codAmount] from the receiver.
bool collectsForClient(Option mode, num? codAmount) =>
    mode.flags['requiresCreditAccount'] == true && (codAmount ?? 0) > 0;

/// What the receiver pays at the door, by the rule the server debits with: COD is the goods amount
/// ([codAmount]) or, for a counter COD booked without one, our freight; To-Pay is our freight.
/// A credit booking with a [codAmount] is collected the same way: its freight is billed to the client.
/// Null when the mode collects nothing at delivery or the amount is not known.
num? collectAmount(Option? mode, {num? netAmount, num? codAmount}) {
  if (mode == null) return null;
  if (collectsForClient(mode, codAmount)) return codAmount;
  if (mode.flags['cashOnDelivery'] == true) return (codAmount ?? 0) > 0 ? codAmount : netAmount;
  return mode.flags['collectAtDelivery'] == true ? netAmount : null;
}

/// An outside transporter who can take a run out.
class CoLoader {
  const CoLoader({required this.id, required this.name, this.phone});

  final String id;
  final String name;
  final String? phone;

  factory CoLoader.fromJson(Map<String, dynamic> j) =>
      CoLoader(id: j['id'] as String, name: j['name'] as String? ?? '', phone: jStr(j['phone']));
}

/// One DRS. Taken out by exactly one of a delivery boy, a co-loader or a vendor.
class DrsRun {
  const DrsRun({
    this.deliveryUserId,
    this.coLoaderId,
    this.vendorBranchId,
    required this.deliveryBranchId,
    required this.runDate,
    this.drsNumber,
    this.shipmentCount = 0,
    this.deliveredCount = 0,
    this.pendingCount = 0,
    this.failedCount = 0,
    this.selfMade = false,
  });

  final String? deliveryUserId;
  final String? coLoaderId;

  /// The vendor (Pickup-Delivery Partner branch).
  final String? vendorBranchId;
  final String deliveryBranchId;
  final DateTime runDate;
  final String? drsNumber;
  final int shipmentCount;
  final int deliveredCount;
  final int pendingCount;

  /// Failed attempts on this run; not counted as pending.
  final int failedCount;

  /// The delivery boy made this DRS himself (Make my DRS).
  final bool selfMade;

  /// The run's own screen.
  String get route => Uri(
    path: '/drs/run',
    queryParameters: {
      'user': ?deliveryUserId,
      'coLoader': ?coLoaderId,
      'vendor': ?vendorBranchId,
      'branch': deliveryBranchId,
      'date': Fmt.apiDate(runDate),
      'drs': ?drsNumber,
    },
  ).toString();

  /// Name and phone of who takes the run out, from the lists the caller has loaded.
  ({String name, String? phone}) partner({
    List<StaffUser> users = const [],
    Map<String, Branch> branches = const {},
    List<CoLoader> coLoaders = const [],
  }) {
    if (vendorBranchId case final id?) {
      final v = branches[id];
      return (name: v == null ? 'Vendor' : '${v.label} (vendor)', phone: null);
    }
    if (coLoaderId case final id?) {
      final c = coLoaders.where((x) => x.id == id).firstOrNull;
      return (name: c == null ? 'Co-loader' : '${c.name} (co-loader)', phone: c?.phone);
    }
    final u = users.where((x) => x.id == deliveryUserId).firstOrNull;
    return (name: u?.name ?? 'Delivery partner', phone: u?.mobile);
  }

  factory DrsRun.fromJson(Map<String, dynamic> j) => DrsRun(
    deliveryUserId: jStr(j['deliveryUserId']),
    coLoaderId: jStr(j['coLoaderId']),
    vendorBranchId: jStr(j['vendorBranchId']),
    deliveryBranchId: j['deliveryBranchId'] as String,
    runDate: DateTime.parse(j['runDate'] as String),
    drsNumber: jStr(j['drsNumber']),
    shipmentCount: jInt(j['shipmentCount']) ?? 0,
    deliveredCount: jInt(j['deliveredCount']) ?? 0,
    pendingCount: jInt(j['pendingCount']) ?? 0,
    failedCount: jInt(j['failedCount']) ?? 0,
    selfMade: j['selfMade'] == true,
  );
}

class DrsRow {
  const DrsRow({
    required this.shipmentId,
    required this.trackingNumber,
    required this.status,
    this.shipmentNumber,
    this.receiverName,
    this.receiverAddress,
    this.receiverContact,
    this.paymentModeId,
    this.netAmount,
    this.codAmount,
    this.deliveredAt,
    this.toCity,
  });

  final String shipmentId;
  final String trackingNumber;
  final String status;
  final String? shipmentNumber;
  final String? receiverName;
  final String? receiverAddress;
  final String? receiverContact;
  final String? paymentModeId;

  /// What the app shows: the shipment number (see [shipmentNo]).
  String get number => shipmentNo(shipmentNumber, trackingNumber);
  final num? netAmount;

  /// COD goods amount to collect for the shipper; null when none.
  final num? codAmount;
  final DateTime? deliveredAt;
  final String? toCity;

  factory DrsRow.fromJson(Map<String, dynamic> j) => DrsRow(
    shipmentId: j['shipmentId'] as String,
    trackingNumber: j['trackingNumber'] as String? ?? '',
    status: j['status'] as String? ?? '',
    shipmentNumber: jStr(j['shipmentNumber']),
    receiverName: jStr(j['receiverName']),
    receiverAddress: jStr(j['receiverAddress']),
    receiverContact: jStr(j['receiverContact']),
    paymentModeId: jStr(j['paymentModeId']),
    netAmount: jNum(j['netAmount']),
    codAmount: jNum(j['codAmount']),
    deliveredAt: jTime(j['deliveredAt']),
    toCity: jStr(j['toCity']),
  );
}

/// An incoming THC (dispatched loading sheet headed to this branch).
class IncomingSheet {
  const IncomingSheet({
    required this.id,
    required this.number,
    required this.fromBranchId,
    this.dispatchedAt,
    this.shipmentCount = 0,
    this.pickupToHub = false,
    this.pickupFromName,
  });

  final String id;
  final String number;
  final String fromBranchId;

  /// A "Pickup to my hub" sheet: its From is the customers ([pickupFromName]), received by package scans only.
  final bool pickupToHub;
  final String? pickupFromName;
  final DateTime? dispatchedAt;
  final int shipmentCount;

  factory IncomingSheet.fromJson(Map<String, dynamic> j) => IncomingSheet(
    id: j['id'] as String,
    number: j['manifestNumber'] as String? ?? '',
    fromBranchId: j['bookingBranchId'] as String? ?? '',
    dispatchedAt: jTime(j['dispatchedAt']),
    shipmentCount: jInt(j['shipmentCount']) ?? 0,
    pickupToHub: j['pickupToHub'] == true,
    pickupFromName: jStr(j['pickupFromName']),
  );
}

/// Which shipments a DRS can be made from, as on the web Out For Delivery page.
enum DrsSource {
  /// Received (IN_SCAN) shipments whose delivery branch is this branch.
  branch,

  /// At a hub: shipments not routed to a branch, delivered straight from the hub.
  hubDirect,
}

final drsRepositoryProvider = Provider<DrsRepository>((ref) => DrsRepository(ref.watch(apiClientProvider)));

final coLoadersProvider = FutureProvider.autoDispose<List<CoLoader>>(
  (ref) => ref.watch(drsRepositoryProvider).coLoaders(),
);

class DrsRepository {
  DrsRepository(this._api);

  final ApiClient _api;

  // ---------------------------------------------------------------- receive

  Future<List<IncomingSheet>> incoming(String branchId) => _api.get(
    '/api/v1/manifests',
    query: {
      'status': 'DISPATCHED',
      'deliveryBranchId': branchId,
      'flowType': 'STANDARD',
      'size': 50,
      'sort': 'dispatchedAt,desc',
    },
    parse: (d) => PageResponse.fromJson(jMap(d), IncomingSheet.fromJson).content,
  );

  /// Marks shipments received at [branchId]. Shipments of [manifestNumber]
  /// left out are sent as missing so the server can raise a shortage ticket.
  Future<BulkResult> inScan({
    required String branchId,
    required List<String> received,
    String? manifestNumber,
    List<String> missing = const [],
    String? remarks,
    List<String>? scannedPackages,
  }) => _api.post(
    '/api/v1/shipment-movement/in-scan',
    body: {
      'receivingBranchId': branchId,
      'trackingNumbers': received,
      'manifestNumber': manifestNumber,
      'missingTrackingNumbers': missing,
      if (remarks != null && remarks.trim().isNotEmpty) 'remarks': remarks.trim(),
      // Package labels (`<AWB>-NNN`): a shipment is then received only when all its packages are in. A parcel picked
      // up from the customer is refused without them.
      'scannedPackages': ?scannedPackages,
    },
    parse: (d) => BulkResult.fromJson(jMap(d)),
  );

  // ---------------------------------------------------------------- DRS

  /// Every page: a busy branch has more than one, and the newest are on the last.
  Future<List<ShipmentSummary>> readyForDelivery(String branchId, DrsSource source) => allPages(
    (page) => _api.get(
      '/api/v1/shipments',
      query: switch (source) {
        DrsSource.branch => {'deliveryBranchId': branchId, 'status': 'IN_SCAN'},
        DrsSource.hubDirect => {
          'currentLocationId': branchId,
          'unassignedDeliveryBranch': true,
          'status': 'READY_FOR_MANIFEST',
        },
      }..addAll({'page': page, 'size': 100, 'sort': 'createdDate,asc'}),
      parse: (d) => PageResponse.fromJson(jMap(d), ShipmentSummary.fromJson),
    ),
  );

  Future<({String maskedMobile, int expiresInMinutes})> requestOtp(String deliveryUserId) => _api.post(
    '/api/v1/shipment-movement/delivery-otp/request',
    body: {'deliveryUserId': deliveryUserId},
    parse: (d) =>
        (maskedMobile: jStr(jMap(d)['maskedMobile']) ?? '', expiresInMinutes: jInt(jMap(d)['expiresInMinutes']) ?? 5),
  );

  Future<void> verifyOtp(String deliveryUserId, String otp) => _api.post(
    '/api/v1/shipment-movement/delivery-otp/verify',
    body: {'deliveryUserId': deliveryUserId, 'otp': otp},
    parse: (_) {},
  );

  /// Creates the DRS. Not idempotent; per-shipment outcomes come back.
  Future<BulkResult> outForDelivery({
    required List<String> shipmentIds,
    required String deliveryUserId,
    String? vehicleId,
    num? fuelCost,
    num? deliveryCharge,
  }) => _api.post(
    '/api/v1/shipment-movement/out-for-delivery',
    body: {
      'shipmentIds': shipmentIds,
      'deliveryUserId': deliveryUserId,
      'vehicleId': vehicleId,
      'fuelCost': fuelCost,
      'deliveryCharge': deliveryCharge,
    },
    parse: (d) => BulkResult.fromJson(jMap(d)),
  );

  Future<List<DrsRun>> runs({required String branchId, required DateTime from, required DateTime to}) => _api.get(
    '/api/v1/shipment-movement/drs',
    query: {'from': Fmt.apiDate(from), 'to': Fmt.apiDate(to), 'deliveryBranchId': branchId},
    parse: (d) => jList(d).map(DrsRun.fromJson).toList()..sort((a, b) => b.runDate.compareTo(a.runDate)),
  );

  /// Switched-off ones too: an older run may still name one.
  Future<List<CoLoader>> coLoaders() =>
      _api.get('/api/v1/co-loaders', query: {'all': true}, parse: (d) => jList(d).map(CoLoader.fromJson).toList());

  Future<({String? drsNumber, List<DrsRow> rows})> runDetail(DrsRun run) => _api.get(
    '/api/v1/shipment-movement/drs/detail',
    query: {
      // The server finds a vendor's run by its DRS number, with no user and no co-loader.
      'deliveryUserId': ?run.deliveryUserId,
      'coLoaderId': ?run.coLoaderId,
      'deliveryBranchId': run.deliveryBranchId,
      'runDate': Fmt.apiDate(run.runDate),
      'drsNumber': ?run.drsNumber,
    },
    parse: (d) =>
        (drsNumber: jStr(jMap(d)['drsNumber']), rows: jList(jMap(d)['shipments']).map(DrsRow.fromJson).toList()),
  );
}
