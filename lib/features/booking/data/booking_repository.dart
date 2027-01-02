import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/api_response.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../application/booking_draft.dart';

class CustomerHit {
  const CustomerHit({required this.id, required this.code, required this.name, this.mobile, this.type});

  final String id;
  final String code;
  final String name;
  final String? mobile;
  final String? type;

  factory CustomerHit.fromJson(Map<String, dynamic> j) => CustomerHit(
    id: j['id'] as String,
    code: j['customerCode'] as String? ?? '',
    name: j['displayName'] as String? ?? '',
    mobile: jStr(j['mobile']),
    type: jStr(j['customerType']),
  );
}

/// A business customer's details used to prefill the sender.
class CustomerDetail {
  const CustomerDetail({
    required this.id,
    required this.name,
    this.mobile,
    this.defaultPaymentMode,
    this.pickupAddresses = const [],
    this.billingAddress,
    this.fromAddress,
  });

  final String id;
  final String name;
  final String? mobile;
  final String? defaultPaymentMode;
  final List<String> pickupAddresses;
  final String? billingAddress;

  /// Where this customer's shipments start, when that is not the billing address.
  final String? fromAddress;

  /// The sender address when there is no pickup address.
  String? get bookingAddress => fromAddress ?? billingAddress;

  factory CustomerDetail.fromJson(Map<String, dynamic> j) {
    String line(Map<String, dynamic> a) =>
        [a['addressLine1'], a['addressLine2'], a['landmark']].whereType<String>().where((s) => s.isNotEmpty).join(', ');
    final addresses =
        jList(j['addresses'])
            .where((a) => a['status'] == 'ACTIVE' && (a['addressUsage'] == null || a['addressUsage'] != 'DELIVERY'))
            .toList()
          ..sort((a, b) => (b['isDefaultPickup'] == true ? 1 : 0) - (a['isDefaultPickup'] == true ? 1 : 0));
    final billing = [
      j['billingAddressLine1'],
      j['billingAddressLine2'],
      j['billingCity'],
      j['billingState'],
      j['billingPincode'],
    ].whereType<String>().where((s) => s.isNotEmpty).join(', ');
    return CustomerDetail(
      id: j['id'] as String,
      name: j['displayName'] as String? ?? '',
      mobile: jStr(j['mobile']),
      defaultPaymentMode: jStr(j['defaultPaymentMode']),
      pickupAddresses: addresses.map(line).where((s) => s.isNotEmpty).toList(),
      fromAddress: jStr(j['fromAddress']),
      billingAddress: billing.isEmpty ? null : billing,
    );
  }
}

/// `POST /shipments/preview`: priced by the same code as booking, nothing saved.
/// Shown as sent; the app adds nothing up itself.
class BookingPreview {
  const BookingPreview({
    required this.charges,
    this.actualWeight,
    this.volumetricWeight,
    this.chargeableWeight,
    this.destinationCity,
    this.slab,
    this.ratePerKg,
    this.ewayBillRequired = false,
    this.walletSufficient,
    this.walletAvailable,
    this.exact = true,
  });

  final Charges charges;

  /// False when the server has no `POST /shipments/preview` yet and the app
  /// fell back to the separate freight and pricing previews: lines are an
  /// estimate and there is no net amount until booking.
  final bool exact;
  final num? actualWeight;
  final num? volumetricWeight;
  final num? chargeableWeight;
  final String? destinationCity;
  final String? slab;
  final num? ratePerKg;

  /// An E-Way Bill must be entered before booking.
  final bool ewayBillRequired;

  /// Null unless the payment mode collects at booking.
  final bool? walletSufficient;
  final num? walletAvailable;

  factory BookingPreview.fromJson(Map<String, dynamic> j) => BookingPreview(
    charges: Charges.fromJson(jMap(j['charges'])),
    actualWeight: jNum(j['actualWeight']),
    volumetricWeight: jNum(j['volumetricWeight']),
    chargeableWeight: jNum(j['chargeableWeight']),
    destinationCity: jStr(j['destinationCityName']),
    slab: jStr(j['weightSlabLabel']),
    ratePerKg: jNum(j['ratePerKg']),
    ewayBillRequired: j['ewayBillRequired'] == true,
    walletSufficient: j['walletSufficient'] as bool?,
    walletAvailable: jNum(j['walletAvailable']),
  );
}

/// Booking body for `POST /shipments/preview`. Charges are shown before the
/// sender and receiver are entered; the server validates those fields but never
/// prices on them, so the preview sends fixed placeholders. The real booking
/// (`create`) always sends the real, validated details.
Map<String, dynamic> previewBody(BookingDraft draft, String branchId) => {
  ...draft.toCreateRequest(branchId),
  'senderName': 'Preview',
  'senderContact': '0000000000',
  'senderAddress': 'Preview',
  'receiverName': 'Preview',
  'receiverContact': '0000000000',
  'receiverAddress': 'Preview',
  'remarks': null,
};

final bookingRepositoryProvider = Provider<BookingRepository>((ref) => BookingRepository(ref.watch(apiClientProvider)));

/// `GET /serviceability/check`: can this destination pincode and area be booked (web booking, step 1).
class ServiceabilityCheck {
  const ServiceabilityCheck({required this.serviceable, this.message, this.cityName});

  final bool serviceable;
  final String? message;
  final String? cityName;

  factory ServiceabilityCheck.fromJson(Map<String, dynamic> j) => ServiceabilityCheck(
    serviceable: j['serviceable'] != false,
    message: jStr(j['message']),
    cityName: jStr(j['cityName']),
  );
}

/// One mode of dispatch (service type) priced for the destination, as the web booking lists them.
class ModeRate {
  const ModeRate({required this.serviceTypeId, required this.name, required this.freight, this.days});

  final String serviceTypeId;
  final String name;
  final num freight;

  /// Time to deliver, from the server's TAT hours.
  final int? days;
}

/// District Level Freight body for [draft] priced as [serviceTypeId]: what booking charges as freight.
Map<String, dynamic> freightBody(BookingDraft draft, String branchId, String? serviceTypeId) => {
  'bookingBranchId': branchId,
  'destinationPincode': draft.deliveryPincode,
  'destinationAreaId': draft.destinationAreaId,
  'chargeableWeight': draft.estimateChargeableWeight,
  'businessCustomerId': draft.businessCustomerId,
  'declaredValue': draft.declaredValue,
  // The rate card is chosen by service and package type, from the sender's pincode.
  'serviceTypeId': serviceTypeId,
  'packageTypeId': draft.packageTypeId,
  'numberOfPackages': draft.packageCount,
  'originPincode': draft.pickupPincode.trim().isEmpty ? null : draft.pickupPincode.trim(),
};

class BookingRepository {
  BookingRepository(this._api);

  final ApiClient _api;

  Future<List<CustomerHit>> searchCustomers(String query, {bool businessOnly = false}) => _api.get(
    '/api/v1/customers',
    query: {
      'search': query,
      'status': 'ACTIVE',
      if (businessOnly) 'customerType': 'BUSINESS',
      'size': 8,
      'sort': 'customerCode,asc',
    },
    parse: (d) => PageResponse.fromJson(jMap(d), CustomerHit.fromJson).content,
  );

  Future<CustomerDetail> customer(String id) =>
      _api.get('/api/v1/customers/$id', parse: (d) => CustomerDetail.fromJson(jMap(d)));

  /// Read-only on the server (saves nothing), so safe to repeat.
  ///
  /// A server without `POST /shipments/preview` answers
  /// 405 or 404; then the app falls back to the freight and pricing previews it
  /// used before, shown as an estimate.
  Future<BookingPreview> preview(BookingDraft draft, {required String branchId}) async {
    try {
      return await _api.post(
        '/api/v1/shipments/preview',
        body: previewBody(draft, branchId),
        parse: (d) => BookingPreview.fromJson(jMap(d)),
      );
    } on ApiException catch (e) {
      if (e.statusCode != 404 && e.statusCode != 405) rethrow;
      return _estimate(draft, branchId: branchId);
    }
  }

  Future<BookingPreview> _estimate(BookingDraft draft, {required String branchId}) async {
    final weight = draft.estimateChargeableWeight;
    final results = await Future.wait([
      _api.post(
        '/api/v1/district-level-freight/calculate',
        body: freightBody(draft, branchId, draft.serviceTypeId),
        parse: jMap,
      ),
      _api.post(
        '/api/v1/pricing/calculate',
        body: {
          'bookingBranchId': branchId,
          'pickupPincode': draft.pickupPincode,
          'deliveryPincode': draft.deliveryPincode,
          'serviceTypeId': draft.serviceTypeId,
          'paymentModeId': draft.paymentModeId,
          'actualWeight': weight,
          'totalActualWeight': draft.totalActualWeight,
          'declaredValue': draft.declaredValue,
          'numberOfPackages': draft.packageCount,
        },
        parse: jMap,
      ),
    ]);
    final freight = results[0];
    final pricing = results[1];
    final engine = Charges.fromJson(jMap(pricing['chargeBreakup']));
    final oda = freight['odaApplicable'] == true ? jNum(freight['odaCharge']) : null;
    final extra = jNum(freight['customerExtraCharges']);
    return BookingPreview(
      exact: false,
      chargeableWeight: jNum(pricing['chargeableWeight']) ?? weight,
      destinationCity: jStr(freight['destinationCityName']),
      slab: jStr(freight['weightSlabLabel']) ?? jStr(freight['customerZoneName']),
      ratePerKg: jNum(freight['ratePerKg']),
      // Freight and ODA from District Level Freight (what booking charges), the
      // rest from the Pricing Engine. No total: the server adds it up on booking.
      charges: Charges(
        lines: [
          if (jNum(freight['totalFreight']) case final f?) ChargeLine('Freight', f),
          if (oda != null && oda != 0) ChargeLine('ODA', oda),
          if (extra != null && extra > 0) ChargeLine('Customer charges', extra),
          for (final l in engine.lines.where((l) => l.label != 'Freight' && l.label != 'ODA')) l,
        ],
        adjustments: engine.adjustments,
      ),
    );
  }

  Future<ServiceabilityCheck> serviceability({required String pincode, required String areaId, String? branchId}) =>
      _api.get(
        '/api/v1/serviceability/check',
        query: {'pincode': pincode, 'areaId': areaId, 'branchId': ?branchId},
        parse: (d) => ServiceabilityCheck.fromJson(jMap(d)),
      );

  /// Every service type priced for the destination, as the web lists the modes of dispatch: only those with charges
  /// set up (a refused one is left out), cheapest first. Fails only when no mode could be asked at all (offline).
  Future<List<ModeRate>> modeRates(
    BookingDraft draft, {
    required String branchId,
    required List<Option> services,
  }) async {
    Object? offline;
    final rates = await Future.wait([
      for (final svc in services)
        _api
            .post('/api/v1/district-level-freight/calculate', body: freightBody(draft, branchId, svc.id), parse: jMap)
            .then<ModeRate?>((r) {
              final freight = jNum(r['totalFreight']);
              if (freight == null || freight <= 0) return null;
              final hours = jNum(r['tatHours']);
              return ModeRate(
                serviceTypeId: svc.id,
                name: svc.name,
                freight: freight,
                days: hours == null || hours <= 0 ? null : (hours / 24).ceil(),
              );
            })
            .catchError((Object e) {
              if (e is ApiException && (e.kind == ApiErrorKind.network || e.kind == ApiErrorKind.timeout)) offline = e;
              return null;
            }),
    ]);
    final priced = rates.whereType<ModeRate>().toList()..sort((a, b) => a.freight.compareTo(b.freight));
    if (priced.isEmpty && offline != null) throw offline!;
    return priced;
  }

  /// A repeat with the same [requestKey] returns the first shipment. Servers before V235 ignore the
  /// key and book again, so still check the outcome of a lost call before repeating it.
  Future<ShipmentDetail> create(BookingDraft draft, {required String branchId, required String requestKey}) =>
      _api.post(
        '/api/v1/shipments',
        body: draft.toCreateRequest(branchId),
        options: Options(headers: {'Idempotency-Key': requestKey}),
        parse: (d) => ShipmentDetail.fromJson(jMap(d)),
      );
}
