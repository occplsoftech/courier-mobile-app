import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../shipments/data/shipment_models.dart';
import 'delivery_collection.dart';
import 'pod_capture.dart';

/// Server POD verification (`PodVerificationResponse`). Every upload by a
/// branch starts PENDING (company review); PASS = approved, FAIL = rejected.
class PodVerification {
  const PodVerification({
    required this.id,
    required this.status,
    this.score,
    this.reasons = const [],
    this.photoUrl,
    this.signatureUrl,
    this.verifiedAt,
    this.reviewRemarks,
    this.capturedAt,
  });

  final String id;
  final String status;
  final int? score;
  final List<String> reasons;
  final String? photoUrl;
  final String? signatureUrl;
  final DateTime? verifiedAt;
  final String? reviewRemarks;

  /// When the photo was taken in the app (device time); null for a POD uploaded any other way (e.g. from the web).
  final DateTime? capturedAt;

  /// A rejected POD must be uploaded again before the delivery can be closed.
  bool get usable => status == 'PENDING' || status == 'PASS';

  /// Whether this POD lets the caller close the delivery: a delivery person also needs it taken in the app.
  bool readyFor({required bool deliveryPerson}) => usable && (!deliveryPerson || capturedAt != null);

  factory PodVerification.fromJson(Map<String, dynamic> j) => PodVerification(
    id: j['id'] as String,
    status: j['verificationStatus'] as String? ?? '',
    score: jInt(j['verificationScore']),
    reasons: (j['verificationReasons'] as List?)?.whereType<String>().toList() ?? const [],
    photoUrl: jStr(j['photoUrl']),
    signatureUrl: jStr(j['signatureUrl']),
    verifiedAt: jTime(j['verifiedAt']),
    reviewRemarks: jStr(j['reviewRemarks']),
    capturedAt: jTime(j['capturedAt']),
  );
}

/// An optional proof photo of a delivery attempt (`ProofPhotoResponse`). Never the POD photo.
class ProofPhoto {
  const ProofPhoto({
    required this.id,
    required this.url,
    required this.capturedAt,
    this.lat,
    this.lng,
    this.accuracyM,
    required this.locationAvailable,
    this.currentAttempt = false,
  });

  final String id;
  final String url;
  final DateTime capturedAt;
  final double? lat;
  final double? lng;
  final int? accuracyM;
  final bool locationAvailable;

  /// Taken during the current delivery attempt (counts towards the limit of 5).
  final bool currentAttempt;

  factory ProofPhoto.fromJson(Map<String, dynamic> j) => ProofPhoto(
    id: j['id'] as String,
    url: j['url'] as String? ?? '',
    capturedAt: jTime(j['capturedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    lat: jNum(j['latitude'])?.toDouble(),
    lng: jNum(j['longitude'])?.toDouble(),
    accuracyM: jInt(j['accuracyM']),
    locationAvailable: j['locationAvailable'] == true,
    currentAttempt: j['currentAttempt'] == true,
  );
}

List<ProofPhoto> _proofList(Object? d) => d is List ? [for (final e in d) ProofPhoto.fromJson(jMap(e))] : const [];

/// A POD or proof file office staff attached to the shipment, from the web or here (`PodAttachmentResponse`).
class PodFile {
  const PodFile({required this.id, required this.url, this.pdf = false, this.uploadedBy});

  final String id;
  final String url;
  final bool pdf;
  final String? uploadedBy;

  factory PodFile.fromJson(Map<String, dynamic> j) => PodFile(
    id: j['id'] as String,
    url: j['url'] as String? ?? '',
    pdf: j['pdf'] == true,
    uploadedBy: jStr(j['uploadedBy']),
  );
}

List<PodFile> _podFileList(Object? d) => jList(d).map(PodFile.fromJson).toList();

/// The multipart fields every capture carries (POD photo and proof photos).
Map<String, Object> _captureFields(PodCapture capture) => {
  // Whole milliseconds, UTC: the server de-duplicates a re-sent capture on this exact value.
  'capturedAt': DateTime.fromMillisecondsSinceEpoch(
    capture.capturedAt.millisecondsSinceEpoch,
    isUtc: true,
  ).toIso8601String(),
  'locationAvailable': capture.fix != null,
  if (capture.fix != null) ...{
    'latitude': capture.fix!.lat,
    'longitude': capture.fix!.lng,
    'accuracyM': capture.fix!.accuracyM,
  },
};

final podRepositoryProvider = Provider<PodRepository>((ref) => PodRepository(ref.watch(apiClientProvider)));

/// The POD files attached to a shipment, for its page. A failed call is an empty list: it only hides the card.
final podFilesProvider = FutureProvider.autoDispose.family<List<PodFile>, String>((ref, shipmentId) async {
  try {
    return await ref.watch(podRepositoryProvider).podFiles(shipmentId);
  } on ApiException {
    return const [];
  }
});

/// Online payments received for shipments not delivered yet. A failed call is an empty list: it only hides a tile.
final paidNotDeliveredProvider = FutureProvider.autoDispose<List<PaidNotDelivered>>((ref) async {
  try {
    return await ref.watch(podRepositoryProvider).paidNotDelivered();
  } catch (_) {
    return const [];
  }
});

/// A shipment's collection, for the "paid online, not delivered" banner. Null when it cannot be read.
final shipmentCollectionProvider = FutureProvider.autoDispose.family<DeliveryCollection?, String>((
  ref,
  shipmentId,
) async {
  try {
    return await ref.watch(podRepositoryProvider).collection(shipmentId);
  } catch (_) {
    return null;
  }
});

/// The statuses before OUT_FOR_DELIVERY from which office staff may deliver a parcel themselves.
const takeableForDelivery = {'BOOKED', 'READY_FOR_MANIFEST', 'MANIFEST_CREATED', 'DISPATCHED', 'IN_SCAN'};

class PodRepository {
  PodRepository(this._api);

  final ApiClient _api;

  /// Latest POD on file for the shipment, or null when none was uploaded.
  Future<PodVerification?> latest(String shipmentId) async {
    try {
      return await _api.get(
        '/api/v1/shipments/$shipmentId/pod/verification',
        parse: (d) => d == null ? null : PodVerification.fromJson(jMap(d)),
      );
    } on ApiException catch (e) {
      if (e.kind == ApiErrorKind.notFound) return null;
      rethrow;
    }
  }

  /// Uploads photo (+ optional signature). Creates a new POD record on the
  /// server each call, so callers check [latest] first after any lost answer.
  Future<PodVerification> upload({
    required ShipmentDetail shipment,
    required Uint8List photo,
    Uint8List? signature,
    required String receiverName,
    String? qrScanValue,
    PodCapture? capture,
    void Function(double progress)? onProgress,
  }) {
    final form = FormData.fromMap({
      'photo': MultipartFile.fromBytes(
        photo,
        filename: 'pod-${shipment.trackingNumber}.jpg',
        contentType: DioMediaType('image', 'jpeg'),
      ),
      if (signature != null)
        'signature': MultipartFile.fromBytes(
          signature,
          filename: 'signature-${shipment.trackingNumber}.png',
          contentType: DioMediaType('image', 'png'),
        ),
      'receiverName': receiverName,
      'awbNumber': shipment.trackingNumber,
      'shipmentNumber': shipment.shipmentNumber,
      'deliveryDateTime': DateTime.now().toUtc().toIso8601String(),
      'qrScanValue': ?qrScanValue,
      if (capture != null) ..._captureFields(capture),
    });
    return _api.post(
      '/api/v1/shipments/${shipment.id}/pod/verify',
      body: form,
      onSendProgress: onProgress == null ? null : (sent, total) => total > 0 ? onProgress(sent / total) : null,
      parse: (d) => PodVerification.fromJson(jMap(d)),
    );
  }

  /// Uploads one proof photo (up to 5 per delivery attempt). Answers this attempt's photos, oldest first. A
  /// gallery pick has no fix: it carries the pick time and `locationAvailable=false`.
  Future<List<ProofPhoto>> addProofPhoto({
    required String shipmentId,
    required Uint8List jpeg,
    required PodCapture capture,
  }) {
    final form = FormData.fromMap({
      'photo': MultipartFile.fromBytes(jpeg, filename: 'proof.jpg', contentType: DioMediaType('image', 'jpeg')),
      ..._captureFields(capture),
    });
    return _api.post('/api/v1/shipments/$shipmentId/pod/proof-photos', body: form, parse: _proofList);
  }

  /// Every proof photo of the shipment (all attempts), newest first.
  Future<List<ProofPhoto>> proofPhotos(String shipmentId) =>
      _api.get('/api/v1/shipments/$shipmentId/pod/proof-photos', parse: _proofList);

  /// The POD and proof files office staff attached, newest first.
  Future<List<PodFile>> podFiles(String shipmentId) =>
      _api.get('/api/v1/shipment-movement/$shipmentId/pod-files', parse: _podFileList);

  /// Attaches one POD photo (office staff only; up to 20 per shipment, at any status) and answers every attached file.
  /// It changes neither the status nor the delivery photo. Not idempotent: check [podFiles] after a lost answer.
  Future<List<PodFile>> addPodFile({required String shipmentId, required Uint8List jpeg}) => _api.post(
    '/api/v1/shipment-movement/$shipmentId/pod-files',
    body: FormData.fromMap({
      'type': 'POD',
      'files': MultipartFile.fromBytes(jpeg, filename: 'pod.jpg', contentType: DioMediaType('image', 'jpeg')),
    }),
    parse: _podFileList,
  );

  /// Office staff: takes a parcel out for delivery at their own branch from any [takeableForDelivery] status, so it can
  /// be delivered here the normal way. Safe to repeat: one already out for delivery is left as it is.
  Future<void> takeForDelivery(String shipmentId) =>
      _api.post('/api/v1/shipment-movement/$shipmentId/take-for-delivery', parse: (_) {});

  /// Closes the delivery. Only this call changes the shipment's status; the
  /// server checks it is OUT_FOR_DELIVERY and on a DRS.
  ///
  /// [installed]: for a shipment booked with installation, whether it was installed (the server then adds the
  /// installation charge); null when the shipment does not need it.
  ///
  /// [collectionMode]: `CASH` or `ONLINE` when money is due at delivery; null otherwise.
  Future<ShipmentDetail> deliver({
    required String shipmentId,
    required String receiverName,
    String? remarks,
    bool? installed,
    String? collectionMode,
  }) => _api.post(
    '/api/v1/shipment-movement/deliver',
    body: {
      'shipmentId': shipmentId,
      'receiverName': receiverName,
      'remarks': (remarks == null || remarks.trim().isEmpty) ? null : remarks.trim(),
      // POD files are already stored by the verify upload, as on the web delivery page.
      'otp': null,
      'signatureUrl': null,
      'photoUrl': null,
      'installed': ?installed,
      'collectionMode': ?collectionMode,
    },
    parse: (d) => ShipmentDetail.fromJson(jMap(d)),
  );

  /// Records a failed attempt (`POST /shipment-movement/{id}/undelivered`); the
  /// shipment goes back to IN_SCAN at the delivery branch. Not idempotent: each
  /// call adds an attempt, so never call twice without checking.
  Future<DeliveryAttempt> deliveryFailed({required String shipmentId, required FailureReason reason, String? note}) =>
      _api.post(
        '/api/v1/shipment-movement/$shipmentId/undelivered',
        body: {'reason': reason.code, 'note': (note == null || note.trim().isEmpty) ? null : note.trim()},
        parse: (d) {
          final shipment = ShipmentDetail.fromJson(jMap(d));
          return DeliveryAttempt.ofShipment(shipment) ?? DeliveryAttempt(attempts: 1, reason: reason.code, note: note);
        },
      );

  Future<DeliveryCollection> collection(String shipmentId) =>
      _api.get('/api/v1/shipment-movement/$shipmentId/collection', parse: (d) => DeliveryCollection.fromJson(jMap(d)));

  /// Opens (or returns the already open) UPI QR for the amount due.
  Future<DeliveryCollection> openQr(String shipmentId) => _api.post(
    '/api/v1/shipment-movement/$shipmentId/collection/qr',
    parse: (d) => DeliveryCollection.fromJson(jMap(d)),
  );

  Future<DeliveryCollection> collectionStatus(String shipmentId) => _api.get(
    '/api/v1/shipment-movement/$shipmentId/collection/status',
    parse: (d) => DeliveryCollection.fromJson(jMap(d)),
  );

  /// Online payments received for shipments the caller has not delivered yet.
  Future<List<PaidNotDelivered>> paidNotDelivered() => _api.get(
    '/api/v1/shipment-movement/collections/paid-not-delivered',
    parse: (d) => d is List ? [for (final e in d) PaidNotDelivered.fromJson(jMap(e))] : const [],
  );
}
