import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../auth/application/auth_controller.dart';

class ItemDraft {
  const ItemDraft({
    this.name = 'Package',
    this.quantity = 1,
    this.weight,
    this.length,
    this.width,
    this.height,
    this.declaredValue,
  });

  final String name;
  final int quantity;

  /// Total actual weight of this row in kg (all pieces), as the server reads it.
  final num? weight;
  final num? length;
  final num? width;
  final num? height;
  final num? declaredValue;

  bool get hasDimensions => length != null && width != null && height != null;

  Map<String, dynamic> toJson() => {
    'itemName': name.trim().isEmpty ? 'Package' : name.trim(),
    'quantity': quantity,
    'weight': weight,
    'lengthCm': length,
    'widthCm': width,
    'heightCm': height,
    'declaredValue': declaredValue,
    'fragile': false,
    'dangerousGoods': false,
  };
}

/// Everything typed into the booking form. Kept in a provider so leaving the
/// screen does not lose it; cleared after a successful booking.
class BookingDraft {
  const BookingDraft({
    this.pickupId,
    this.pickupNo,
    this.businessCustomerId,
    this.businessCustomerName,
    this.manualShipmentNumber = '',
    this.senderName = '',
    this.senderContact = '',
    this.senderAddress = '',
    this.receiverName = '',
    this.receiverContact = '',
    this.receiverAddress = '',
    this.pickupPincode = '',
    this.deliveryPincode = '',
    this.destinationAreaId,
    this.destinationAreaLabel,
    this.deliveryType = 'DOOR',
    this.items = const [ItemDraft()],
    this.numberOfPackages,
    this.invoiceValue,
    this.ewayInvoiceNumber = '',
    this.ewayInvoiceDate,
    this.ewayConsignorGstin = '',
    this.ewayConsigneeGstin = '',
    this.serviceTypeId,
    this.packageTypeId,
    this.paymentModeId,
    this.codAmount,
    this.remarks = '',
    this.otherCharges,
    this.doorDeliveryCharge,
    this.odaChargeOverride,
    this.appointmentDelivery = false,
    this.appointmentDate,
    this.appointmentTimeSlot = '',
    this.appointmentDeliveryCharge,
    this.insuranceApplicable = false,
    this.bookedVia,
    this.bookedAt = 'HUB',
  });

  /// HUB, or CUSTOMER when a hub books a parcel still at the customer's premises (hub bookings only).
  final String bookedAt;

  /// Set when booking a vendor's collected pickup: the new shipment is linked back to it.
  final String? pickupId;
  final String? pickupNo;
  final String? businessCustomerId;
  final String? businessCustomerName;

  /// Typed shipment number (web: "Shipment No. (optional)"); blank = server auto-generates.
  final String manualShipmentNumber;
  final String senderName;
  final String senderContact;
  final String senderAddress;
  final String receiverName;
  final String receiverContact;
  final String receiverAddress;
  final String pickupPincode;
  final String deliveryPincode;
  final String? destinationAreaId;
  final String? destinationAreaLabel;
  final String deliveryType;
  final List<ItemDraft> items;

  /// Box / carton count; defaults to the item quantity total.
  final int? numberOfPackages;
  final num? invoiceValue;
  final String ewayInvoiceNumber;
  final DateTime? ewayInvoiceDate;
  final String ewayConsignorGstin;
  final String ewayConsigneeGstin;
  final String? serviceTypeId;

  /// Package Type master row (Document / Non-Document). The server prices from the cash or business customer's rate
  /// card only when it knows the package type; without it, it falls back to District Level Freight.
  final String? packageTypeId;
  final String? paymentModeId;

  /// What the rider collects from the receiver on a COD payment mode; the server ignores it on any other.
  final num? codAmount;
  final String remarks;

  // Extra charges typed on the Charges step, as on the web booking form. The
  // server validates and prices them (e.g. other charges below a business
  // customer's zone charges are refused).
  final num? otherCharges;

  /// Door delivery only.
  final num? doorDeliveryCharge;

  /// Replaces the ODA charge District Level Freight finds; null = server's.
  final num? odaChargeOverride;
  final bool appointmentDelivery;
  final DateTime? appointmentDate;
  final String appointmentTimeSlot;
  final num? appointmentDeliveryCharge;

  /// Insurance / FOV: the server adds 2% of the invoice value.
  final bool insuranceApplicable;

  /// The booking screen it came from, when not the normal one (Quick booking sends QUICK, as the web does).
  final String? bookedVia;

  bool get hasExtraCharges =>
      (otherCharges ?? 0) > 0 ||
      odaChargeOverride != null ||
      (deliveryType == 'DOOR' && (doorDeliveryCharge ?? 0) > 0) ||
      appointmentDelivery ||
      insuranceApplicable;

  int get totalQuantity => items.fold(0, (s, i) => s + i.quantity);

  /// Two or more package rows: the package count and invoice value are worked out
  /// from the rows (total quantity, sum of declared values) and not typed.
  bool get multiPackage => items.length > 1;
  int get packageCount => multiPackage ? totalQuantity : (numberOfPackages ?? totalQuantity);
  num get totalActualWeight => items.fold<num>(0, (s, i) => s + (i.weight ?? 0));
  num? get declaredValue {
    final values = items.map((i) => i.declaredValue).nonNulls;
    return values.isEmpty ? null : values.fold<num>(0, (s, v) => s + v);
  }

  num? get invoiceAmount => multiPackage ? declaredValue : invoiceValue;

  bool ewayBillNeeded(num? threshold) => threshold != null && (invoiceAmount ?? 0) >= threshold;

  /// Chargeable weight for the fallback rate estimate on servers without
  /// `POST /shipments/preview`: per item L×W×H/5000 × quantity, max(actual,
  /// volumetric), 3 dp. No company minimum: the server stopped billing it.
  num get estimateChargeableWeight {
    double r3(double v) => (v * 1000).roundToDouble() / 1000;
    final actual = r3(totalActualWeight.toDouble());
    var volumetric = 0.0;
    for (final i in items) {
      if (i.hasDimensions) volumetric += r3(i.length! * i.width! * i.height! / 5000) * i.quantity;
    }
    volumetric = r3(volumetric);
    return actual > volumetric ? actual : volumetric;
  }

  Map<String, dynamic> toCreateRequest(String branchId) {
    String? t(String s) => s.trim().isEmpty ? null : s.trim();
    return {
      'bookingBranchId': branchId,
      'manualShipmentNumber': t(manualShipmentNumber),
      'pickupPincode': pickupPincode.trim(),
      'deliveryPincode': deliveryPincode.trim(),
      'destinationAreaId': destinationAreaId,
      'senderName': senderName.trim(),
      'senderContact': senderContact.trim(),
      'senderAddress': senderAddress.trim(),
      'receiverName': receiverName.trim(),
      'receiverContact': receiverContact.trim(),
      'receiverAddress': receiverAddress.trim(),
      'serviceTypeId': serviceTypeId,
      'packageTypeId': packageTypeId,
      'paymentModeId': paymentModeId,
      'codAmount': codAmount,
      'deliveryType': deliveryType,
      'numberOfPackages': packageCount,
      'declaredValue': declaredValue,
      'invoiceValue': invoiceAmount,
      'items': items.map((i) => i.toJson()).toList(),
      'businessCustomerId': businessCustomerId,
      'remarks': t(remarks),
      'otherCharges': otherCharges,
      'odaCharge': odaChargeOverride,
      'doorDeliveryCharge': deliveryType == 'DOOR' ? doorDeliveryCharge : null,
      'appointmentDelivery': appointmentDelivery,
      'appointmentDate': appointmentDelivery && appointmentDate != null ? Fmt.apiDate(appointmentDate!) : null,
      'appointmentTimeSlot': appointmentDelivery ? t(appointmentTimeSlot) : null,
      'appointmentDeliveryCharge': appointmentDelivery ? appointmentDeliveryCharge : null,
      'insuranceApplicable': insuranceApplicable,
      'bookedVia': ?bookedVia,
      'bookedAt': bookedAt,
      if (t(ewayInvoiceNumber) != null)
        'ewayBill': {
          'invoiceNumber': ewayInvoiceNumber.trim(),
          'invoiceDate': Fmt.apiDate(ewayInvoiceDate ?? DateTime.now()),
          'documentType': 'INVOICE',
          'consignorGstin': t(ewayConsignorGstin),
          'consigneeGstin': t(ewayConsigneeGstin),
        },
    };
  }

  BookingDraft copyWith({
    Object? pickupId = _keep,
    Object? pickupNo = _keep,
    Object? businessCustomerId = _keep,
    Object? businessCustomerName = _keep,
    String? manualShipmentNumber,
    String? senderName,
    String? senderContact,
    String? senderAddress,
    String? receiverName,
    String? receiverContact,
    String? receiverAddress,
    String? pickupPincode,
    String? deliveryPincode,
    Object? destinationAreaId = _keep,
    Object? destinationAreaLabel = _keep,
    String? deliveryType,
    List<ItemDraft>? items,
    Object? numberOfPackages = _keep,
    Object? invoiceValue = _keep,
    String? ewayInvoiceNumber,
    Object? ewayInvoiceDate = _keep,
    String? ewayConsignorGstin,
    String? ewayConsigneeGstin,
    Object? serviceTypeId = _keep,
    Object? packageTypeId = _keep,
    Object? paymentModeId = _keep,
    Object? codAmount = _keep,
    String? remarks,
    Object? otherCharges = _keep,
    Object? doorDeliveryCharge = _keep,
    Object? odaChargeOverride = _keep,
    bool? appointmentDelivery,
    Object? appointmentDate = _keep,
    String? appointmentTimeSlot,
    Object? appointmentDeliveryCharge = _keep,
    bool? insuranceApplicable,
    String? bookedAt,
  }) => BookingDraft(
    pickupId: pickupId == _keep ? this.pickupId : pickupId as String?,
    pickupNo: pickupNo == _keep ? this.pickupNo : pickupNo as String?,
    businessCustomerId: businessCustomerId == _keep ? this.businessCustomerId : businessCustomerId as String?,
    businessCustomerName: businessCustomerName == _keep ? this.businessCustomerName : businessCustomerName as String?,
    manualShipmentNumber: manualShipmentNumber ?? this.manualShipmentNumber,
    senderName: senderName ?? this.senderName,
    senderContact: senderContact ?? this.senderContact,
    senderAddress: senderAddress ?? this.senderAddress,
    receiverName: receiverName ?? this.receiverName,
    receiverContact: receiverContact ?? this.receiverContact,
    receiverAddress: receiverAddress ?? this.receiverAddress,
    pickupPincode: pickupPincode ?? this.pickupPincode,
    deliveryPincode: deliveryPincode ?? this.deliveryPincode,
    destinationAreaId: destinationAreaId == _keep ? this.destinationAreaId : destinationAreaId as String?,
    destinationAreaLabel: destinationAreaLabel == _keep ? this.destinationAreaLabel : destinationAreaLabel as String?,
    deliveryType: deliveryType ?? this.deliveryType,
    items: items ?? this.items,
    numberOfPackages: numberOfPackages == _keep ? this.numberOfPackages : numberOfPackages as int?,
    invoiceValue: invoiceValue == _keep ? this.invoiceValue : invoiceValue as num?,
    ewayInvoiceNumber: ewayInvoiceNumber ?? this.ewayInvoiceNumber,
    ewayInvoiceDate: ewayInvoiceDate == _keep ? this.ewayInvoiceDate : ewayInvoiceDate as DateTime?,
    ewayConsignorGstin: ewayConsignorGstin ?? this.ewayConsignorGstin,
    ewayConsigneeGstin: ewayConsigneeGstin ?? this.ewayConsigneeGstin,
    serviceTypeId: serviceTypeId == _keep ? this.serviceTypeId : serviceTypeId as String?,
    packageTypeId: packageTypeId == _keep ? this.packageTypeId : packageTypeId as String?,
    paymentModeId: paymentModeId == _keep ? this.paymentModeId : paymentModeId as String?,
    codAmount: codAmount == _keep ? this.codAmount : codAmount as num?,
    remarks: remarks ?? this.remarks,
    otherCharges: otherCharges == _keep ? this.otherCharges : otherCharges as num?,
    doorDeliveryCharge: doorDeliveryCharge == _keep ? this.doorDeliveryCharge : doorDeliveryCharge as num?,
    odaChargeOverride: odaChargeOverride == _keep ? this.odaChargeOverride : odaChargeOverride as num?,
    appointmentDelivery: appointmentDelivery ?? this.appointmentDelivery,
    appointmentDate: appointmentDate == _keep ? this.appointmentDate : appointmentDate as DateTime?,
    appointmentTimeSlot: appointmentTimeSlot ?? this.appointmentTimeSlot,
    appointmentDeliveryCharge: appointmentDeliveryCharge == _keep
        ? this.appointmentDeliveryCharge
        : appointmentDeliveryCharge as num?,
    insuranceApplicable: insuranceApplicable ?? this.insuranceApplicable,
    bookedAt: bookedAt ?? this.bookedAt,
  );

  static const _keep = Object();
}

final bookingDraftProvider = NotifierProvider<BookingDraftController, BookingDraft>(BookingDraftController.new);

class BookingDraftController extends Notifier<BookingDraft> {
  @override
  BookingDraft build() {
    // A different user signing in starts with an empty form.
    ref.watch(sessionProvider.select((s) => s?.userId));
    renewRequestKey();
    return const BookingDraft();
  }

  void update(BookingDraft Function(BookingDraft d) change) => state = change(state);

  /// Sent with the booking and kept until the form is cleared, so a booking sent again after its
  /// answer was lost is not booked twice.
  String get requestKey => _requestKey ??= _newKey();
  String? _requestKey;

  /// The next booking is a new one, even with the same details.
  void renewRequestKey() => _requestKey = null;

  void reset() {
    renewRequestKey();
    state = const BookingDraft();
  }

  static String _newKey() => newRequestKey();
}

/// A fresh Idempotency-Key for one booking.
String newRequestKey() {
  final random = Random.secure();
  return List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join();
}
