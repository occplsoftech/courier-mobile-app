import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  // 10:15:30 UTC; the stamp shows device local time.
  final at = DateTime.utc(2026, 12, 1, 10, 15, 30);
  final local = at.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final expectedTime = '${two(local.day)} Dec ${local.year}, ${two(local.hour)}:${two(local.minute)}:${two(local.second)}';

  test('stampLines', () {
    final lines = podStampLines(
      PodCapture(
        capturedAt: at,
        fix: const PodFix(lat: 12.9715987, lng: 77.5945627, accuracyM: 12),
      ),
      'AWB1',
    );
    expect(lines, [expectedTime, '12.971599, 77.594563 ±12 m', 'AWB1']);
  });

  test('stampWithoutLocation', () {
    final lines = podStampLines(PodCapture(capturedAt: at), 'AWB1');
    expect(lines[1], 'Location not available');
    expect(lines, hasLength(3));
  });

  for (final w in [400, 1600]) {
    test('burnStampAddsStrip at width $w', () {
      final src = img.Image(width: w, height: w ~/ 2);
      img.fill(src, color: img.ColorRgb8(200, 100, 50));
      final out = burnStamp(img.encodeJpg(src), ['01 Dec 2026, 10:15:30', 'Location not available', 'AWB1']);
      final decoded = img.decodeJpg(out)!;
      expect(decoded.width, w);
      expect(decoded.height, greaterThan(w ~/ 2));
      // Strip text is white on dark: some bright pixel exists below the photo.
      var bright = 0;
      for (var y = w ~/ 2; y < decoded.height; y++) {
        for (var x = 0; x < decoded.width; x++) {
          if (decoded.getPixel(x, y).r > 200) bright++;
        }
      }
      expect(bright, greaterThan(0));
    });
  }
}
