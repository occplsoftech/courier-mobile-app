import 'dart:convert';
import 'dart:typed_data';

/// A 1-bit page as TSPL's BITMAP command takes it: rows of whole bytes, most significant bit
/// first, a 0 bit printed black and a 1 bit left white.
class MonoBitmap {
  const MonoBitmap(this.widthBytes, this.height, this.data);

  /// Thresholds RGBA [pixels] ([width] × [height]). Darker than [threshold] prints black;
  /// transparent prints white.
  factory MonoBitmap.fromRgba(int width, int height, Uint8List pixels, {int threshold = 128}) {
    final widthBytes = (width + 7) >> 3;
    final data = Uint8List(widthBytes * height)..fillRange(0, widthBytes * height, 0xFF);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        final luma = (pixels[i] * 299 + pixels[i + 1] * 587 + pixels[i + 2] * 114) ~/ 1000;
        if (pixels[i + 3] >= 128 && luma < threshold) {
          data[y * widthBytes + (x >> 3)] &= ~(0x80 >> (x & 7));
        }
      }
    }
    return MonoBitmap(widthBytes, height, data);
  }

  final int widthBytes;
  final int height;
  final Uint8List data;
}

/// One TSPL job printing each of [pages] on its own label of [widthMm] × [heightMm] with a
/// [gapMm] gap. [upsideDown] turns the print around for printers that feed the other way.
Uint8List tsplJob(
  List<MonoBitmap> pages, {
  required num widthMm,
  required num heightMm,
  required num gapMm,
  bool upsideDown = false,
}) {
  final out = BytesBuilder(copy: false);
  void cmd(String s) => out.add(latin1.encode('$s\r\n'));
  cmd('SIZE $widthMm mm,$heightMm mm');
  cmd('GAP $gapMm mm,0 mm');
  // A little darker than the usual default of 8, so small text prints solid.
  cmd('DENSITY 10');
  cmd('DIRECTION ${upsideDown ? 1 : 0}');
  cmd('REFERENCE 0,0');
  for (final p in pages) {
    cmd('CLS');
    out.add(latin1.encode('BITMAP 0,0,${p.widthBytes},${p.height},0,'));
    out.add(p.data);
    cmd('');
    cmd('PRINT 1,1');
  }
  return out.toBytes();
}
