import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_response.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';

/// A loading sheet is a courier-service manifest (`/api/v1/manifests`).
class LoadingSheet {
  const LoadingSheet({
    required this.id,
    required this.number,
    required this.status,
    required this.bookingBranchId,
    this.deliveryBranchId,
    this.deliveryMode,
    this.shipmentCount = 0,
    this.totalPackages = 0,
    this.totalWeight,
    this.createdAt,
    this.dispatchedAt,
    this.vehicleId,
    this.driverUserId,
    this.remarks,
    this.pickupToHub = false,
    this.pickupFromName,
  });

  final String id;
  final String number;

  /// CREATED (open, waiting for THC) → DISPATCHED → COMPLETED.
  final String status;
  final String bookingBranchId;
  final String? deliveryBranchId;
  final String? deliveryMode;
  final int shipmentCount;
  final int totalPackages;
  final num? totalWeight;
  final DateTime? createdAt;
  final DateTime? dispatchedAt;
  final String? vehicleId;
  final String? driverUserId;
  final String? remarks;

  /// A "Pickup to my hub" sheet: parcels booked at the customer, brought to the hub that booked them.
  final bool pickupToHub;

  /// The customers a pickup sheet collects from, comma-joined by the server.
  final String? pickupFromName;

  bool get isOpen => status == 'CREATED';

  /// What the app shows as From: the customers of a pickup sheet, else the branch it left from.
  String? fromLabel(Map<String, Branch> branches) =>
      manifestFrom(pickupFromName: pickupFromName, bookingBranchId: bookingBranchId, branches: branches);

  factory LoadingSheet.fromJson(Map<String, dynamic> j) => LoadingSheet(
    id: j['id'] as String,
    number: j['manifestNumber'] as String? ?? '',
    status: j['status'] as String? ?? '',
    bookingBranchId: j['bookingBranchId'] as String? ?? '',
    deliveryBranchId: jStr(j['deliveryBranchId']),
    deliveryMode: jStr(j['deliveryMode']),
    shipmentCount: jInt(j['shipmentCount']) ?? 0,
    totalPackages: jInt(j['totalPackages']) ?? 0,
    totalWeight: jNum(j['totalWeight']),
    createdAt: jTime(j['createdAt']),
    dispatchedAt: jTime(j['dispatchedAt']),
    vehicleId: jStr(j['vehicleId']),
    driverUserId: jStr(j['driverUserId']),
    remarks: jStr(j['remarks']),
    pickupToHub: j['pickupToHub'] == true,
    pickupFromName: jStr(j['pickupFromName']),
  );
}

/// A manifest's From: a pickup sheet's customers when the server named them, else its booking branch.
String? manifestFrom({
  required String? pickupFromName,
  required String? bookingBranchId,
  required Map<String, Branch> branches,
}) {
  final customers = pickupFromName?.trim() ?? '';
  return customers.isNotEmpty ? customers : branches[bookingBranchId]?.label;
}

/// How the destination is chosen.
enum LoadingMode {
  /// Send to a branch or hub. Shipments not yet routed to a branch.
  branch,

  /// At a hub: send shipments onward to the next stop already set on them.
  nextStop,

  /// At a hub: "Pickup to my hub", bringing parcels booked at the customer to this hub.
  pickup,
}

/// Statuses a shipment can be loaded from (`ShipmentStatus`).
const loadableStatuses = {'BOOKED', 'READY_FOR_MANIFEST'};

final loadingSheetRepositoryProvider = Provider<LoadingSheetRepository>(
  (ref) => LoadingSheetRepository(ref.watch(apiClientProvider)),
);

class LoadingSheetRepository {
  LoadingSheetRepository(this._api);

  final ApiClient _api;

  Future<PageResponse<LoadingSheet>> list({required String branchId, required String status, int page = 0}) => _api.get(
    '/api/v1/manifests',
    query: {
      'bookingBranchId': branchId,
      'status': status,
      'flowType': 'STANDARD',
      'page': page,
      'size': 20,
      'sort': 'createdAt,desc',
    },
    parse: (d) => PageResponse.fromJson(jMap(d), LoadingSheet.fromJson),
  );

  Future<LoadingSheet> byId(String id) =>
      _api.get('/api/v1/manifests/$id', parse: (d) => LoadingSheet.fromJson(jMap(d)));

  Future<List<ShipmentSummary>> shipmentsOf(String id) =>
      _api.get('/api/v1/manifests/$id/shipments', parse: (d) => jList(d).map(ShipmentSummary.fromJson).toList());

  Future<void> removeShipment(String manifestId, String shipmentId) =>
      _api.delete('/api/v1/manifests/$manifestId/shipments/$shipmentId', parse: (_) {});

  /// Shipments at [branchId] that can go on a sheet. For [LoadingMode.nextStop]
  /// pass [nextLocationId] to get only those headed there; for branch mode
  /// only shipments not yet routed to a delivery branch are returned. Every page: a busy branch has more than one,
  /// and the newest bookings (the ones being scanned) are on the last.
  Future<List<ShipmentSummary>> eligible({
    required String branchId,
    required LoadingMode mode,
    String? nextLocationId,
  }) => allPages(
    (page) => _api.get(
      '/api/v1/shipments',
      query: {
        if (mode == LoadingMode.pickup) ...{
          // Booked here, still at the customer: not at any location yet.
          'awaitingPickup': true,
          'status': 'BOOKED',
          'bookingBranchId': branchId,
        } else ...{
          'currentLocationId': branchId,
          'status': loadableStatuses.toList(),
          // Parcels still at the customer never go on a normal sheet.
          'awaitingPickup': false,
          if (mode == LoadingMode.branch) 'unassignedDeliveryBranch': true,
          if (mode == LoadingMode.nextStop && nextLocationId != null) 'nextLocationId': nextLocationId,
        },
        'flowType': 'STANDARD',
        'page': page,
        'size': 100,
        'sort': 'createdDate,asc',
      },
      parse: (d) => PageResponse.fromJson(jMap(d), ShipmentSummary.fromJson),
    ),
  );

  /// Not idempotent: never call twice for one selection without checking the
  /// outcome of the first call.
  Future<LoadingSheet> create({
    required String branchId,
    required String destinationId,
    required bool toHub,
    required List<String> shipmentIds,
    String? remarks,
  }) => _api.post(
    '/api/v1/manifests',
    body: {
      'bookingBranchId': branchId,
      'deliveryBranchId': destinationId,
      'deliveryMode': 'BRANCH_DELIVERY',
      'destinationCity': null,
      'shipmentIds': shipmentIds,
      // A hub is only a stop on the way: the server then leaves the delivery branch open.
      'hubTransfer': toHub,
      'flowType': 'STANDARD',
      if (remarks != null && remarks.trim().isNotEmpty) 'remarks': remarks.trim(),
    },
    parse: (d) => LoadingSheet.fromJson(jMap(d)),
  );

  /// "Pickup to my hub": from [hubId] to itself. The server dispatches it at once. Vehicle and driver are optional and
  /// sent only when filled. Not idempotent, as [create].
  Future<LoadingSheet> createPickup({
    required String hubId,
    required List<String> shipmentIds,
    String? vehicleId,
    String? driverName,
    String? driverMobile,
    String? remarks,
  }) {
    String? t(String? v) => v == null || v.trim().isEmpty ? null : v.trim();
    return _api.post(
      '/api/v1/manifests',
      body: {
        'bookingBranchId': hubId,
        'deliveryBranchId': hubId,
        'deliveryMode': 'BRANCH_DELIVERY',
        'shipmentIds': shipmentIds,
        'hubTransfer': false,
        'pickupToHub': true,
        'flowType': 'STANDARD',
        'vehicleId': ?t(vehicleId),
        'driverName': ?t(driverName),
        'driverMobile': ?t(driverMobile),
        'remarks': ?t(remarks),
      },
      parse: (d) => LoadingSheet.fromJson(jMap(d)),
    );
  }
}

/// Why a shipment cannot go on this sheet, or null if it can. A first check on
/// the phone so staff get an answer right after scanning; the server checks again.
String? loadingIneligibility(
  ShipmentSummary s, {
  required String branchId,
  required LoadingMode mode,
  String? destinationId,
}) {
  if (s.manifestId != null && !loadableStatuses.contains(s.status)) return 'Already on a manifest.';
  if (mode == LoadingMode.pickup) {
    if (s.bookedAt != 'CUSTOMER') return 'Not booked at the customer.';
    if (!s.awaitingPickup) return 'Already received at the hub.';
    if (s.status != 'BOOKED') return 'Status is ${s.status.replaceAll('_', ' ').toLowerCase()}.';
    if (s.bookingBranchId != branchId) return 'Booked at another hub.';
    return null;
  }
  if (s.awaitingPickup) return 'Still at the customer — receive it at the hub first.';
  if (!loadableStatuses.contains(s.status)) return 'Status is ${s.status.replaceAll('_', ' ').toLowerCase()}.';
  if (s.currentLocationId != branchId) return 'Not at your branch.';
  if (s.flowType != null && s.flowType != 'STANDARD') return 'Not a standard-flow shipment.';
  switch (mode) {
    case LoadingMode.branch:
      if (s.nextLocationId != null || s.deliveryBranchId != null) {
        return 'Already routed to a branch. Use Next stop.';
      }
    case LoadingMode.nextStop:
      final next = s.nextLocationId ?? s.deliveryBranchId;
      if (next == null) return 'No next stop set. Use To branch.';
      if (destinationId != null && next != destinationId) return 'Headed to a different branch.';
    case LoadingMode.pickup:
      break;
  }
  return null;
}
