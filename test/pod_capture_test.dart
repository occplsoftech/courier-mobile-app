import 'dart:async';
import 'dart:typed_data';

import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/features/pod/data/pod_stamp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const _fix = PodFix(lat: 18.5224491, lng: 73.8660872, accuracyM: 12);
const _pune = PodPlace(
  city: 'Pune',
  state: 'Maharashtra',
  country: 'India',
  countryCode: 'IN',
  address: 'Ganesh Complex, Mangalwar Peth, Kasba Peth, Pune, Maharashtra 411011, India',
);

void main() {
  // Local time: the stamp shows the phone's own time and its offset.
  final at = DateTime(2026, 12, 5, 17, 23, 10);

  group('stamp text', () {
    test('place, address, position, time with offset, shipment number', () {
      final s = PodStamp.of(
        PodCapture(capturedAt: at, fix: _fix),
        'PUN-000006',
        place: _pune,
      );
      expect(s.title, 'Pune, Maharashtra, India 🇮🇳');
      expect(s.address, _pune.address);
      expect(s.position, 'Lat 18.522449° Long 73.866087° ±12 m');
      expect(s.time, startsWith('Saturday, 05/12/2026 05:23 PM GMT '));
      expect(s.reference, 'Shipment no. : PUN-000006');
    });

    test('the offset is written as +05:30', () {
      expect(gmtOffset(const Duration(hours: 5, minutes: 30)), '+05:30');
      expect(gmtOffset(const Duration(hours: -3, minutes: -30)), '-03:30');
      expect(gmtOffset(Duration.zero), '+00:00');
    });

    test('no address found: the position is still there', () {
      final s = PodStamp.of(PodCapture(capturedAt: at, fix: _fix), 'PUN-000006');
      expect(s.title, 'Address not available');
      expect(s.address, isNull);
      expect(s.position, contains('18.522449'));
    });

    test('no location', () {
      final s = PodStamp.of(PodCapture(capturedAt: at), 'PUN-000006');
      expect(s.title, 'Location not available');
      expect(s.position, isNull);
    });

    test('missing or repeated place parts are left out', () {
      const delhi = PodPlace(city: 'Delhi', state: 'Delhi', country: 'India');
      expect(delhi.title, 'Delhi, India');
      expect(const PodPlace(address: 'Somewhere').title, isNull);
    });
  });

  group('map', () {
    test('the tiles cover the whole square and the position is in its middle', () {
      // Many positions, so the square falls in every way over the tile borders.
      for (var i = 0; i < 40; i++) {
        final spots = mapTileSpots(18.5 + i * 0.00037, 73.8 + i * 0.00053);
        expect(spots.length, inInclusiveRange(1, 4));
        expect(spots.map((s) => s.dx).reduce((a, b) => a < b ? a : b), lessThanOrEqualTo(0));
        expect(spots.map((s) => s.dy).reduce((a, b) => a < b ? a : b), lessThanOrEqualTo(0));
        expect(spots.map((s) => s.dx + 256).reduce((a, b) => a > b ? a : b), greaterThanOrEqualTo(256));
        expect(spots.map((s) => s.dy + 256).reduce((a, b) => a > b ? a : b), greaterThanOrEqualTo(256));
      }
      // Latitude 0, longitude 0 is the corner shared by the four middle tiles of the world.
      final middle = mapTileSpots(0, 0);
      const half = 1 << (mapZoom - 1);
      expect(middle.map((s) => (s.x, s.y, s.dx, s.dy)).toSet(), {
        (half - 1, half - 1, -128.0, -128.0),
        (half, half - 1, 128.0, -128.0),
        (half - 1, half, -128.0, 128.0),
        (half, half, 128.0, 128.0),
      });
    });
  });

  group('looking up the surroundings', () {
    final tiles = [PodMapTile(Uint8List(1), 0, 0)];

    test('a slow map does not cost the address', () async {
      final r = await lookAround(
        _fix,
        place: (_) async => _pune,
        map: (_) => Completer<List<PodMapTile>?>().future,
        limit: const Duration(milliseconds: 20),
      );
      expect(r.place, _pune);
      expect(r.map, isNull);
    });

    test('a failing address lookup does not cost the map', () async {
      final r = await lookAround(_fix, place: (_) => throw StateError('no geocoder'), map: (_) async => tiles);
      expect(r.place, isNull);
      expect(r.map, tiles);
    });
  });

  group('camera', () {
    final tiles = [PodMapTile(Uint8List(1), 0, 0)];

    Future<(List<PodStamp>, int)> photos(List<PodSurroundings> answers, int count) async {
      var lookups = 0;
      final stamps = <PodStamp>[];
      final camera = PodCamera(
        clock: () => at,
        locate: () async => _fix,
        lookAround: (_) async => answers[lookups++],
        stamp: (jpeg, s) async {
          stamps.add(s);
          return jpeg;
        },
      );
      addTearDown(camera.dispose);
      await camera.warmUp();
      await pumpEventQueue();
      for (var i = 0; i < count; i++) {
        await camera.capture(Uint8List(1), trackingNumber: 'PUN-000006');
      }
      return (stamps, lookups);
    }

    test('photos at one place share one lookup', () async {
      final (stamps, lookups) = await photos([(place: _pune, map: tiles)], 2);
      expect(lookups, 1);
      expect(stamps.map((s) => s.title), everyElement(startsWith('Pune')));
      expect(stamps.last.map, tiles);
    });

    test('a part not found earlier is looked up again, the found part is kept', () async {
      final (stamps, lookups) = await photos([(place: _pune, map: null), (place: null, map: tiles)], 1);
      expect(lookups, 2);
      expect(stamps.single.title, startsWith('Pune'));
      expect(stamps.single.map, tiles);
    });
  });

  group('drawing', () {
    final blueTile = img.encodePng(img.fill(img.Image(width: 256, height: 256), color: img.ColorRgb8(20, 60, 220)));

    Future<img.Image> stamped(WidgetTester tester, int w, int h, {List<PodMapTile>? map}) async {
      final photo = img.fill(
        img.Image(width: w, height: h),
        color: img.ColorRgb8(220, 220, 220),
      );
      final stamp = PodStamp.of(
        PodCapture(capturedAt: at, fix: _fix),
        'PUN-000006',
        place: _pune,
        map: map,
      );
      final overlay = (await tester.runAsync(() => drawStamp(stamp)))!;
      return img.decodeJpg(burnStamp(img.encodeJpg(photo), overlay))!;
    }

    bool hasBlue(img.Image i) => i.any((p) => p.b > 170 && p.r < 80);

    for (final (w, h) in [(1200, 1600), (1600, 1200), (400, 300)]) {
      testWidgets('lies on the bottom of a $w x $h photo, the rest stays as taken', (tester) async {
        final out = await stamped(tester, w, h, map: [PodMapTile(blueTile, 0, 0)]);
        expect((out.width, out.height), (w, h), reason: 'the photo keeps its size');
        expect(out.getPixel(w ~/ 2, h ~/ 4).r, greaterThan(210));
        expect([for (var y = h ~/ 2; y < h; y++) out.getPixel(w ~/ 2, y).r].any((r) => r < 130), isTrue);
        expect(hasBlue(out), isTrue, reason: 'the map is drawn');
      });
    }

    testWidgets('without a map, or with a broken one, the text is still stamped', (tester) async {
      for (final map in [
        null,
        [
          PodMapTile(Uint8List.fromList([1, 2, 3]), 0, 0),
        ],
      ]) {
        final out = await stamped(tester, 1200, 1600, map: map);
        expect(hasBlue(out), isFalse);
        expect(out.getPixel(1150, 1500).r, lessThan(150), reason: 'the dark panel');
      }
    });
  });
}
