import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'pod_capture.dart';

/// The address of a position, as the phone's own address lookup gives it.
class PodPlace {
  const PodPlace({this.city, this.state, this.country, this.countryCode, this.address});

  final String? city;
  final String? state;
  final String? country;

  /// Two letters, e.g. `IN`.
  final String? countryCode;

  /// The full address in one line.
  final String? address;

  /// "Pune, Maharashtra, India", or null when nothing is known.
  String? get title {
    final parts = {
      for (final p in [city, state, country])
        if (p != null && p.trim().isNotEmpty) p.trim(),
    };
    return parts.isEmpty ? null : parts.join(', ');
  }

  String get flag {
    final c = countryCode?.toUpperCase() ?? '';
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(c)) return '';
    return String.fromCharCodes(c.codeUnits.map((u) => 0x1F1E6 + u - 0x41));
  }
}

/// One downloaded map tile and where its top left corner lies in the [mapSide] square around the position.
class PodMapTile {
  const PodMapTile(this.png, this.dx, this.dy);

  final Uint8List png;
  final double dx;
  final double dy;
}

/// `+05:30`
String gmtOffset(Duration d) {
  final m = d.inMinutes.abs();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.isNegative ? '-' : '+'}${two(m ~/ 60)}:${two(m % 60)}';
}

/// What is written on a camera photo: where, when and for which shipment.
class PodStamp {
  const PodStamp({
    required this.title,
    this.address,
    this.position,
    required this.time,
    required this.reference,
    this.map,
  });

  factory PodStamp.of(PodCapture c, String shipmentNumber, {PodPlace? place, List<PodMapTile>? map}) {
    final f = c.fix;
    final at = c.capturedAt.toLocal();
    final known = f == null ? null : place;
    return PodStamp(
      title: f == null
          ? 'Location not available'
          : known?.title == null
          ? 'Address not available'
          : '${known!.title} ${known.flag}'.trim(),
      address: known?.address,
      position: f == null
          ? null
          : 'Lat ${f.lat.toStringAsFixed(6)}° Long ${f.lng.toStringAsFixed(6)}° ±${f.accuracyM} m',
      time: '${DateFormat('EEEE, dd/MM/yyyy hh:mm a').format(at)} GMT ${gmtOffset(at.timeZoneOffset)}',
      reference: 'Shipment no. : $shipmentNumber',
      map: f == null ? null : map,
    );
  }

  final String title;
  final String? address;
  final String? position;
  final String time;
  final String reference;
  final List<PodMapTile>? map;
}

// ---- Map and address lookup -------------------------------------------------------------------------------------

/// Street level: the building and the roads around it.
const mapZoom = 17;

/// Side of a map tile, and of the map square shown around the position.
const mapSide = 256;

/// The tiles (at most four) that cover the [mapSide] square with the position in its middle.
List<({int x, int y, double dx, double dy})> mapTileSpots(double lat, double lng) {
  const world = 1 << mapZoom;
  // Web Mercator, which stops at 85 degrees.
  final s = math.sin(lat.clamp(-85.0, 85.0) * math.pi / 180);
  final left = (lng + 180) / 360 * world * mapSide - mapSide / 2;
  final top = (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * world * mapSide - mapSide / 2;
  return [
    for (var y = (top / mapSide).floor(); y * mapSide < top + mapSide; y++)
      for (var x = (left / mapSide).floor(); x * mapSide < left + mapSide; x++)
        (x: x % world, y: y, dx: x * mapSide - left, dy: y * mapSide - top),
  ];
}

/// How long a photo waits for the map and the address: on a weak connection it is stamped without them.
const podLookupLimit = Duration(seconds: 5);

typedef PodSurroundings = ({PodPlace? place, List<PodMapTile>? map});

/// Address and map of [fix], each null when it fails or takes longer than [limit].
Future<PodSurroundings> lookAround(
  PodFix fix, {
  required Future<PodPlace?> Function(PodFix) place,
  required Future<List<PodMapTile>?> Function(PodFix) map,
  Duration limit = podLookupLimit,
}) async {
  Future<T?> attempt<T>(Future<T?> Function(PodFix) f) async {
    try {
      return await f(fix).timeout(limit);
    } catch (_) {
      return null;
    }
  }

  final (p, m) = await (attempt(place), attempt(map)).wait;
  return (place: p, map: m);
}

const _addressChannel = MethodChannel('branch_ops/address');

Future<PodPlace?> _phoneAddress(PodFix fix) async {
  final a = await _addressChannel.invokeMapMethod<String, String?>('lookup', {'lat': fix.lat, 'lng': fix.lng});
  if (a == null) return null;
  return PodPlace(
    city: a['city'],
    state: a['state'],
    country: a['country'],
    countryCode: a['countryCode'],
    address: a['address'],
  );
}

/// The phone's own address lookup, one line; null when it fails or takes too long. Overridable in tests.
final phoneAddressProvider = Provider<Future<String?> Function(PodFix)>(
  (ref) => (fix) async {
    try {
      return (await _phoneAddress(fix).timeout(podLookupLimit))?.address;
    } catch (_) {
      return null;
    }
  },
);

/// Map tiles from OpenStreetMap, the same map as the web's live tracking. Keeps the last few, as several photos are
/// usually taken at one place.
class _MapTiles {
  final _dio = Dio(
    BaseOptions(
      connectTimeout: podLookupLimit,
      receiveTimeout: podLookupLimit,
      responseType: ResponseType.bytes,
      // OpenStreetMap refuses clients that do not name themselves.
      headers: {'User-Agent': 'delivery-photo-stamp/1.0'},
    ),
  );
  final _kept = <String, Uint8List>{};

  Future<Uint8List> _tile(int x, int y) async {
    final url = 'https://tile.openstreetmap.org/$mapZoom/$x/$y.png';
    final kept = _kept[url];
    if (kept != null) return kept;
    final png = Uint8List.fromList((await _dio.get<List<int>>(url)).data!);
    if (_kept.length >= 24) _kept.remove(_kept.keys.first);
    return _kept[url] = png;
  }

  Future<List<PodMapTile>?> around(PodFix fix) => Future.wait([
    for (final s in mapTileSpots(fix.lat, fix.lng)) _tile(s.x, s.y).then((png) => PodMapTile(png, s.dx, s.dy)),
  ]);
}

/// Address and map around a fix. Overridable in tests.
final podSurroundingsProvider = Provider<Future<PodSurroundings> Function(PodFix fix)>((ref) {
  final tiles = _MapTiles();
  return (fix) => lookAround(fix, place: _phoneAddress, map: tiles.around);
});

// ---- Drawing ----------------------------------------------------------------------------------------------------

/// The drawn stamp: straight (not premultiplied) RGBA pixels, transparent around the panels.
class StampOverlay {
  const StampOverlay(this.rgba, this.width, this.height);

  final Uint8List rgba;
  final int width;
  final int height;
}

/// The stamp is drawn for a photo this wide (an upright phone photo after compression).
const stampWidth = 1200;

const _margin = 36.0;
const _gap = 24.0;
const _mapBox = 302.0;
const _panelColor = Color(0x99000000);

TextPainter _text(String s, double size, double maxWidth, {int maxLines = 1, FontWeight? weight}) => TextPainter(
  text: TextSpan(
    text: s,
    style: TextStyle(color: Colors.white, fontSize: size, height: 1.18, fontWeight: weight),
  ),
  textDirection: ui.TextDirection.ltr,
  maxLines: maxLines,
  ellipsis: '…',
)..layout(maxWidth: maxWidth);

Future<ui.Image?> _mapImage(List<PodMapTile>? tiles) async {
  if (tiles == null || tiles.isEmpty) return null;
  final decoded = <ui.Image>[];
  final recorder = ui.PictureRecorder();
  try {
    final canvas = Canvas(recorder)..clipRect(const Rect.fromLTWH(0, 0, mapSide + 0.0, mapSide + 0.0));
    for (final t in tiles) {
      final image = (await (await ui.instantiateImageCodec(t.png)).getNextFrame()).image;
      decoded.add(image);
      canvas.drawImage(image, Offset(t.dx, t.dy), Paint()..filterQuality = FilterQuality.medium);
    }
    final picture = recorder.endRecording();
    final map = await picture.toImage(mapSide, mapSide);
    picture.dispose();
    return map;
  } catch (_) {
    // A tile that is not a picture (a Wi-Fi sign-in page, say): stamp without the map.
    return null;
  } finally {
    for (final i in decoded) {
      i.dispose();
    }
  }
}

/// Draws [stamp]: the map on the left, the text panel beside it and the app's name above the panel.
/// Needs the Flutter engine, so it runs on the main isolate; [burnStamp] then does the heavy part elsewhere.
Future<StampOverlay> drawStamp(PodStamp stamp) async {
  final map = await _mapImage(stamp.map);
  const pad = 24.0;
  final panelLeft = map == null ? _margin : _margin + _mapBox + _gap;
  final panelRight = stampWidth - _margin;
  final textWidth = panelRight - panelLeft - 2 * pad;
  final lines = [
    _text(stamp.title, 48, textWidth, maxLines: 2, weight: FontWeight.w500),
    if (stamp.address != null) _text(stamp.address!, 32, textWidth, maxLines: 3),
    if (stamp.position != null) _text(stamp.position!, 32, textWidth),
    _text(stamp.time, 32, textWidth),
    _text(stamp.reference, 32, textWidth),
  ];
  final textHeight = lines.fold(0.0, (h, l) => h + l.height);
  final panelHeight = math.max(_mapBox, textHeight + 2 * pad);

  final name = _text('Saarthi', 28, 400);
  final icon = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(Icons.photo_camera.codePoint),
      style: TextStyle(color: Colors.white, fontSize: 32, fontFamily: Icons.photo_camera.fontFamily),
    ),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  const badgeHeight = 54.0;
  final badgeWidth = 16 + icon.width + 12 + name.width + 18;

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final panel = Paint()..color = _panelColor;
  const round = Radius.circular(14);
  canvas.drawRRect(
    RRect.fromLTRBAndCorners(panelRight - badgeWidth, 0, panelRight, badgeHeight, topLeft: round, topRight: round),
    panel,
  );
  icon.paint(canvas, Offset(panelRight - badgeWidth + 16, (badgeHeight - icon.height) / 2));
  name.paint(canvas, Offset(panelRight - 18 - name.width, (badgeHeight - name.height) / 2));

  canvas.drawRRect(
    RRect.fromLTRBAndCorners(
      panelLeft,
      badgeHeight,
      panelRight,
      badgeHeight + panelHeight,
      topLeft: round,
      bottomLeft: round,
      bottomRight: round,
    ),
    panel,
  );
  var y = badgeHeight + (panelHeight - textHeight) / 2;
  for (final l in lines) {
    l.paint(canvas, Offset(panelLeft + pad, y));
    y += l.height;
  }

  if (map != null) {
    final box = Rect.fromLTWH(_margin, badgeHeight, _mapBox, panelHeight);
    // The panel can be taller than the map box is wide: show the middle part of the map.
    final shown = mapSide * _mapBox / panelHeight;
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(box, round))
      ..drawImageRect(
        map,
        Rect.fromCenter(center: const Offset(mapSide / 2, mapSide / 2), width: shown, height: mapSide + 0.0),
        box,
        Paint()..filterQuality = FilterQuality.high,
      );
    // Required by the map's licence.
    final credit = _text('© OpenStreetMap', 20, _mapBox);
    canvas.drawRect(
      Rect.fromLTRB(box.right - credit.width - 12, box.bottom - credit.height - 6, box.right, box.bottom),
      panel,
    );
    credit.paint(canvas, Offset(box.right - credit.width - 6, box.bottom - credit.height - 3));
    canvas.restore();
    _drawPin(canvas, box.center);
    map.dispose();
  }

  final height = (badgeHeight + panelHeight + _margin).ceil();
  final picture = recorder.endRecording();
  final image = await picture.toImage(stampWidth, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  image.dispose();
  return StampOverlay(data!.buffer.asUint8List(), stampWidth, height);
}

/// A red pin whose tip is at [tip].
void _drawPin(Canvas canvas, Offset tip) {
  const r = 20.0;
  final head = tip.translate(0, -46);
  final red = Paint()..color = const Color(0xFFE53935);
  final point = Path()..addPolygon([head.translate(-r * 0.86, r * 0.5), tip, head.translate(r * 0.86, r * 0.5)], true);
  canvas
    ..drawPath(point, red)
    ..drawCircle(head, r, red)
    ..drawCircle(head, 8, Paint()..color = const Color(0xFF5D1010));
}
