import '../../../core/format.dart';

class ShipmentSummary {
  const ShipmentSummary({
    required this.id,
    required this.shipmentNumber,
    required this.trackingNumber,
    required this.status,
    this.bookingDate,
    this.fromCity,
    this.toCity,
    this.senderName,
    this.receiverName,
    this.chargeableWeight,
    this.netAmount,
    this.packages,
    this.createdDate,
    this.currentLocationId,
    this.nextLocationId,
    this.deliveryBranchId,
    this.manifestId,
    this.flowType,
    this.receiverContact,
    this.paymentModeId,
    this.codAmount,
    this.bookingBranchId,
    this.bookedAt,
    this.pickupReceivedAt,
  });

  final String id;
  final String shipmentNumber;
  final String trackingNumber;
  final String status;
  final DateTime? bookingDate;

  /// What the app shows: the shipment number (see [shipmentNo]).
  String get number => shipmentNo(shipmentNumber, trackingNumber);
  final String? fromCity;
  final String? toCity;
  final String? senderName;
  final String? receiverName;
  final num? chargeableWeight;
  final num? netAmount;
  final int? packages;
  final DateTime? createdDate;
  final String? currentLocationId;
  final String? nextLocationId;
  final String? deliveryBranchId;
  final String? manifestId;
  final String? flowType;
  final String? receiverContact;
  final String? paymentModeId;

  /// COD goods amount to collect for the shipper; null when none.
  final num? codAmount;
  final String? bookingBranchId;

  /// HUB or CUSTOMER (absent = HUB): where a hub booked the parcel.
  final String? bookedAt;

  /// When the hub received a parcel booked at the customer.
  final DateTime? pickupReceivedAt;

  /// Still at the customer: it must come in on a "Pickup to my hub" sheet before any other manifest or DRS.
  bool get awaitingPickup => isAwaitingPickup(bookedAt, pickupReceivedAt);

  factory ShipmentSummary.fromJson(Map<String, dynamic> j) => ShipmentSummary(
    id: j['id'] as String,
    shipmentNumber: j['shipmentNumber'] as String? ?? '',
    trackingNumber: j['trackingNumber'] as String? ?? '',
    status: j['status'] as String? ?? '',
    bookingDate: jTime(j['bookingDate']),
    fromCity: jStr(j['fromCity']),
    toCity: jStr(j['toCity']),
    senderName: jStr(j['senderName']),
    receiverName: jStr(j['receiverName']),
    chargeableWeight: jNum(j['chargeableWeight']),
    netAmount: jNum(j['netAmount']),
    packages: jInt(j['numberOfPackages']),
    createdDate: jTime(j['createdDate']),
    currentLocationId: jStr(j['currentLocationId']),
    nextLocationId: jStr(j['nextLocationId']),
    deliveryBranchId: jStr(j['deliveryBranchId']),
    manifestId: jStr(j['manifestId']),
    flowType: jStr(j['flowType']),
    receiverContact: jStr(j['receiverContact']),
    paymentModeId: jStr(j['paymentModeId']),
    codAmount: jNum(j['codAmount']),
    bookingBranchId: jStr(j['bookingBranchId']),
    bookedAt: jStr(j['bookedAt']),
    pickupReceivedAt: jTime(j['pickupReceivedAt']),
  );
}

/// Booked at the customer and not yet received at the hub.
bool isAwaitingPickup(String? bookedAt, DateTime? pickupReceivedAt) =>
    bookedAt == 'CUSTOMER' && pickupReceivedAt == null;

class ShipmentItem {
  const ShipmentItem({this.name, this.quantity, this.weight, this.length, this.width, this.height, this.declaredValue});

  final String? name;
  final int? quantity;
  final num? weight;
  final num? length;
  final num? width;
  final num? height;
  final num? declaredValue;

  factory ShipmentItem.fromJson(Map<String, dynamic> j) => ShipmentItem(
    name: jStr(j['itemName']),
    quantity: jInt(j['quantity']),
    weight: jNum(j['weight']),
    length: jNum(j['lengthCm']),
    width: jNum(j['widthCm']),
    height: jNum(j['heightCm']),
    declaredValue: jNum(j['declaredValue']),
  );
}

class ShipmentDetail {
  const ShipmentDetail({
    required this.id,
    required this.shipmentNumber,
    required this.trackingNumber,
    required this.status,
    required this.raw,
    this.items = const [],
  });

  final String id;
  final String shipmentNumber;
  final String trackingNumber;
  final String status;
  final List<ShipmentItem> items;

  /// What the app shows: the shipment number (see [shipmentNo]).
  String get number => shipmentNo(shipmentNumber, trackingNumber);

  /// Full `ShipmentResponse`, for fields shown as-is.
  final Map<String, dynamic> raw;

  String? s(String key) => jStr(raw[key]);
  num? n(String key) => jNum(raw[key]);
  DateTime? t(String key) => jTime(raw[key]);

  /// The customer asked for installation at delivery (portal booking): the delivery person records Installed / Not installed.
  bool get installationRequired => raw['installation'] is Map;

  /// INSTALLED, NOT_INSTALLED, or null when not recorded yet (or not booked with installation).
  String? get installationStatus => installationRequired ? jStr((raw['installation'] as Map)['status']) : null;

  String? get bookingBranchId => s('bookingBranchId');
  String? get deliveryBranchId => s('deliveryBranchId');
  String? get currentLocationId => s('currentLocationId');
  String? get paymentModeId => s('paymentModeId');
  String? get serviceTypeId => s('serviceTypeId');

  /// See [ShipmentSummary.awaitingPickup].
  bool get awaitingPickup => isAwaitingPickup(s('bookedAt'), t('pickupReceivedAt'));

  factory ShipmentDetail.fromJson(Map<String, dynamic> j) => ShipmentDetail(
    id: j['id'] as String,
    shipmentNumber: j['shipmentNumber'] as String? ?? '',
    trackingNumber: j['trackingNumber'] as String? ?? '',
    status: j['status'] as String? ?? '',
    items: jList(j['items']).map(ShipmentItem.fromJson).toList(),
    raw: j,
  );
}

/// One row of `/shipments/{id}/history` (append-only status log).
class StatusEvent {
  const StatusEvent({
    required this.status,
    required this.at,
    this.previousStatus,
    this.remarks,
    this.branchId,
    this.manifestId,
    this.step,
    this.title,
  });

  /// UNDELIVERED, REATTEMPT, RTO_STARTED, RTO_MOVING, RTO_RECEIVED or RETURNED; null for an ordinary step.
  final String? step;

  /// The step in words, e.g. "Undelivered (attempt 1)".
  final String? title;

  final String status;
  final DateTime at;
  final String? previousStatus;
  final String? remarks;
  final String? branchId;
  final String? manifestId;

  factory StatusEvent.fromJson(Map<String, dynamic> j) => StatusEvent(
    status: j['status'] as String? ?? '',
    at: jTime(j['changedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
    previousStatus: jStr(j['previousStatus']),
    remarks: jStr(j['remarks']),
    branchId: jStr(j['branchId']),
    manifestId: jStr(j['manifestId']),
    step: jStr(j['step']),
    title: jStr(j['title']),
  );
}

/// A hub exception (hold, misroute, damaged...) raised against the shipment.
class ShipmentExceptionEvent {
  const ShipmentExceptionEvent({
    required this.type,
    required this.status,
    required this.raisedAt,
    this.hubBranchId,
    this.remarks,
    this.resolvedAt,
    this.resolution,
  });

  final String type;
  final String status;
  final DateTime raisedAt;
  final String? hubBranchId;
  final String? remarks;
  final DateTime? resolvedAt;
  final String? resolution;

  factory ShipmentExceptionEvent.fromJson(Map<String, dynamic> j) => ShipmentExceptionEvent(
    type: j['exceptionType'] as String? ?? '',
    status: j['status'] as String? ?? '',
    raisedAt: jTime(j['raisedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
    hubBranchId: jStr(j['hubBranchId']),
    remarks: jStr(j['remarks']),
    resolvedAt: jTime(j['resolvedAt']),
    resolution: jStr(j['resolutionRemarks']),
  );
}

class ChargeLine {
  const ChargeLine(this.label, this.amount);

  final String label;
  final num amount;
}

/// Server charge breakup (preview `chargeBreakup` or a booked shipment's `/charges`).
class Charges {
  const Charges({required this.lines, this.adjustments = const [], this.netAmount});

  /// Charge lines (freight, fuel, handling, ODA, FOV, applicable and extra charges).
  final List<ChargeLine> lines;

  /// GST, discount and round off, shown after the charge lines like on a bill.
  final List<ChargeLine> adjustments;
  final num? netAmount;

  static const _chargeLabels = {
    'freight': 'Freight',
    'fuelCharge': 'Fuel',
    'handlingCharge': 'Handling',
    'odaCharge': 'ODA',
    'insuranceCharge': 'Insurance / FOV',
    'otherCharges': 'Other charges',
    'appointmentDeliveryCharge': 'Appointment delivery',
    'doorDeliveryCharge': 'Door delivery',
    'toPayCharge': 'To-Pay charge',
    'codCharge': 'COD charge',
  };

  static const _adjustmentLabels = {
    'discount': 'Discount',
    'discountAmount': 'Discount',
    'gstAmount': 'GST',
    'roundOff': 'Round off',
  };

  /// Keeps non-zero amounts only, in server order, plus named applicable charges.
  factory Charges.fromJson(Map<String, dynamic> j) {
    final lines = <ChargeLine>[];
    for (final e in _chargeLabels.entries) {
      final v = jNum(j[e.key]);
      if (v != null && v != 0) lines.add(ChargeLine(e.value, v));
      if (e.key == 'insuranceCharge') {
        for (final a in jList(j['applicableChargeLines'])) {
          final amount = jNum(a['amount']);
          if (amount != null && amount != 0) lines.add(ChargeLine(jStr(a['chargeName']) ?? 'Charge', amount));
        }
      }
    }
    final adjustments = <ChargeLine>[];
    for (final e in _adjustmentLabels.entries) {
      final v = jNum(j[e.key]);
      if (v != null && v != 0) adjustments.add(ChargeLine(e.value, e.key.startsWith('discount') ? -v.abs() : v));
    }
    return Charges(lines: lines, adjustments: adjustments, netAmount: jNum(j['netAmount']));
  }
}

class DeliveryRun {
  const DeliveryRun({
    this.drsNumber,
    this.status,
    this.assignedAt,
    this.deliveredAt,
    this.receiverName,
    this.remarks,
    this.deliveryUserId,
    this.deliveryBranchId,
  });

  /// With [assignedAt], identifies the run for `/shipment-movement/drs/detail`.
  final String? deliveryUserId;
  final String? deliveryBranchId;

  final String? drsNumber;
  final String? status;
  final DateTime? assignedAt;
  final DateTime? deliveredAt;
  final String? receiverName;
  final String? remarks;

  factory DeliveryRun.fromJson(Map<String, dynamic> j) => DeliveryRun(
    drsNumber: jStr(j['drsNumber']),
    status: jStr(j['status']),
    assignedAt: jTime(j['assignedAt']),
    deliveredAt: jTime(j['deliveredAt']),
    receiverName: jStr(j['receiverName']),
    remarks: jStr(j['deliveryRemarks']),
    deliveryUserId: jStr(j['deliveryUserId']),
    deliveryBranchId: jStr(j['deliveryBranchId']),
  );
}

/// A file on the shipment: uploaded document (`/shipments/{id}/documents`),
/// the E-Way Bill document or the shipment photo.
class ShipmentFile {
  const ShipmentFile({required this.label, required this.url, this.type, this.remarks, this.addedAt});

  final String label;
  final String url;

  /// Server document type (INVOICE, EWAY_BILL, PACKING_LIST, LR_COPY, POD, ...), or PHOTO.
  final String? type;
  final String? remarks;
  final DateTime? addedAt;

  bool get isImage => RegExp(r'\.(jpe?g|png|webp|gif)$', caseSensitive: false).hasMatch(Uri.tryParse(url)?.path ?? url);

  factory ShipmentFile.fromDocumentJson(Map<String, dynamic> j) {
    final type = jStr(j['documentType']);
    return ShipmentFile(
      label: jStr(j['documentName']) ?? _typeLabel(type),
      url: j['documentUrl'] as String? ?? '',
      type: type,
      remarks: jStr(j['remarks']),
      addedAt: jTime(j['createdDate']),
    );
  }

  static String _typeLabel(String? type) => switch (type) {
    'INVOICE' => 'Invoice',
    'EWAY_BILL' => 'E-Way Bill',
    'PACKING_LIST' => 'Packing list',
    'LR_COPY' => 'LR copy',
    'POD' => 'Proof of delivery',
    _ => 'Document',
  };
}

class PodInfo {
  const PodInfo({
    this.photoUrl,
    this.signatureUrl,
    this.verificationStatus,
    this.entryStatus,
    this.deliveryDate,
    this.remark,
  });

  final String? photoUrl;
  final String? signatureUrl;
  final String? verificationStatus;
  final String? entryStatus;
  final DateTime? deliveryDate;
  final String? remark;

  factory PodInfo.fromJson(Map<String, dynamic> j) => PodInfo(
    photoUrl: jStr(j['photoUrl']),
    signatureUrl: jStr(j['signatureUrl']),
    verificationStatus: jStr(j['verificationStatus']),
    entryStatus: jStr(j['entryStatus']),
    deliveryDate: jTime(j['deliveryDate']),
    remark: jStr(j['remark']),
  );

  /// Proof on the shipment itself (`ShipmentResponse.podPhotoUrl` / `podSignatureUrl` / `deliveredAt`).
  /// Office staff who deliver from the web with a photo store only that, no verification record.
  /// Null when the shipment carries no photo or signature.
  static PodInfo? fromShipment(ShipmentDetail shipment) {
    final photo = shipment.s('podPhotoUrl');
    final signature = shipment.s('podSignatureUrl');
    if (photo == null && signature == null) return null;
    return PodInfo(photoUrl: photo, signatureUrl: signature, deliveryDate: shipment.t('deliveredAt'));
  }

  /// This verification, with what it lacks (photo, signature, date) taken from [shipment].
  /// Null when neither has a photo, a signature or a status to show.
  static PodInfo? merge(PodInfo? verification, ShipmentDetail shipment) {
    final fallback = fromShipment(shipment);
    if (verification == null) return fallback;
    final merged = PodInfo(
      photoUrl: verification.photoUrl ?? fallback?.photoUrl,
      signatureUrl: verification.signatureUrl ?? fallback?.signatureUrl,
      verificationStatus: verification.verificationStatus,
      entryStatus: verification.entryStatus,
      deliveryDate: verification.deliveryDate ?? fallback?.deliveryDate ?? shipment.t('deliveredAt'),
      remark: verification.remark,
    );
    final empty =
        merged.photoUrl == null &&
        merged.signatureUrl == null &&
        merged.verificationStatus == null &&
        merged.entryStatus == null &&
        merged.remark == null;
    return empty ? null : merged;
  }
}

/// Why a delivery attempt failed (courier-service `UndeliveredReason`). [other] needs a note.
enum FailureReason {
  receiverNotAvailable('RECEIVER_NOT_AVAILABLE', 'Receiver not available', needsPhoto: true),
  addressIncorrect('ADDRESS_INCORRECT', 'Address wrong or incomplete', needsPhoto: true),
  refused('REFUSED', 'Receiver refused', needsPhoto: true),
  premisesClosed('PREMISES_CLOSED', 'Premises closed', needsPhoto: true),
  rescheduleRequested('RESCHEDULE_REQUESTED', 'Receiver asked to deliver later'),
  codNotReady('COD_NOT_READY', 'COD amount not ready'),
  customerInstruction('CUSTOMER_INSTRUCTION', "As per the customer's instruction"),
  hold('HOLD', 'On hold'),
  misroute('MISROUTE', 'Misrouted'),
  noService('NO_SERVICE', 'No service'),
  shifted('SHIFTED', 'Receiver shifted', needsPhoto: true),
  other('OTHER', 'Other');

  const FailureReason(this.code, this.label, {this.needsPhoto = false});

  final String code;
  final String label;

  /// Seen at the door: a photo at the address is compulsory (courier-service `UndeliveredReason.needsPhoto`).
  final bool needsPhoto;

  /// The server caps the note at 255 characters.
  static const maxNoteLength = 255;

  static String labelOf(String? code) =>
      values.where((r) => r.code == code).firstOrNull?.label ?? (code ?? 'Unknown reason');
}

/// The shipment's last failed delivery attempt (`ShipmentResponse.undelivered`).
/// The server keeps a count and the latest attempt only, not a list.
class DeliveryAttempt {
  const DeliveryAttempt({
    required this.attempts,
    this.reason,
    this.serverReasonLabel,
    this.note,
    this.attemptedAt,
    this.open = false,
    this.returnDue = false,
  });

  /// Failed attempts so far, this one included.
  final int attempts;
  final String? reason;
  final String? serverReasonLabel;
  final String? note;
  final DateTime? attemptedAt;

  /// Still waiting for someone to send it out again, deliver or return it.
  final bool open;

  /// [returnDueAfter] attempts reached: staff should return it. Nothing returns by itself.
  final bool returnDue;

  /// Mirrors courier-service `Shipment.RETURN_DUE_AFTER_ATTEMPTS`.
  static const returnDueAfter = 3;

  String get reasonLabel => serverReasonLabel ?? FailureReason.labelOf(reason);

  factory DeliveryAttempt.fromJson(Map<String, dynamic> j) => DeliveryAttempt(
    attempts: jInt(j['attempts']) ?? 0,
    reason: jStr(j['reason']),
    serverReasonLabel: jStr(j['reasonLabel']),
    note: jStr(j['note']),
    attemptedAt: jTime(j['at']),
    open: j['open'] == true,
    returnDue: j['returnDue'] == true,
  );

  /// What the shipment's status reads as now when a delivery failed or it is going back to the sender: the
  /// [statusStyle] code and the words. Null when the status itself is right.
  static ({String code, String label})? currentOf(ShipmentDetail s) {
    if (s.raw['rto'] is Map && !const {'RETURNED', 'DELIVERED', 'CANCELLED'}.contains(s.status)) {
      return (code: 'RTO', label: 'Returning to sender (RTO)');
    }
    final a = ofShipment(s);
    if (a == null || !a.open || s.status != 'IN_SCAN') return null;
    return (code: 'NOT_DELIVERED', label: 'Undelivered (attempt ${a.attempts})');
  }

  /// Null when the shipment has never failed a delivery.
  static DeliveryAttempt? ofShipment(ShipmentDetail s) {
    final u = s.raw['undelivered'];
    if (u is! Map) return null;
    final a = DeliveryAttempt.fromJson(jMap(u));
    return a.attempts > 0 ? a : null;
  }
}
