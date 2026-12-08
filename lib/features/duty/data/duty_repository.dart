import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';

/// An open duty session (courier-service `DutyResponse`).
class Duty {
  const Duty({required this.id, required this.startedAt});

  final String id;
  final DateTime startedAt;

  factory Duty.fromJson(Map<String, dynamic> json) =>
      Duty(id: json['id'] as String, startedAt: DateTime.parse(json['startedAt'] as String));
}

/// What the phone adds to an In or Out. Everything is optional: no location never blocks an In or Out.
class DutyMark {
  const DutyMark({this.sessionId, this.at, this.lat, this.lng, this.accuracyM, this.address});

  /// Out only: the session it ends, so that an Out sent late can never end a newer one.
  final String? sessionId;

  /// Out only: when it was pressed.
  final DateTime? at;
  final double? lat;
  final double? lng;
  final int? accuracyM;
  final String? address;

  DutyMark placedAt(DutyMark place) => DutyMark(
    sessionId: sessionId,
    at: at,
    lat: place.lat,
    lng: place.lng,
    accuracyM: place.accuracyM,
    address: place.address,
  );

  Map<String, dynamic> toJson() => {
    'sessionId': ?sessionId,
    'at': ?at?.toUtc().toIso8601String(),
    'latitude': ?lat,
    'longitude': ?lng,
    'accuracyM': ?accuracyM,
    'address': ?address,
  };

  /// The request sent at [now]. An Out that goes at once leaves the time to the server, whose clock is right even
  /// when the phone's is not.
  Map<String, dynamic> toBody(DateTime now) {
    final late = at != null && now.difference(at!) > const Duration(minutes: 1);
    return {...toJson()..removeWhere((k, _) => k == 'at' && !late), 'source': 'APP'};
  }

  factory DutyMark.fromJson(Map<String, dynamic> json) => DutyMark(
    sessionId: json['sessionId'] as String?,
    at: DateTime.tryParse(json['at'] as String? ?? ''),
    lat: (json['latitude'] as num?)?.toDouble(),
    lng: (json['longitude'] as num?)?.toDouble(),
    accuracyM: (json['accuracyM'] as num?)?.toInt(),
    address: json['address'] as String?,
  );
}

/// One location fix waiting to be sent. [at] is kept as the exact string first
/// sent (UTC, millisecond precision): the server de-duplicates by (session, at),
/// so a retried batch must carry identical timestamps.
class QueuedPoint {
  const QueuedPoint({required this.at, required this.latitude, required this.longitude, this.accuracyM, this.speed});

  /// Builds a point stamped at [time], truncated to whole milliseconds in UTC.
  factory QueuedPoint.at(
    DateTime time, {
    required double latitude,
    required double longitude,
    int? accuracyM,
    double? speed,
  }) => QueuedPoint(
    at: DateTime.fromMillisecondsSinceEpoch(time.millisecondsSinceEpoch, isUtc: true).toIso8601String(),
    latitude: latitude,
    longitude: longitude,
    accuracyM: accuracyM,
    speed: speed,
  );

  final String at;
  final double latitude;
  final double longitude;
  final int? accuracyM;
  final double? speed;

  Map<String, dynamic> toJson() => {
    'at': at,
    'latitude': latitude,
    'longitude': longitude,
    'accuracyM': ?accuracyM,
    'speed': ?speed,
  };

  factory QueuedPoint.fromJson(Map<String, dynamic> json) => QueuedPoint(
    at: json['at'] as String,
    latitude: (json['latitude'] as num).toDouble(),
    longitude: (json['longitude'] as num).toDouble(),
    accuracyM: (json['accuracyM'] as num?)?.toInt(),
    speed: (json['speed'] as num?)?.toDouble(),
  );
}

/// The signed-in delivery person's duty session and location upload.
class DutyRepository {
  DutyRepository(this._api);

  final ApiClient _api;

  static Duty? _duty(Object? d) => d == null ? null : Duty.fromJson(d as Map<String, dynamic>);

  /// Opens a session, or returns the one already open.
  Future<Duty> start([Map<String, dynamic>? body]) async {
    final duty = await _api.post<Duty?>('/api/v1/me/duty/start', body: body, parse: _duty);
    if (duty == null) throw const ApiException(ApiErrorKind.unknown, 'Unexpected response from server.');
    return duty;
  }

  /// Closes the open session; null when none was open.
  Future<Duty?> end([Map<String, dynamic>? body]) => _api.post('/api/v1/me/duty/end', body: body, parse: _duty);

  /// False for a refusal that will never change (other 4xx). Offline, timeout, 5xx, 401/408/429: try again later.
  static bool retryable(ApiException e) {
    final s = e.statusCode;
    return s == null || s == 401 || s == 408 || s == 429 || s < 400 || s >= 500;
  }

  /// The open session, or null when off duty.
  Future<Duty?> current() => _api.get('/api/v1/me/duty', parse: _duty);

  /// Sends up to 100 points. Throws [ApiException] with errorCode `NOT_ON_DUTY`
  /// when no session is open.
  Future<({int accepted, int dropped})> sendLocations(List<QueuedPoint> points) => _api.post(
    '/api/v1/me/locations',
    body: {
      'points': [for (final p in points) p.toJson()],
    },
    parse: (d) {
      final m = (d as Map<String, dynamic>?) ?? const {};
      return (accepted: (m['accepted'] as num?)?.toInt() ?? 0, dropped: (m['dropped'] as num?)?.toInt() ?? 0);
    },
  );
}

final dutyRepositoryProvider = Provider<DutyRepository>((ref) => DutyRepository(ref.watch(apiClientProvider)));
