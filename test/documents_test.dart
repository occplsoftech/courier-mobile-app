import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:branch_ops/features/documents/pdf_documents.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  late pw.ThemeData theme;
  setUpAll(() {
    ByteData font(String f) => ByteData.view(File('assets/fonts/$f').readAsBytesSync().buffer);
    theme = pdfTheme(font('Roboto-Regular.ttf'), font('Roboto-Bold.ttf'));
  });

  const letterhead = Letterhead(name: 'Test Couriers', address: '1 Main Road, Pune', gstNumber: '27ABCDE1234F1Z5');

  bool isPdf(Uint8List b) => String.fromCharCodes(b.take(5)) == '%PDF-';
  int pages(Uint8List b) => RegExp(r'/Type\s*/Page[^s]').allMatches(String.fromCharCodes(b)).length;

  group('choosing labels', () {
    const d = LabelData(companyName: 'T', trackingNumber: 'AL1', shipmentNumber: 'PUN-1', packages: 20);

    test('A4 puts 8 labels on a sheet', () async {
      expect(pages(await buildLabels(d, theme, size: LabelSize.a4)), 3);
      expect(pages(await buildLabels(d, theme, size: LabelSize.a4, only: [18, 19, 20])), 1);
    });

    test('only the chosen labels are made; numbers outside the shipment are left out', () async {
      for (final size in LabelSize.values.where((s) => s != LabelSize.a4)) {
        expect(pages(await buildLabels(d, theme, size: size)), 20);
        expect(pages(await buildLabels(d, theme, size: size, only: [18, 19, 20, 21])), 3);
      }
    });
  });

  test('package id matches the web label scheme', () {
    expect(packageId('AL10041', 2), 'AL10041-002');
  });

  test('one label page per package', () async {
    final pdf = await buildLabels(
      const LabelData(
        companyName: 'Test Couriers',
        trackingNumber: 'AL10041',
        shipmentNumber: 'PUN-1',
        packages: 3,
        receiverName: 'Sai Medicals',
        toLabel: 'Satara',
        weight: 12.5,
        paymentMode: 'To Pay',
      ),
      theme,
    );
    expect(isPdf(pdf), isTrue);
    expect(pages(pdf), 3);
  });

  for (final (size, height) in [
    (LabelSize.thermal72x50, 50),
    (LabelSize.thermal72x60, 60),
    (LabelSize.thermal75x75, 75),
  ]) {
    test('${size.title} thermal labels: one sticker-sized page per package, long address still fits', () async {
      final pdf = await buildLabels(
        LabelData(
          companyName: 'Amazing Logistics Private Limited',
          trackingNumber: '26120000059',
          shipmentNumber: 'BR01-000026',
          packages: 3,
          bookingDate: DateTime(2026, 12, 21),
          receiverName: 'Diya Desai Enterprises and Sons Wholesale',
          receiverContact: '9114749731',
          receiverAddress:
              'Shop 12, Ganesh Market, Near Old Bus Stand, Main Road, Latur, Maharashtra, '
              'opposite the big temple with the long name that goes on and on',
          senderName: 'Sai Gupta',
          fromLabel: 'Pune Hub, Pune',
          toLabel: 'Latur Branch 03, Latur',
          toPincode: '413512',
          weight: 34.998,
          paymentMode: 'To Pay',
          serviceType: 'Surface Express',
        ),
        theme,
        size: size,
      );
      expect(isPdf(pdf), isTrue);
      expect(pages(pdf), 3);
      final box = RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)').firstMatch(String.fromCharCodes(pdf))!;
      expect(double.parse(box[1]!), closeTo(72 * PdfPageFormat.mm, 0.5));
      expect(double.parse(box[2]!), closeTo(height * PdfPageFormat.mm, 0.5));
    });
  }

  group('company logo on labels', () {
    int images(Uint8List b) => RegExp(r'/Subtype\s*/Image').allMatches(String.fromCharCodes(b)).length;
    LabelData data(Uint8List? logo, {int packages = 3}) => LabelData(
      companyName: 'Test Couriers',
      trackingNumber: 'AL1',
      shipmentNumber: 'PUN-1',
      packages: packages,
      logo: logo,
    );
    final logo = img.encodeJpg(img.Image(width: 60, height: 40)..clear(img.ColorRgb8(130, 10, 20)));

    for (final size in LabelSize.values) {
      test('${size.title}: drawn, and stored once for all packages', () async {
        final without = await buildLabels(data(null), theme, size: size);
        final withLogo = await buildLabels(data(logo), theme, size: size);
        final one = await buildLabels(data(logo, packages: 1), theme, size: size);
        expect(images(without), 0);
        expect(images(one), greaterThan(0));
        expect(images(withLogo), images(one));
        expect(pages(withLogo), size == LabelSize.a4 ? 1 : 3);
      });

      test('${size.title}: a logo that cannot be read still prints the label', () async {
        final pdf = await buildLabels(data(Uint8List.fromList([1, 2, 3])), theme, size: size);
        expect(pages(pdf), size == LabelSize.a4 ? 1 : 3);
        expect(images(pdf), 0);
      });
    }

    for (final size in [LabelSize.thermal72x50, LabelSize.thermal72x60, LabelSize.thermal75x75]) {
      test('${size.title}: the phone still prints under the taller header and a long address', () async {
        // Words drawn on the page: each is one TJ operator in the page's (deflated) content.
        Future<int> words(String phone) async {
          final pdf = await buildLabels(
            LabelData(
              companyName: 'Amazing Logistics Private Limited',
              trackingNumber: '26120000059',
              shipmentNumber: 'BR01-000026',
              packages: 1,
              receiverName: 'Diya Desai Enterprises',
              // On 72×50 the phone leads the address text, so a long address would hide the difference.
              receiverAddress: size == LabelSize.thermal72x50
                  ? null
                  : 'Shop 12, Ganesh Market, Near Old Bus Stand, Main Road, Latur, Maharashtra, ' * 3,
              receiverContact: phone,
              senderName: 'Sai Gupta',
              toLabel: 'Chhatrapati Sambhajinagar Main Branch 03, Chhatrapati Sambhajinagar',
              toPincode: '413512',
              logo: logo,
            ),
            theme,
            size: size,
          );
          final text = latin1.decode(pdf);
          var n = 0;
          for (final m in RegExp(r'stream\r?\n').allMatches(text)) {
            if (text.substring(m.start - 3, m.start) == 'end') continue;
            try {
              final body = zlib.decode(pdf.sublist(m.end, text.indexOf('endstream', m.end)));
              n += RegExp(r'\bTJ\b').allMatches(latin1.decode(body)).length;
            } catch (_) {} // not deflated
          }
          return n;
        }

        final one = await words('9114749731');
        expect(one, greaterThan(10));
        expect(await words('9114749731 / 9114749732'), one + 2);
      });
    }

    test('sticker logo: blank border cut off, every colour solid black, paper white', () {
      final src = img.Image(width: 100, height: 60)..clear(img.ColorRgb8(255, 255, 255));
      img.fillRect(src, x1: 20, y1: 10, x2: 39, y2: 29, color: img.ColorRgb8(192, 138, 48)); // gold
      img.fillRect(src, x1: 60, y1: 10, x2: 79, y2: 29, color: img.ColorRgb8(130, 10, 20)); // maroon
      final out = img.decodePng(labelLogo(img.encodePng(src), ink: true)!)!;
      expect((out.width, out.height), (60, 20));
      num luma(int x) => out.getPixel(x, 10).luminance;
      expect(luma(10), 0, reason: 'gold would print white on a thermal head');
      expect(luma(50), 0);
      expect(luma(30), 255);
    });

    test('a transparent logo sits on white paper', () {
      final src = img.Image(width: 30, height: 10, numChannels: 4);
      img.fillRect(src, x1: 0, y1: 0, x2: 9, y2: 9, color: img.ColorRgba8(130, 10, 20, 255));
      img.fillRect(src, x1: 20, y1: 0, x2: 29, y2: 9, color: img.ColorRgba8(130, 10, 20, 255));
      final out = img.decodePng(labelLogo(img.encodePng(src), ink: false)!)!;
      expect(out.getPixel(15, 5).luminance, 255);
      expect(out.getPixel(5, 5).r, 130, reason: 'colour kept on the 4x6 label');
    });

    test('a blank or unreadable logo is left out', () {
      final blank = img.Image(width: 10, height: 10)..clear(img.ColorRgb8(255, 255, 255));
      expect(labelLogo(img.encodePng(blank), ink: true), isNull);
      expect(labelLogo(Uint8List.fromList([9, 9]), ink: true), isNull);
    });
  });

  test('the barcode holds the AWB package id, the sticker shows the shipment number', () {
    const d = LabelData(companyName: 'T', trackingNumber: 'AL1', shipmentNumber: 'PUN-1', packages: 2);
    expect(labelBarcode(d, 2), 'AL1-002');
    expect(labelText(d, 2).shipmentNo, 'PUN-1');
    expect(labelText(d, 2).pkg, '2/2');
  });

  test('sample labels to look at (LABELS_OUT=folder)', () async {
    final out = Platform.environment['LABELS_OUT'];
    if (out == null) return;
    for (final size in LabelSize.values) {
      final pdf = await buildLabels(
        LabelData(
          companyName: 'Sample Logistics Pvt Ltd',
          trackingNumber: '26120000059',
          shipmentNumber: '717838',
          packages: 9,
          bookingDate: DateTime(2026, 12, 30),
          receiverName: 'Sample Medicals',
          receiverContact: '9000000000',
          receiverAddress: 'Shop 12, Sample Market, Near Bus Stand, Main Road, Satara, Maharashtra',
          senderName: 'Sample Traders',
          fromLabel: 'Pune Hub, Pune',
          toLabel: 'Satara',
          toPincode: '415001',
          weight: 34.5,
          paymentMode: 'To Pay',
          serviceType: 'Surface',
        ),
        theme,
        size: size,
      );
      File('$out/${size.name}.pdf').writeAsBytesSync(pdf);
    }
  });

  test('manifest, THC, DRS and POD render', () async {
    const rows = [
      SheetRow(
        shipmentNumber: 'PUN-1',
        trackingNumber: 'AL1',
        consignee: 'A',
        packages: 2,
        weight: 10,
        toPayAmount: 250,
      ),
      SheetRow(shipmentNumber: 'PUN-2', trackingNumber: 'AL2', consignee: 'B', packages: 1, weight: 4.5),
    ];
    final sheet = await buildSheet(
      theme: theme,
      letterhead: letterhead,
      isThc: false,
      number: 'LS-1',
      fromLabel: 'Pune',
      toLabel: 'Hub',
      rows: rows,
      generatedBy: 'Tester',
    );
    final thc = await buildSheet(
      theme: theme,
      letterhead: letterhead,
      isThc: true,
      number: 'LS-1',
      fromLabel: 'Pune',
      toLabel: 'Hub',
      rows: rows,
      vehicle: 'MH12 AB 1234',
      driver: 'Driver',
      expenses: const {'Fuel': 500, 'Toll': null},
      generatedBy: 'Tester',
    );
    final drs = await buildDrs(
      theme: theme,
      letterhead: letterhead,
      number: 'DRS-1',
      branchLabel: 'Pune',
      partner: 'Partner',
      runDate: DateTime(2026, 10, 23),
      rows: const [DrsDocRow(shipmentNumber: 'PUN-1', trackingNumber: 'AL1', collectAmount: 1250)],
      generatedBy: 'Tester',
    );
    final pod = await buildPod(
      theme: theme,
      letterhead: letterhead,
      trackingNumber: 'AL1',
      shipmentNumber: 'PUN-1',
      status: 'DELIVERED',
      generatedBy: 'Tester',
    );
    for (final pdf in [sheet, thc, drs, pod]) {
      expect(isPdf(pdf), isTrue);
      expect(pages(pdf), greaterThanOrEqualTo(1));
    }
  });

  test('many shipments flow onto more pages', () async {
    final pdf = await buildSheet(
      theme: theme,
      letterhead: letterhead,
      isThc: false,
      number: 'LS-2',
      fromLabel: 'Pune',
      toLabel: 'Hub',
      rows: [
        for (var i = 0; i < 80; i++) SheetRow(shipmentNumber: 'PUN-$i', trackingNumber: 'AL$i', packages: 1, weight: 1),
      ],
      generatedBy: 'Tester',
    );
    expect(pages(pdf), greaterThan(1));
  });
}
