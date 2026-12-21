import '../../../core/format.dart';

/// What the delivery person may have to collect: To-Pay freight, COD, or nothing.
enum CollectionKind { toPay, cod, none }

/// Throws [FormatException] for any other value: an unknown kind must never read as "nothing due".
CollectionKind _kind(Object? v) => switch (v) {
  'TO_PAY' => CollectionKind.toPay,
  'COD' => CollectionKind.cod,
  'NONE' => CollectionKind.none,
  _ => throw FormatException('Unknown collection kind: $v'),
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
    this.paidAmount,
    this.podPhotoRequired = true,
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

  /// What Razorpay actually captured (may differ from [amount]); null until paid.
  final num? paidAmount;

  /// The company setting "POD photo required": the delivery person must upload the POD photo before Delivered.
  /// A server that does not send it (older than the setting) is read as required, its rule then.
  final bool podPhotoRequired;

  /// Money has reached the company online for this shipment: paid in full, or captured on a row that went back to
  /// pending (part payment, or the charges rose after the customer paid). Refund if the parcel is not delivered.
  bool get moneyReceivedOnline => method == 'ONLINE' && (paid || (paidAmount ?? 0) > 0);

  /// Money must be collected before this shipment can be delivered.
  bool get dueNow => amount > 0 && kind != CollectionKind.none;

  /// Throws [FormatException] on an unknown `kind`, or a missing/non-numeric `amount` for TO_PAY and COD.
  factory DeliveryCollection.fromJson(Map<String, dynamic> j) {
    final kind = _kind(j['kind']);
    final amount = jNum(j['amount']);
    if (amount == null && kind != CollectionKind.none) throw const FormatException('Collection amount missing');
    return DeliveryCollection._(j, kind, amount ?? 0);
  }

  factory DeliveryCollection._(Map<String, dynamic> j, CollectionKind kind, num amount) => DeliveryCollection(
    amount: amount,
    kind: kind,
    onlineAvailable: j['onlineAvailable'] == true,
    method: jStr(j['method']),
    paid: j['status'] == 'PAID',
    qrImageUrl: jStr(j['qrImageUrl']),
    qrCloseBy: jTime(j['qrCloseBy']),
    paidAt: jTime(j['paidAt']),
    paymentId: jStr(j['paymentId']),
    paidAmount: jNum(j['paidAmount']),
    podPhotoRequired: j['podPhotoRequired'] != false,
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
