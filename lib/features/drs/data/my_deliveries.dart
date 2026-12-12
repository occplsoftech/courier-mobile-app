import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../auth/application/auth_controller.dart';
import 'my_work_repository.dart';

/// POD state of a delivered shipment (server `podState`).
enum PodState {
  none('NONE'),
  checking('CHECKING'),
  approved('APPROVED'),
  rejected('REJECTED'),
  notNeeded('NOT_NEEDED');

  const PodState(this.code);
  final String code;

  static PodState? parse(Object? v) => PodState.values.where((s) => s.code == v).firstOrNull;
}

/// One shipment on My Deliveries: still out with the rider, or delivered by him in the last 7 days.
class DeliveryItem {
  const DeliveryItem({
    required this.shipmentId,
    required this.trackingNumber,
    this.shipmentNumber,
    this.drsNumber,
    this.receiverName,
    this.receiverAddress,
    this.receiverContact,
    this.codAmount,
    this.assignedAt,
    this.deliveredAt,
    this.podState,
    this.podReason,
  });

  factory DeliveryItem.fromJson(Map<String, dynamic> j) => DeliveryItem(
    shipmentId: j['shipmentId'] as String,
    trackingNumber: (j['trackingNumber'] as String?) ?? '',
    shipmentNumber: j['shipmentNumber'] as String?,
    drsNumber: j['drsNumber'] as String?,
    receiverName: j['receiverName'] as String?,
    receiverAddress: j['receiverAddress'] as String?,
    receiverContact: j['receiverContact'] as String?,
    codAmount: j['codAmount'] as num?,
    assignedAt: DateTime.tryParse(j['assignedAt'] as String? ?? ''),
    deliveredAt: DateTime.tryParse(j['deliveredAt'] as String? ?? ''),
    podState: PodState.parse(j['podState']),
    podReason: j['podReason'] as String?,
  );

  final String shipmentId;
  final String trackingNumber;
  final String? shipmentNumber;

  /// What people see: the shipment no. (the AWB only for an older server that does not send it).
  String get number => shipmentNo(shipmentNumber, trackingNumber);
  final String? drsNumber;
  final String? receiverName;
  final String? receiverAddress;
  final String? receiverContact;
  final num? codAmount;
  final DateTime? assignedAt;
  final DateTime? deliveredAt;
  final PodState? podState;
  final String? podReason;
}

/// The three My Work tabs: Pending, Delivered (last 7 days) and POD (no photo yet or rejected).
class MyDeliveries {
  const MyDeliveries({
    this.pending = const [],
    this.delivered = const [],
    this.podPending = const [],
    this.pendingCount = 0,
    this.deliveredCount = 0,
    this.podPendingCount = 0,
    this.podRejectedCount = 0,
  });

  factory MyDeliveries.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const MyDeliveries();
    final c = (j['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
    int n(String k) => (c[k] as num?)?.toInt() ?? 0;
    return MyDeliveries(
      pending: jList(j['pending']).map(DeliveryItem.fromJson).toList(),
      delivered: jList(j['delivered']).map(DeliveryItem.fromJson).toList(),
      podPending: jList(j['podPending']).map(DeliveryItem.fromJson).toList(),
      pendingCount: n('pending'),
      deliveredCount: n('delivered'),
      podPendingCount: n('podPending'),
      podRejectedCount: n('podRejected'),
    );
  }

  final List<DeliveryItem> pending;
  final List<DeliveryItem> delivered;
  final List<DeliveryItem> podPending;
  final int pendingCount;
  final int deliveredCount;
  final int podPendingCount;
  final int podRejectedCount;
}

final myDeliveriesProvider = FutureProvider.autoDispose<MyDeliveries>((ref) {
  ref.watch(sessionProvider.select((s) => s?.userId));
  return ref.watch(myWorkRepositoryProvider).deliveries();
});
