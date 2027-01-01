import 'dart:async';
import 'dart:io';

import 'package:branch_ops/router.dart';

import 'package:branch_ops/core/platform.dart';
import 'package:branch_ops/features/documents/document_page.dart';
import 'package:branch_ops/features/documents/pdf_documents.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ShipmentCopyData data({String? mode = 'PAID'}) => ShipmentCopyData(
    letterhead: const Letterhead(
      name: 'Test Couriers',
      address: '12 MG Road, Pune 411001',
      gstNumber: '27ABCDE1234F1Z5',
      mobile: '9800000000',
    ),
    shipmentNumber: 'DKT-9001',
    trackingNumber: 'AWB123',
    packages: 2,
    bookingDate: DateTime(2026, 11, 28),
    fromLabel: 'Pune Shivajinagar',
    toLabel: 'Satara',
    senderName: 'Asha Traders',
    senderAddress: '12 Market Road, Pune',
    senderContact: '9876543210',
    receiverName: 'Ravi Kumar',
    receiverAddress: '4 Station Road, Satara',
    receiverContact: '9123456780',
    actualWeight: 10,
    chargeableWeight: 14.4,
    length: 40,
    width: 30,
    height: 30,
    invoiceValue: 1500,
    declaredValue: 1500,
    paymentMode: mode,
    totalCharges: 501.5,
    gst: 30,
    netTotal: 531.5,
    remarks: 'Handle with care',
    bookedBy: 'Shubham',
  );

  Future<pw.ThemeData> theme() async => pdfTheme(
    await rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
    await rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
  );

  test('shipment copy: one A4 page with customer, POD and office copies', () async {
    final bytes = await buildShipmentCopy(data(), await theme());
    final text = String.fromCharCodes(bytes);
    expect(text.startsWith('%PDF'), isTrue);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(text), hasLength(1));
    expect(shipmentCopyLabels, ['CUSTOMER COPY', 'POD COPY', 'OFFICE COPY']);
    final out = Platform.environment['SHIPMENT_COPY_OUT'];
    if (out != null) File(out).writeAsBytesSync(bytes);
  });

  test('credit and to-pay copies build too', () async {
    for (final mode in ['CREDIT', 'TO PAY', null]) {
      expect(await buildShipmentCopy(data(mode: mode), await theme()), isNotEmpty);
    }
  });

  testWidgets('track result offers Shipment copy and Print labels', (t) async {
    final c = await pumpSignedInApp(t, (r) async {
      if (r.path == '/api/v1/shipments/track/AWB123') {
        return (
          status: 200,
          body: ok({'id': 'shp-1', 'shipmentNumber': 'DKT-9001', 'trackingNumber': 'AWB123', 'status': 'BOOKED'}),
        );
      }
      return (status: 200, body: ok(null));
    });
    unawaited(c.read(routerProvider).push('/track?awb=AWB123'));
    await t.pumpAndSettle();

    expect(find.text('Shipment copy'), findsOneWidget);
    expect(find.text('Print labels'), findsOneWidget);
  });

  for (final browser in [false, true]) {
    testWidgets('Print labels: ${browser ? 'browser' : 'phone'} asks the size, then offers to choose labels', (
      t,
    ) async {
      final c = await pumpSignedInApp(t, overrides: [runsInBrowserProvider.overrideWithValue(browser)], (r) async {
        final shipment = {
          'id': 'shp-1',
          'shipmentNumber': 'DKT-9001',
          'trackingNumber': 'AWB123',
          'status': 'BOOKED',
          'numberOfPackages': 3,
        };
        return (status: 200, body: ok(r.path == '/api/v1/shipments/track/AWB123' ? shipment : null));
      });
      unawaited(c.read(routerProvider).push('/track?awb=AWB123'));
      await t.pumpAndSettle();
      await t.tap(find.text('Print labels'));
      await t.pumpAndSettle();
      for (final size in LabelSize.values) {
        expect(find.text(size.title), findsOneWidget);
      }
      expect(find.text('Sticker, Bluetooth label printer'), browser ? findsNothing : findsNWidgets(3));
      await t.tap(find.text('72 × 60 mm'));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final page = t.widget<DocumentPage>(find.byType(DocumentPage));
      expect((page.labels, page.packages, page.bluetooth), (LabelSize.thermal72x60, 3, !browser));
      expect(find.text('All 3 labels'), findsOneWidget);
      expect(find.text('Choose labels'), findsOneWidget);
    });
  }
}
