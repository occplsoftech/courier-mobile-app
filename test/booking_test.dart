import 'dart:async';
import 'dart:ui' as ui;

import 'package:branch_ops/app.dart';
import 'package:branch_ops/features/masters/data/masters.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/booking/application/booking_draft.dart';
import 'package:branch_ops/features/booking/presentation/booking_page.dart';
import 'package:branch_ops/features/booking/data/booking_repository.dart';
import 'package:branch_ops/features/booking/data/party_text.dart';
import 'package:branch_ops/features/booking/presentation/photo_details.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:branch_ops/core/platform.dart';

import 'support/fakes.dart';

const _ready = BookingDraft(
  senderName: 'Asha Traders',
  senderContact: '9876543210',
  senderAddress: '12 Market Road, Pune',
  receiverName: 'Ravi Kumar',
  receiverContact: '9123456780',
  receiverAddress: '4 Station Road, Satara',
  pickupPincode: '411001',
  deliveryPincode: '415001',
  items: [ItemDraft(name: 'Carton', quantity: 2, weight: 10, length: 40, width: 30, height: 30, declaredValue: 1500)],
  serviceTypeId: 'svc-1',
  paymentModeId: 'pay-1',
);

ui.Image _testImage(int w, int h) {
  final r = ui.PictureRecorder();
  Canvas(r).drawColor(Colors.white, BlendMode.src);
  return r.endRecording().toImageSync(w, h);
}

void main() {
  group('server preview mapping', () {
    test('maps weights, charge lines, net amount and warnings as sent', () {
      final p = BookingPreview.fromJson({
        'actualWeight': 10,
        'volumetricWeight': 14.4,
        'chargeableWeight': 14.4,
        'destinationCityName': 'Satara',
        'weightSlabLabel': '10-20 kg',
        'ratePerKg': 30,
        'ewayBillRequired': true,
        'walletSufficient': false,
        'walletAvailable': 100,
        'charges': {
          'freight': 432,
          'fuelCharge': 20,
          'applicableChargeLines': [
            {'chargeName': 'Hamali', 'amount': 15},
          ],
          'gstAmount': 84.06,
          'roundOff': -0.06,
          'netAmount': 551,
        },
      });
      expect(p.chargeableWeight, 14.4);
      expect(p.slab, '10-20 kg');
      expect(p.charges.lines.map((l) => l.label), ['Freight', 'Fuel', 'Hamali']);
      expect(p.charges.adjustments.map((l) => l.label), ['GST', 'Round off']);
      expect(p.charges.netAmount, 551, reason: 'net amount from the server, never summed in the app');
      expect(p.ewayBillRequired, isTrue);
      expect(p.walletSufficient, isFalse);
      expect(p.walletAvailable, 100);
    });

    test('walletSufficient stays null when the mode does not collect at booking', () {
      final p = BookingPreview.fromJson({
        'charges': {'netAmount': 1},
      });
      expect(p.walletSufficient, isNull);
      expect(p.ewayBillRequired, isFalse);
    });
  });

  group('create request', () {
    test('carries the inputs only, never a price or AWB', () {
      final body = _ready.toCreateRequest('branch-1');

      expect(body['bookingBranchId'], 'branch-1');
      expect(body['numberOfPackages'], 2, reason: 'defaults to item quantity total');
      expect(body['declaredValue'], 1500);
      expect(body['deliveryType'], 'DOOR');
      expect((body['items'] as List).single['quantity'], 2);
      for (final k in ['netAmount', 'freight', 'trackingNumber', 'chargeableWeight']) {
        expect(body.containsKey(k), isFalse, reason: '$k must come from the server');
      }
      expect(body.containsKey('ewayBill'), isFalse);
    });

    test('booked at: Hub by default, Customer when chosen', () {
      expect(_ready.bookedAt, 'HUB');
      expect(_ready.toCreateRequest('b')['bookedAt'], 'HUB');
      expect(_ready.copyWith(bookedAt: 'CUSTOMER').toCreateRequest('b')['bookedAt'], 'CUSTOMER');
    });

    test('extra charges are sent for the server to price; door charge only for door delivery', () {
      final d = _ready.copyWith(
        otherCharges: 50,
        odaChargeOverride: 120,
        doorDeliveryCharge: 40,
        insuranceApplicable: true,
        appointmentDelivery: true,
        appointmentDate: DateTime(2026, 10, 30),
        appointmentTimeSlot: ' 10 AM - 1 PM ',
        appointmentDeliveryCharge: 75,
      );
      final body = d.toCreateRequest('b');
      expect(body['otherCharges'], 50);
      expect(body['odaCharge'], 120);
      expect(body['doorDeliveryCharge'], 40);
      expect(body['insuranceApplicable'], true);
      expect(body['appointmentDate'], '2026-10-30');
      expect(body['appointmentTimeSlot'], '10 AM - 1 PM');
      expect(body['appointmentDeliveryCharge'], 75);
      expect(d.copyWith(deliveryType: 'OFFICE').toCreateRequest('b')['doorDeliveryCharge'], isNull);
      expect(d.copyWith(appointmentDelivery: false).toCreateRequest('b')['appointmentDeliveryCharge'], isNull);
      expect(d.hasExtraCharges, isTrue);
      expect(_ready.hasExtraCharges, isFalse);
    });

    test('two or more packages: count is the total quantity and invoice value the sum of declared values', () {
      final d = _ready.copyWith(
        numberOfPackages: 9,
        invoiceValue: 1,
        items: [
          const ItemDraft(quantity: 2, weight: 4, declaredValue: 1500),
          const ItemDraft(quantity: 3, weight: 6, declaredValue: 2500),
        ],
      );
      final body = d.toCreateRequest('b');
      expect(d.multiPackage, isTrue);
      expect(body['numberOfPackages'], 5, reason: 'typed count ignored');
      expect(body['invoiceValue'], 4000, reason: 'typed invoice value ignored');
      expect(d.ewayBillNeeded(4000), isTrue);
      expect(
        _ready.copyWith(invoiceValue: 700).toCreateRequest('b')['invoiceValue'],
        700,
        reason: 'one package: typed',
      );
    });

    test('adds the E-Way Bill block once an invoice number is entered', () {
      final body = _ready.copyWith(invoiceValue: 60000, ewayInvoiceNumber: 'INV-9').toCreateRequest('b');
      expect((body['ewayBill'] as Map)['invoiceNumber'], 'INV-9');
      expect(_ready.copyWith(invoiceValue: 60000).ewayBillNeeded(50000), isTrue);
      expect(_ready.copyWith(invoiceValue: 100).ewayBillNeeded(50000), isFalse);
    });
  });

  group('booking screen', () {
    late List<RequestOptions> creates;

    /// Payment mode of the booked shipment shp-1.
    String? bookedMode;
    late List<RequestOptions> previews;
    late List<RequestOptions> estimates;
    late List<RequestOptions> links;
    late List<RequestOptions> serviceChecks;
    var unserviceable = false;
    var keyReused = false;

    /// The signed-in branch (branch-1) is a hub.
    var hubBranch = false;

    Future<FakeResponse> server(RequestOptions r, {required bool timeoutOnCreate, bool oldServer = false}) async {
      switch (r.path) {
        case '/api/v1/auth/refresh':
          return (status: 200, body: ok(loginJson()));
        case '/api/v1/branches/directory':
          return (
            status: 200,
            body: ok({
              'content': [
                if (hubBranch)
                  {'id': 'branch-1', 'branchCode': 'HUB', 'branchName': 'Central Hub', 'branchType': 'HUB'},
              ],
            }),
          );
        case '/api/v1/master/service-types':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'svc-1', 'code': 'STD', 'name': 'Standard'},
                {'id': 'svc-2', 'code': 'AIR', 'name': 'Air'},
                {'id': 'svc-3', 'code': 'EXP', 'name': 'Express'},
              ],
            }),
          );
        case '/api/v1/master/package-types':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'pkg-doc', 'code': 'DOC', 'name': 'Document'},
                {'id': 'pkg-non', 'code': 'NDOC', 'name': 'Non-Document'},
              ],
            }),
          );
        case '/api/v1/master/payment-modes':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'pay-1', 'code': 'PAID', 'name': 'Paid'},
                {'id': 'pay-2', 'code': 'COD', 'name': 'COD', 'cashOnDelivery': true},
                {'id': 'pay-3', 'code': 'TBB', 'name': 'Credit'},
              ],
            }),
          );
        case '/api/v1/company-settings':
          return (
            status: 200,
            body: ok({
              'shipment': {'defaultChargeableWeightKg': 15},
              'ewayBill': {'ewayBillMandatoryValue': 50000},
            }),
          );
        case '/api/v1/global-masters/pincodes':
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'pin-1', 'code': '415001'},
              ],
            }),
          );
        case '/api/v1/global-masters/pincodes/pin-1/areas':
          return (
            status: 200,
            body: ok([
              {'areaId': 'area-1', 'areaName': 'Satara City', 'cityName': 'Satara', 'primary': true},
            ]),
          );
        case '/api/v1/district-level-freight/calculate':
          estimates.add(r);
          return switch ((r.data as Map)['serviceTypeId']) {
            // No rate card for Air to this destination: left out of the modes.
            'svc-2' => (status: 422, body: errorBody('Rate card has no AIR rate to zone SATARA.')),
            'svc-3' => (
              status: 200,
              body: ok({'destinationCityName': 'Satara', 'totalFreight': 600, 'tatHours': 24, 'odaApplicable': false}),
            ),
            _ => (
              status: 200,
              body: ok({'destinationCityName': 'Satara', 'totalFreight': 420, 'tatHours': 72, 'odaApplicable': false}),
            ),
          };
        case '/api/v1/serviceability/check':
          serviceChecks.add(r);
          return (
            status: 200,
            body: ok(
              unserviceable
                  ? {'serviceable': false, 'message': 'Service unavailable: area Satara City is not served.'}
                  : {'serviceable': true, 'cityName': 'Satara'},
            ),
          );
        case '/api/v1/pricing/calculate':
          return (
            status: 200,
            body: ok({
              'chargeableWeight': 14.4,
              'chargeBreakup': {'freight': 400, 'fuelCharge': 20, 'netAmount': 500},
            }),
          );
        case '/api/v1/shipments/preview':
          previews.add(r);
          if (oldServer) {
            // No preview endpoint: POST is refused on /shipments/{id}.
            return (status: 405, body: errorBody('Method POST is not supported for this endpoint'));
          }
          return (
            status: 200,
            body: ok({
              'destinationCityName': 'Satara',
              'chargeableWeight': 14.4,
              'ewayBillRequired': false,
              'walletSufficient': null,
              'charges': {'freight': 400, 'fuelCharge': 20, 'odaCharge': 120, 'gstAmount': 30, 'netAmount': 500},
            }),
          );
        case '/api/v1/shipments' when r.method == 'POST':
          creates.add(r);
          if (keyReused) return (status: 409, body: errorBody('Key used', code: 'IDEMPOTENCY_KEY_REUSED'));
          if (timeoutOnCreate) throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
          return (
            status: 201,
            body: ok({'id': 'shp-1', 'shipmentNumber': 'BK-1', 'trackingNumber': 'AWB123', 'status': 'BOOKED'}),
          );
        case '/api/v1/shipments/shp-1':
          return (
            status: 200,
            body: ok({
              'id': 'shp-1',
              'shipmentNumber': 'BK-1',
              'trackingNumber': 'AWB123',
              'status': 'BOOKED',
              'paymentModeId': ?bookedMode,
            }),
          );
        case '/api/v1/shipments/shp-1/charges':
          return (status: 200, body: ok({'freight': 420, 'netAmount': 531.5}));
        case '/api/v1/pickups/pu-1/shipment':
          links.add(r);
          return (status: 200, body: ok({'id': 'pu-1'}));
        case '/api/v1/shipments/shp-1/history':
          return (status: 200, body: ok(<Object>[]));
        default:
          return (status: 200, body: ok(null));
      }
    }

    Future<ProviderContainer> openBooking(
      WidgetTester tester, {
      required bool timeoutOnCreate,
      bool oldServer = false,
      bool notServed = false,
      List<TextLine> photo = const [],
      bool inBrowser = false,
      bool atHub = false,
    }) async {
      hubBranch = atHub;
      creates = [];
      bookedMode = null;
      previews = [];
      estimates = [];
      links = [];
      serviceChecks = [];
      unserviceable = notServed;
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final adapter = FakeAdapter((r) => server(r, timeoutOnCreate: timeoutOnCreate, oldServer: oldServer));
      Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
      await tester.pumpWidget(
        ProviderScope(
          retry: (_, _) => null,
          overrides: [
            secureStoreProvider.overrideWithValue(MemoryStore()..values['refresh'] = 'saved'),
            bareDioProvider.overrideWith((ref) => dio()),
            dioProvider.overrideWith((ref) {
              final d = dio();
              d.interceptors.add(AuthInterceptor(d, () => ref.read(tokenSourceProvider)));
              return d;
            }),
            tokenSourceProvider.overrideWith((ref) => ref.watch(authControllerProvider.notifier)),
            photoPathProvider.overrideWithValue((_) async => 'photo.jpg'),
            photoImageProvider.overrideWithValue((_) async => _testImage(400, 300)),
            photoTextProvider.overrideWithValue((_) async => photo),
            bookingScannerProvider.overrideWithValue((_) async => ' dkt-7788 '),
            runsInBrowserProvider.overrideWithValue(inBrowser),
          ],
          child: const BranchOpsApp(),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
      container.read(bookingDraftProvider.notifier).update((_) => _ready);
      unawaited(container.read(routerProvider).push('/bookings/new'));
      await tester.pumpAndSettle();
      return container;
    }

    /// Shipment (destination + packages) → Charges → Parties → Summary.
    Future<void> goToReview(WidgetTester tester) async {
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
      }
      // The summary is long: scroll so the charges card and Confirm are built.
      await tester.dragUntilVisible(
        find.text('Confirm booking'),
        find.byType(ListView).hitTestable().first,
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('walks the steps, shows server preview, books once and shows the server AWB', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await goToReview(tester);

      expect(find.text('Server price'), findsOneWidget);
      expect(find.textContaining('Satara · Chargeable'), findsOneWidget);
      expect(find.text('Net amount'), findsOneWidget);
      expect(find.text('₹500.00'), findsOneWidget);
      expect(find.text('CONSIGNOR'), findsOneWidget, reason: 'parties side by side, as on the shipment copy');
      expect(find.text('CONSIGNEE'), findsOneWidget);
      expect(find.text('Auto-generate'), findsOneWidget, reason: 'blank shipment number');
      expect(find.text('14.4 kg'), findsWidgets, reason: 'chargeable weight tile');
      expect(previews, isNotEmpty);
      expect((previews.first.data as Map)['bookingBranchId'], isNotNull, reason: 'preview sends the booking body');
      expect((previews.first.data as Map)['senderName'], 'Preview', reason: 'charges come before parties');
      expect(find.textContaining('wallet is short'), findsNothing);

      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect(creates, hasLength(1));
      final body = creates.single.data as Map<String, dynamic>;
      expect(body['destinationAreaId'], 'area-1', reason: 'primary area picked by default');
      expect(body['manualShipmentNumber'], isNull, reason: 'Auto: the server numbers it');
      expect(find.text('BK-1'), findsOneWidget);
      expect(find.text('AWB123'), findsNothing, reason: 'only the shipment number is shown');
      expect(find.textContaining('₹531.50'), findsOneWidget);
      expect(find.text('Shipment copy'), findsOneWidget, reason: 'print the web Shipment Copy right after booking');
      expect(find.text('Print labels'), findsOneWidget);
      expect(container.read(bookingDraftProvider).senderName, isEmpty, reason: 'draft cleared after booking');
    });

    testWidgets('at a hub: Booked at Hub by default, Customer can be chosen and is booked', (tester) async {
      await openBooking(tester, timeoutOnCreate: false, atHub: true);
      expect(find.text('BOOKED AT'), findsOneWidget);
      expect(tester.widget<SegmentedButton<String>>(find.byKey(const ValueKey('booked-at'))).selected, {'HUB'});
      await tester.ensureVisible(find.byKey(const ValueKey('booked-at')));
      await tester.tap(find.text('Customer'));
      await tester.pumpAndSettle();
      await goToReview(tester);
      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();
      expect((creates.single.data as Map)['bookedAt'], 'CUSTOMER');
    });

    testWidgets('not a hub: no Booked at choice, booked at Hub', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      // A draft left from a hub session must not book a branch parcel at the customer.
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(bookedAt: 'CUSTOMER'));
      await tester.pumpAndSettle();
      expect(find.text('BOOKED AT'), findsNothing);
      await goToReview(tester);
      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();
      expect((creates.single.data as Map)['bookedAt'], 'HUB');
    });

    testWidgets('booked screen shows no amount for a credit (TBB) shipment', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      bookedMode = 'pay-3';
      await container.read(paymentModesProvider.future);
      unawaited(container.read(routerProvider).push('/bookings/done/shp-1'));
      await tester.pumpAndSettle();

      expect(find.text('BK-1'), findsOneWidget);
      expect(find.textContaining('Net amount'), findsNothing);
      expect(find.textContaining('₹531.50'), findsNothing);
    });

    testWidgets('server without the preview endpoint: estimate from the old previews, booking still works', (
      tester,
    ) async {
      await openBooking(tester, timeoutOnCreate: false, oldServer: true);
      await goToReview(tester);

      expect(find.text('Estimate'), findsOneWidget);
      final weight =
          (estimates.where((r) => (r.data as Map)['serviceTypeId'] == 'svc-1').last.data as Map)['chargeableWeight']
              as num;
      // Without these the server skips the cash rate card and asks for District Level Freight.
      final std = estimates.where((r) => (r.data as Map)['serviceTypeId'] == 'svc-1').last.data as Map;
      expect(std['packageTypeId'], 'pkg-non');
      expect(std['originPincode'], isNotNull);
      expect(weight, lessThan(15), reason: 'the server no longer bills the company minimum weight');
      expect(find.text('₹420.00'), findsOneWidget, reason: 'freight from District Level Freight');
      expect(find.text('Net amount'), findsNothing, reason: 'no client-side total');
      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect(creates, hasLength(1));
      expect(find.text('BK-1'), findsOneWidget);
      expect(find.text('AWB123'), findsNothing, reason: 'only the shipment number is shown');
    });

    testWidgets('booking a vendor pickup links the new shipment back to it', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(pickupId: 'pu-1', pickupNo: 'PU-1'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Booking pickup PU-1'), findsOneWidget);
      await goToReview(tester);
      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect(creates, hasLength(1));
      expect(links.single.path, '/api/v1/pickups/pu-1/shipment');
      expect(links.single.data, {'shipmentId': 'shp-1', 'shipmentNo': 'BK-1'});
      expect(find.text('BK-1'), findsOneWidget);
      expect(find.text('AWB123'), findsNothing, reason: 'only the shipment number is shown');
      expect(container.read(bookingDraftProvider).pickupId, isNull, reason: 'cleared with the draft');
    });

    testWidgets('typed shipment number is used; blank one is left to the server', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      expect(find.text('Leave blank to auto-generate'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('manualShipmentNumber')), ' DKT-9001 ');
      await tester.pumpAndSettle();
      await goToReview(tester);
      expect((previews.last.data as Map)['manualShipmentNumber'], 'DKT-9001', reason: 'preview checks it early');

      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect((creates.single.data as Map)['manualShipmentNumber'], 'DKT-9001');
      expect(container.read(bookingDraftProvider).manualShipmentNumber, isEmpty, reason: 'cleared with the draft');
    });

    testWidgets('timeout on booking warns about duplicates, keeps the draft, does not retry', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: true);
      await goToReview(tester);

      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect(find.text('Booking not confirmed'), findsOneWidget);
      expect(creates, hasLength(1));
      expect(container.read(bookingDraftProvider).senderName, 'Asha Traders');

      // Booked again from the same form: the same request key, so the server does not book it twice.
      await tester.tap(find.text('Stay here'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();
      final keys = creates.map((r) => r.headers['Idempotency-Key']).toList();
      expect(keys.first, matches(RegExp(r'^[A-Za-z0-9_-]{16,80}$')));
      expect(keys, [keys.first, keys.first]);

      final drafts = container.read(bookingDraftProvider.notifier);
      drafts.reset();
      expect(drafts.requestKey, isNot(keys.first), reason: 'a new booking gets a new key');
    });

    testWidgets('changed after a lost answer, but the first try was saved: says so, then allows a new one', (
      tester,
    ) async {
      await openBooking(tester, timeoutOnCreate: false);
      keyReused = true;
      await goToReview(tester);

      await tester.ensureVisible(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();

      expect(find.text('Already booked'), findsOneWidget);
      await tester.tap(find.text('Stay here'));
      await tester.pumpAndSettle();
      keyReused = false;
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();
      expect(creates.last.headers['Idempotency-Key'], isNot(creates.first.headers['Idempotency-Key']));
    });

    testWidgets('charges show on step 2, before sender and receiver; typing names does not re-price', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Server price'), findsOneWidget);
      expect(find.text('₹500.00'), findsOneWidget);
      final before = previews.length;

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(receiverName: 'Someone Else'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.dragUntilVisible(
        find.text('Confirm booking'),
        find.byType(ListView).hitTestable().first,
        const Offset(0, -300),
      );

      expect(find.text('Confirm booking'), findsOneWidget);
      expect(previews.length, before, reason: 'summary reuses the charges step price check');
    });

    testWidgets('service type and payment mode are selected by default', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(serviceTypeId: null, paymentModeId: null));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      final d = container.read(bookingDraftProvider);
      expect(d.serviceTypeId, 'svc-1');
      expect(d.paymentModeId, 'pay-1', reason: 'PAID mode preferred');
      expect(find.text('STANDARD'), findsOneWidget);
      expect(find.text('Paid'), findsOneWidget);
      expect(find.text('Server price'), findsOneWidget, reason: 'charges load without picking anything');
    });

    testWidgets('a parcel is priced as Non-Document, so the cash or customer rate card applies', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      expect(container.read(bookingDraftProvider).packageTypeId, 'pkg-non');
      expect((previews.last.data as Map)['packageTypeId'], 'pkg-non');
    });

    testWidgets('choosing Document prices and books as Document', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      expect(find.byType(DropdownButtonFormField<String>), findsNothing, reason: 'buttons, as on the web');
      await tester.tap(find.text('Document'));
      await tester.pumpAndSettle();

      expect(container.read(bookingDraftProvider).packageTypeId, 'pkg-doc');
      expect((previews.last.data as Map)['packageTypeId'], 'pkg-doc');
    });

    testWidgets('COD asks for the amount the rider collects, then prices and books with it', (tester) async {
      await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      final cod = find.widgetWithText(TextField, 'COD amount to collect (₹)');
      expect(cod, findsNothing, reason: 'Paid collects nothing at the door');

      await tester.tap(find.widgetWithText(ChoiceChip, 'COD'));
      await tester.pumpAndSettle();
      expect(cod, findsOneWidget);
      expect(find.text('Enter the COD amount to see charges.'), findsOneWidget);
      expect(
        previews.where((r) => (r.data as Map)['paymentModeId'] == 'pay-2'),
        isEmpty,
        reason: 'the server refuses COD without an amount',
      );

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Enter the COD amount the rider collects.'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 10));
      expect(cod.hitTestable(), findsOneWidget, reason: 'still on the Charges step');

      await tester.enterText(cod, '1500');
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(cod.hitTestable(), findsNothing, reason: 'Next right after typing uses the typed amount');
      expect((previews.last.data as Map)['codAmount'], 1500);

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('COD: the rider collects ₹1,500.00 from the receiver.'), findsOneWidget);
      await tester.tap(find.text('Confirm booking'));
      await tester.pumpAndSettle();
      expect(find.textContaining('collects ₹1,500.00'), findsNWidgets(2), reason: 'summary and confirmation');
      await tester.tap(find.text('Book'));
      await tester.pumpAndSettle();
      final body = creates.single.data as Map<String, dynamic>;
      expect(body['paymentModeId'], 'pay-2');
      expect(body['codAmount'], 1500);
    });

    testWidgets('ODA applied by the server shows in the ODA box and can be changed; GST in the bill', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      final oda = find.widgetWithText(TextField, 'ODA (₹)');
      await tester.dragUntilVisible(oda, find.byType(ListView).hitTestable().first, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(oda).controller!.text, '120', reason: 'server ODA prefilled');
      expect(find.text('GST'), findsOneWidget);
      expect(find.text('₹30.00'), findsOneWidget);
      expect(container.read(bookingDraftProvider).odaChargeOverride, isNull, reason: 'not an override until edited');

      await tester.enterText(oda, '80');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
      expect(container.read(bookingDraftProvider).odaChargeOverride, 80);
      expect((previews.last.data as Map)['odaCharge'], 80, reason: 'edited ODA is sent for the server to price');
    });

    testWidgets('in the browser there is no Fill from photo (the phone reads the text)', (tester) async {
      await openBooking(tester, timeoutOnCreate: false, inBrowser: true);
      expect(find.text('Destination'), findsOneWidget, reason: 'on the first step');
      expect(find.text('Fill from photo (optional)'), findsNothing);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Sender (consignor)'), findsOneWidget, reason: 'on the parties step');
      expect(find.text('From photo'), findsNothing);
    });

    testWidgets('receiver photo: details are checked, corrected and filled; new pincode goes back to the area', (
      tester,
    ) async {
      final container = await openBooking(
        tester,
        timeoutOnCreate: false,
        photo: const [TextLine('Sai Medicals'), TextLine('Shop 4, Station Road'), TextLine('Karad 415110')],
      );
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text('From photo').last);
      await tester.tap(find.text('From photo').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Take photo'));
      await tester.pumpAndSettle();
      expect(find.text('Crop photo'), findsOneWidget);
      await tester.tap(find.text('Retake'));
      await tester.pumpAndSettle();
      expect(find.text('Crop photo'), findsOneWidget, reason: 'a new photo is shown again');
      await tester.tap(find.text('Read details'));
      await tester.pumpAndSettle();

      expect(find.text('Check receiver details'), findsOneWidget);
      expect(find.text('Not found in the photo'), findsOneWidget, reason: 'no mobile number in it');
      expect(
        container.read(bookingDraftProvider).receiverName,
        'Ravi Kumar',
        reason: 'nothing filled before the check',
      );
      await tester.enterText(find.widgetWithText(TextFormField, 'Sai Medicals'), 'Sai Medical Stores');
      await tester.tap(find.text('Use details'));
      await tester.pumpAndSettle();

      final d = container.read(bookingDraftProvider);
      expect(d.receiverName, 'Sai Medical Stores');
      expect(d.receiverContact, '9123456780', reason: 'kept when the photo has none');
      expect(d.receiverAddress, 'Shop 4, Station Road, Karad');
      expect(d.deliveryPincode, '415110');
      expect(d.senderName, 'Asha Traders');
      expect(find.text('Fill from photo (optional)').hitTestable(), findsOneWidget, reason: 'area must be rechecked');
    });

    testWidgets('unreadable photo changes nothing; a From / To photo fills both sides', (tester) async {
      final photo = <TextLine>[];
      final container = await openBooking(tester, timeoutOnCreate: false, photo: photo);
      Future<void> shoot() async {
        await tester.ensureVisible(find.widgetWithText(OutlinedButton, 'Sender'));
        await tester.tap(find.widgetWithText(OutlinedButton, 'Sender'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Choose from gallery'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Read details'));
        await tester.pumpAndSettle();
      }

      await shoot();
      expect(find.textContaining('No details could be read'), findsOneWidget);
      expect(container.read(bookingDraftProvider).senderName, 'Asha Traders');

      photo.addAll(const [
        TextLine('From: Patil Agro'),
        TextLine('Kolhapur 416001'),
        TextLine('To: Om Textiles'),
        TextLine('Pune 411030'),
      ]);
      await shoot();
      expect(find.text('Check sender details'), findsOneWidget);
      await tester.tap(find.text('Use details'));
      await tester.pumpAndSettle();
      expect(find.text('Check receiver details'), findsOneWidget);
      await tester.tap(find.text('Use details'));
      await tester.pumpAndSettle();
      final d = container.read(bookingDraftProvider);
      expect((d.senderName, d.pickupPincode), ('Patil Agro', '416001'));
      expect((d.receiverName, d.deliveryPincode), ('Om Textiles', '411030'));
    });

    testWidgets('modes of dispatch: only the ones priced for this destination, cheapest first, with rate and days', (
      tester,
    ) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(serviceTypeId: null));
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      expect(find.text('STANDARD'), findsOneWidget);
      expect(find.text('EXPRESS'), findsOneWidget);
      expect(find.text('AIR'), findsNothing, reason: 'no rate to this destination: left out, as on the web');
      expect(
        tester.getTopLeft(find.text('STANDARD')).dy < tester.getTopLeft(find.text('EXPRESS')).dy,
        isTrue,
        reason: 'cheapest first',
      );
      expect(find.text('Rate ₹420'), findsOneWidget);
      expect(find.text('3 days'), findsOneWidget);
      expect(container.read(bookingDraftProvider).serviceTypeId, 'svc-1', reason: 'the cheapest is chosen');

      await tester.tap(find.text('EXPRESS'));
      await tester.pumpAndSettle();
      expect(container.read(bookingDraftProvider).serviceTypeId, 'svc-3');
      expect((previews.last.data as Map)['serviceTypeId'], 'svc-3');
    });

    testWidgets('serviceability is checked for the destination area; not serviceable stops the step', (tester) async {
      await openBooking(tester, timeoutOnCreate: false);
      expect(find.text('Serviceable · Satara'), findsOneWidget);
      final q = serviceChecks.last.queryParameters;
      expect(q['pincode'], '415001');
      expect(q['areaId'], 'area-1');
    });

    testWidgets('not serviceable: the server reason shows and Next stays on the step', (tester) async {
      await openBooking(tester, timeoutOnCreate: false, notServed: true);
      expect(find.text('Service unavailable: area Satara City is not served.'), findsOneWidget);

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Server price'), findsNothing, reason: 'still on the Shipment step');
    });

    testWidgets('payment mode as buttons; a business customer books on the same screen with their mode', (
      tester,
    ) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ChoiceChip, 'Paid'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Credit'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Paid')).selected, isTrue);

      container
          .read(bookingDraftProvider.notifier)
          .update(
            (d) => d.copyWith(businessCustomerId: 'bc-1', businessCustomerName: 'Acme Ltd', paymentModeId: 'pay-3'),
          );
      await tester.pumpAndSettle();
      expect(find.textContaining('Acme Ltd'), findsWidgets);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Credit')).selected, isTrue);
      expect((previews.last.data as Map)['businessCustomerId'], 'bc-1');
    });

    testWidgets('shipment no. can be scanned from a pre-printed docket', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      container.read(bookingDraftProvider.notifier).update((d) => d.copyWith(manualShipmentNumber: ''));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Scan shipment no.'));
      await tester.pumpAndSettle();
      expect(find.text('DKT-7788'), findsOneWidget);
      expect(container.read(bookingDraftProvider).manualShipmentNumber, 'DKT-7788');
    });

    testWidgets('missing fields stop the first step', (tester) async {
      final container = await openBooking(tester, timeoutOnCreate: false);
      container.read(bookingDraftProvider.notifier).reset();
      container.read(routerProvider).pop();
      await tester.pumpAndSettle();
      unawaited(container.read(routerProvider).push('/bookings/new'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a 6-digit pincode'), findsWidgets, reason: 'destination is the first step');
      expect(find.text('Choose service type and payment mode to see charges.'), findsNothing);
    });
  });

  group('packageTypeFor', () {
    const types = [
      Option(id: 'n', code: 'NDOC', name: 'Non Document'),
      Option(id: 'd', code: 'DOC', name: 'Documents'),
    ];
    test('a parcel is the Non-Document type', () => expect(packageTypeFor(types, document: false), 'n'));
    test('a document is the Document type, not Non-Document', () => expect(packageTypeFor(types, document: true), 'd'));
    test('no such type: none', () => expect(packageTypeFor(const [], document: false), isNull));
    test('a company that calls it Parcel', () {
      const named = [
        Option(id: 'c', code: 'CGO', name: 'Cargo'),
        Option(id: 'd', code: 'DOC', name: 'Document'),
        Option(id: 'p', code: 'PCL', name: 'Parcel'),
      ];
      expect(packageTypeFor(named, document: false), 'p');
    });
    test('neither name: the first type that is not documents', () {
      const named = [Option(id: 'd', code: 'DOC', name: 'Document'), Option(id: 'b', code: 'BOX', name: 'Box')];
      expect(packageTypeFor(named, document: false), 'b');
    });
  });
}
