
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';

/// A GPS fix taken while capturing a POD photo.
class PodFix {
  const PodFix({required this.lat, required this.lng, required this.accuracyM});

  final double lat;
  final double lng;
  final int accuracyM;
}

/// When the POD photo was taken and where. [fix] is null when no location was available.
class PodCapture {
  const PodCapture({required this.capturedAt, this.fix});

  final DateTime capturedAt;
  final PodFix? fix;
}

/// The three lines burned into the photo: local time, position, tracking number.
List<String> podStampLines(PodCapture c, String trackingNumber) {
  final f = c.fix;
  return [
    DateFormat('dd MMM yyyy, HH:mm:ss').format(c.capturedAt.toLocal()),
    f == null
        ? 'Location not available'
        : '${f.lat.toStringAsFixed(6)}, ${f.lng.toStringAsFixed(6)} ±${f.accuracyM} m',
    trackingNumber,
  ];
}

/// Adds a dark strip with white [lines] under the photo and returns a JPEG.
/// The font is chosen by image width so the text stays readable on a phone photo.
Uint8List burnStamp(Uint8List jpeg, List<String> lines) {
  final photo = img.decodeImage(jpeg);
  if (photo == null) throw const FormatException('Photo could not be read.');
  final font = photo.width >= 1000
      ? img.arial48
      : photo.width >= 500
      ? img.arial24
      : img.arial14;
  final lineHeight = font.lineHeight;
  final pad = (lineHeight / 3).round();
  final strip = pad + lines.length * (lineHeight + pad ~/ 2) + pad;
  final out = img.Image(width: photo.width, height: photo.height + strip, numChannels: 3);
  img.fill(out, color: img.ColorRgb8(0, 0, 0));
  img.compositeImage(out, photo);
  var y = photo.height + pad;
  for (final line in lines) {
    img.drawString(out, line, font: font, x: pad, y: y, color: img.ColorRgb8(255, 255, 255));
    y += lineHeight + pad ~/ 2;
  }
  return Uint8List.fromList(img.encodeJpg(out, quality: 85));
}

/// Best location fix within [limit], or null when permission is refused, the
/// location service is off, or no fix arrives in time. Asks permission once.
Future<PodFix?> bestFix({Duration limit = const Duration(seconds: 15)}) async {
  try {
    if (!await Geolocator.isLocationServiceEnabled()) return null;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
    final p = await Geolocator.getCurrentPosition(
      locationSettings: LocationSettings(accuracy: LocationAccuracy.high, timeLimit: limit),
    ).timeout(limit);
    return PodFix(lat: p.latitude, lng: p.longitude, accuracyM: p.accuracy.round());
  } catch (_) {
    return null;
  }
}

/// Location source for POD capture. Overridable in tests.
final podLocationProvider = Provider<Future<PodFix?> Function()>((ref) => bestFix);

/// Clock for the capture time. Overridable in tests.
final podClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

Uint8List _stampJob((Uint8List, List<String>) a) => burnStamp(a.$1, a.$2);

/// Burns the stamp off the UI isolate. Overridable in tests (isolates do not
/// finish under the widget-test fake clock).
final podStampRunnerProvider = Provider<Future<Uint8List> Function(Uint8List jpeg, List<String> lines)>(
  (ref) =>
      (jpeg, lines) => compute(_stampJob, (jpeg, lines)),
);

/// A warm-up fix older than this is not used for a capture.
const podFixMaxAge = Duration(minutes: 2);
