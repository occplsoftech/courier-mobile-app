import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'duty_repository.dart';

/// Location points not yet accepted by the server, kept on the phone across
/// restarts (one queue per user). Oldest first; capped at [cap], dropping the
/// oldest when full.
class LocationQueue {
  LocationQueue._(this._prefs, this._key, this._items);

  static const cap = 2000;

  /// Opens [userId]'s queue. A store that cannot be read gives an empty,
  /// memory-only queue rather than blocking duty.
  static Future<LocationQueue> open(SharedPreferences? prefs, String userId) async {
    final key = 'duty.locationQueue.$userId';
    final items = <QueuedPoint>[];
    try {
      final raw = prefs?.getString(key);
      if (raw != null) {
        items.addAll((jsonDecode(raw) as List).cast<Map<String, dynamic>>().map(QueuedPoint.fromJson));
      }
    } catch (_) {
      // A corrupt entry is dropped; it will be overwritten on the next add.
    }
    return LocationQueue._(prefs, key, items);
  }

  final SharedPreferences? _prefs;
  final String _key;
  final List<QueuedPoint> _items;

  /// Points dropped from the head since the last [takeBatch], so [remove] does
  /// not remove newer points that slid into the taken batch's place.
  int _evictedSinceTake = 0;

  int get length => _items.length;

  Future<void> add(QueuedPoint p) {
    _items.add(p);
    if (_items.length > cap) {
      final over = _items.length - cap;
      _items.removeRange(0, over);
      _evictedSinceTake += over;
    }
    return _save();
  }

  /// The oldest [max] points, left in the queue until [remove] is called.
  List<QueuedPoint> takeBatch(int max) {
    _evictedSinceTake = 0;
    return List.unmodifiable(_items.take(max));
  }

  /// Removes the [n] points last returned by [takeBatch] (fewer if some were
  /// already dropped by the cap meanwhile).
  Future<void> remove(int n) {
    final count = (n - _evictedSinceTake).clamp(0, _items.length);
    _evictedSinceTake = 0;
    _items.removeRange(0, count);
    return _save();
  }

  Future<void> clear() {
    _items.clear();
    _evictedSinceTake = 0;
    return _save();
  }

  Future<void> _save() async {
    try {
      if (_items.isEmpty) {
        await _prefs?.remove(_key);
      } else {
        await _prefs?.setString(_key, jsonEncode([for (final p in _items) p.toJson()]));
      }
    } catch (_) {
      // Keep working from memory; the next save tries again.
    }
  }
}
