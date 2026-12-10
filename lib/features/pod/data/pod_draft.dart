import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where a photo taken on the POD page goes.
enum PodPhotoTarget { pod, proof }

/// What the POD page had when it opened the camera. Android may close the app while the camera is open; the next
/// start reopens the POD page for this shipment with these values and the photo the camera returned.
class PodDraft {
  const PodDraft({
    required this.userId,
    required this.shipmentId,
    required this.target,
    required this.gallery,
    required this.receiver,
    required this.remarks,
    required this.savedAt,
    this.afterDelivery = false,
  });

  final String userId;
  final String shipmentId;
  final PodPhotoTarget target;

  /// The photo came from the gallery, not the camera (no location stamp).
  final bool gallery;
  final String receiver;
  final String remarks;
  final DateTime savedAt;

  /// Opened from My Deliveries for a shipment already delivered (POD after delivery).
  final bool afterDelivery;

  Map<String, Object?> toJson() => {
    'userId': userId,
    'shipmentId': shipmentId,
    'target': target.name,
    'gallery': gallery,
    'receiver': receiver,
    'remarks': remarks,
    'savedAt': savedAt.toUtc().toIso8601String(),
    'afterDelivery': afterDelivery,
  };

  static PodDraft? fromJson(Object? json) {
    if (json is! Map) return null;
    final userId = json['userId'];
    final shipmentId = json['shipmentId'];
    final savedAt = DateTime.tryParse('${json['savedAt']}');
    if (userId is! String || shipmentId is! String || savedAt == null) return null;
    return PodDraft(
      userId: userId,
      shipmentId: shipmentId,
      target: json['target'] == PodPhotoTarget.proof.name ? PodPhotoTarget.proof : PodPhotoTarget.pod,
      gallery: json['gallery'] == true,
      receiver: json['receiver'] is String ? json['receiver'] as String : '',
      remarks: json['remarks'] is String ? json['remarks'] as String : '',
      savedAt: savedAt,
      afterDelivery: json['afterDelivery'] == true,
    );
  }
}

/// One draft on the phone at a time, kept only while the camera is open.
class PodDraftStore {
  PodDraftStore(this._prefs, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _clock;

  static const _key = 'pod.cameraDraft';

  /// An older draft is dropped: the delivery has moved on.
  static const maxAge = Duration(minutes: 30);

  Future<void> save(PodDraft draft) async => (await _prefs()).setString(_key, jsonEncode(draft.toJson()));

  Future<void> clear() async => (await _prefs()).remove(_key);

  /// The draft of [userId] when it is recent enough, else null (and a stale or foreign draft is removed).
  Future<PodDraft?> read({required String userId}) async {
    final prefs = await _prefs();
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    PodDraft? draft;
    try {
      draft = PodDraft.fromJson(jsonDecode(raw));
    } on FormatException {
      draft = null;
    }
    final age = draft == null ? null : _clock().difference(draft.savedAt);
    if (draft == null || draft.userId != userId || age! > maxAge || age.isNegative) {
      await prefs.remove(_key);
      return null;
    }
    return draft;
  }
}

final podDraftStoreProvider = Provider<PodDraftStore>((ref) => PodDraftStore(SharedPreferences.getInstance));
