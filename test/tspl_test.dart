import 'dart:convert';
import 'dart:typed_data';

import 'package:branch_ops/features/printer/tspl.dart';
import 'package:flutter_test/flutter_test.dart';

/// RGBA pixels, [dark] decides which ones are black.
Uint8List rgba(int w, int h, bool Function(int x, int y) dark) {
  final p = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final v = dark(x, y) ? 0 : 255;
      p[i] = v;
      p[i + 1] = v;
      p[i + 2] = v;
      p[i + 3] = 255;
    }
  }
  return p;
}

void main() {
  test('mono bitmap: rows padded to whole bytes, black is bit 0 (TSPL prints 0 bits)', () {
    // 10 px wide: 2 bytes a row. Only pixel (0,0) and (9,1) are black.
    final m = MonoBitmap.fromRgba(10, 2, rgba(10, 2, (x, y) => (x == 0 && y == 0) || (x == 9 && y == 1)));
    expect(m.widthBytes, 2);
    expect(m.height, 2);
    expect(m.data, [0x7F, 0xFF, 0xFF, 0xBF]);
  });

  test('transparent pixels count as white, mid grey splits at the threshold', () {
    final p = Uint8List.fromList([0, 0, 0, 0, 100, 100, 100, 255, 200, 200, 200, 255]);
    final m = MonoBitmap.fromRgba(3, 1, p);
    expect(m.data, [0xBF]); // only the 100-grey pixel (x=1) is black
  });

  test('label job: size and gap once, then one CLS/BITMAP/PRINT per page', () {
    final page = MonoBitmap.fromRgba(16, 2, rgba(16, 2, (x, y) => true));
    final job = tsplJob([page, page], widthMm: 72, heightMm: 60, gapMm: 3);
    final text = latin1.decode(job);
    expect(text, startsWith('SIZE 72 mm,60 mm\r\nGAP 3 mm,0 mm\r\nDENSITY 10\r\nDIRECTION 0\r\nREFERENCE 0,0\r\n'));
    expect('CLS\r\n'.allMatches(text).length, 2);
    expect('PRINT 1,1\r\n'.allMatches(text).length, 2);
    final header = utf8.encode('BITMAP 0,0,2,2,0,');
    final at = _indexOf(job, header);
    expect(at, greaterThan(0));
    expect(job.sublist(at + header.length, at + header.length + 4), [0, 0, 0, 0]);
  });

  test('upside down flips the page for printers that feed the other way', () {
    final job = tsplJob(
      [MonoBitmap.fromRgba(8, 1, rgba(8, 1, (x, y) => false))],
      widthMm: 72,
      heightMm: 60,
      gapMm: 3,
      upsideDown: true,
    );
    expect(latin1.decode(job), contains('DIRECTION 1\r\n'));
  });
}

int _indexOf(List<int> hay, List<int> needle) {
  for (var i = 0; i <= hay.length - needle.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length && ok; j++) {
      ok = hay[i + j] == needle[j];
    }
    if (ok) return i;
  }
  return -1;
}
