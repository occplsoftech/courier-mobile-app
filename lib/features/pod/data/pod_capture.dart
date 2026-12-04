import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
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
    f == null ? 'Location not available' : '${f.lat.toStringAsFixed(6)}, ${f.lng.toStringAsFixed(6)} ±${f.accuracyM} m',
    trackingNumber,
  ];
}

/// Longest side of every photo the app uploads.
const podPhotoMaxSide = 1600;

/// JPEG quality of every photo the app uploads: small on mobile data, still readable.
const podJpegQuality = 70;

/// Decodes [bytes], turns it upright (cameras often store the rotation as an EXIF flag that is lost on
/// re-encoding, which left stamped photos sideways) and shrinks it to [podPhotoMaxSide] on the long side.
img.Image _uprightPhoto(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Photo could not be read.');
  var photo = img.bakeOrientation(decoded);
  if (math.max(photo.width, photo.height) > podPhotoMaxSide) {
    photo = photo.width >= photo.height
        ? img.copyResize(photo, width: podPhotoMaxSide, interpolation: img.Interpolation.average)
        : img.copyResize(photo, height: podPhotoMaxSide, interpolation: img.Interpolation.average);
  }
  // Camera EXIF (thumbnail, maker notes) only adds size.
  photo.exif = img.ExifData();
  return photo;
}

/// Any picked photo (camera or gallery, JPEG, PNG, ...) as an upright JPEG of at most [podPhotoMaxSide] px at
/// [podJpegQuality]. Throws [FormatException] when it is not an image.
Uint8List compressPhoto(Uint8List bytes) =>
    Uint8List.fromList(img.encodeJpg(_uprightPhoto(bytes), quality: podJpegQuality));

/// Adds a dark strip with white [lines] under the photo and returns a JPEG.
/// The font is chosen by image width so the text stays readable on a phone photo.
Uint8List burnStamp(Uint8List jpeg, List<String> lines) {
  final photo = _uprightPhoto(jpeg);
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
  return Uint8List.fromList(img.encodeJpg(out, quality: podJpegQuality));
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

/// The camera → fresh fix → stamp step, shared by the POD photo and the proof photos. Holds the warm-up location
/// fix and the capture stage ("Getting location…" / "Stamping photo…", null when idle). Providers are read once by
/// the owner, so a fix arriving after the page is gone never touches `ref`.
class PodCamera extends ChangeNotifier {
  PodCamera({required this.clock, required this.locate, required this.stamp});

  final DateTime Function() clock;
  final Future<PodFix?> Function() locate;
  final Future<Uint8List> Function(Uint8List jpeg, List<String> lines) stamp;

  Future<PodFix?>? _fix;
  DateTime? _fixAt;
  String? _stage;
  bool _disposed = false;

  /// What the capture is doing now; null when no capture is running.
  String? get stage => _stage;

  /// Asks for a location fix and remembers when it arrived.
  Future<PodFix?> warmUp() {
    _fixAt = null;
    return _fix = locate().then((f) {
      if (f != null) _fixAt = clock();
      return f;
    });
  }

  /// Forgets the warm-up fix (another shipment is being opened).
  void forgetFix() {
    _fix = null;
    _fixAt = null;
  }

  /// The warm-up fix when it is fresh, else a new request with the full wait.
  Future<PodFix?> _freshFix() async {
    final warm = _fix;
    if (warm != null) {
      final f = await warm;
      final at = _fixAt;
      if (f != null && at != null && clock().difference(at) < podFixMaxAge) return f;
    }
    if (_disposed) return null;
    return warmUp();
  }

  void _setStage(String? v) {
    _stage = v;
    if (!_disposed) notifyListeners();
  }

  /// Fresh fix, then the stamp burned into [photo]. Returns null when the camera was disposed or [isStale] says
  /// the caller moved on. Throws when the photo cannot be processed.
  Future<({Uint8List jpeg, PodCapture capture})?> capture(
    Uint8List photo, {
    required String trackingNumber,
    bool Function()? isStale,
  }) async {
    bool gone() => _disposed || (isStale?.call() ?? false);
    final capturedAt = clock();
    _setStage('Getting location…');
    try {
      final fix = await _freshFix();
      if (gone()) return null;
      _setStage('Stamping photo…');
      final capture = PodCapture(capturedAt: capturedAt, fix: fix);
      final jpeg = await stamp(photo, podStampLines(capture, trackingNumber));
      if (gone()) return null;
      return (jpeg: jpeg, capture: capture);
    } finally {
      if (!_disposed) _setStage(null);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Compresses off the UI isolate. Overridable in tests (isolates do not finish under the widget-test fake clock).
final podPhotoCompressorProvider = Provider<Future<Uint8List> Function(Uint8List bytes)>(
  (ref) =>
      (bytes) => compute(compressPhoto, bytes),
);

/// Picks the camera / gallery image, compressed ([compressPhoto]). Overridable in tests.
final podImagePickerProvider = Provider<Future<Uint8List?> Function(ImageSource source)>((ref) {
  final compress = ref.read(podPhotoCompressorProvider);
  return (source) async {
    // The picker shrinks first, so the phone never holds a full-size camera photo in memory.
    final file = await ImagePicker().pickImage(
      source: source,
      imageQuality: podJpegQuality,
      maxWidth: podPhotoMaxSide.toDouble(),
      maxHeight: podPhotoMaxSide.toDouble(),
    );
    if (file == null) return null;
    return compress(await file.readAsBytes());
  };
});

/// Android can close the app while the camera is open (low memory). The photo then reaches the next start of the
/// app instead; this fetches it (compressed), or null when there is none. Overridable in tests.
final podLostPhotoProvider = Provider<Future<Uint8List?> Function()>((ref) {
  final compress = ref.read(podPhotoCompressorProvider);
  return () async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    final lost = await ImagePicker().retrieveLostData();
    final file = lost.file ?? lost.files?.firstOrNull;
    if (lost.isEmpty || file == null) return null;
    return compress(await file.readAsBytes());
  };
});
