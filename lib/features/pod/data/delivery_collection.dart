import '../../../core/format.dart';

/// What the delivery person may have to collect: To-Pay freight, COD, or nothing.
enum CollectionKind { toPay, cod, none }

CollectionKind _kind(Object? v) => switch (v) {
  'TO_PAY' => CollectionKind.toPay,
  'COD' => CollectionKind.cod,
  _ => CollectionKind.none,
};

/// Server answer for a shipment's collection at delivery (`collection`, `collection/qr`, `collection/status`).
class DeliveryCollection {
  const DeliveryCollection({
    required this.amount,
    required this.kind,
    required this.onlineAvailable,
    this.method,
    this.paid = false,
    this.qrImageUrl,
    this.qrCloseBy,
    this.paidAt,
    this.paymentId,
  });

  final num amount;
  final CollectionKind kind;

  /// Whether the company can take Online (Razorpay) payments.
  final bool onlineAvailable;

  /// `CASH`, `ONLINE` or null while nothing is chosen.
  final String? method;

  /// The online payment arrived in full (server status PAID).
  final bool paid;
  final String? qrImageUrl;
  final DateTime? qrCloseBy;
  final DateTime? paidAt;
  final String? paymentId;

  /// Money must be collected before this shipment can be delivered.
  bool get dueNow => amount > 0 && kind != CollectionKind.none;

  factory DeliveryCollection.fromJson(Map<String, dynamic> j) => DeliveryCollection(
    amount: jNum(j['amount']) ?? 0,
    kind: _kind(j['kind']),
    onlineAvailable: j['onlineAvailable'] == true,
    method: jStr(j['method']),
    paid: j['status'] == 'PAID',
    qrImageUrl: jStr(j['qrImageUrl']),
    qrCloseBy: jTime(j['qrCloseBy']),
    paidAt: jTime(j['paidAt']),
    paymentId: jStr(j['paymentId']),
  );
}

/// An online payment already received for a shipment that is not delivered yet.
class PaidNotDelivered {
  const PaidNotDelivered({
    required this.shipmentId,
    required this.shipmentNumber,
    required this.amount,
    required this.shipmentStatus,
    this.paidAt,
    this.paymentId,
  });

  final String shipmentId;
  final String shipmentNumber;
  final num amount;
  final String shipmentStatus;
  final DateTime? paidAt;
  final String? paymentId;

  factory PaidNotDelivered.fromJson(Map<String, dynamic> j) => PaidNotDelivered(
    shipmentId: j['shipmentId'] as String? ?? '',
    shipmentNumber: j['shipmentNumber'] as String? ?? '',
    amount: jNum(j['amount']) ?? 0,
    shipmentStatus: j['shipmentStatus'] as String? ?? '',
    paidAt: jTime(j['paidAt']),
    paymentId: jStr(j['paymentId']),
  );
}
