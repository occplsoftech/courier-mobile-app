import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pod/data/pod_capture.dart';
import '../../pod/data/pod_stamp.dart';
import 'duty_repository.dart';

/// Longest address the server takes.
const _maxAddress = 500;

/// Where the phone is now, for an In or Out. Asks for the location permission once; empty when there is no fix.
final dutyPlaceProvider = Provider<Future<DutyMark> Function()>((ref) {
  final locate = ref.watch(podLocationProvider);
  final addressOf = ref.watch(phoneAddressProvider);
  return () async {
    final fix = await locate();
    if (fix == null) return const DutyMark();
    final address = await addressOf(fix);
    return DutyMark(
      lat: fix.lat,
      lng: fix.lng,
      accuracyM: fix.accuracyM,
      address: address == null || address.length <= _maxAddress ? address : address.substring(0, _maxAddress),
    );
  };
});
