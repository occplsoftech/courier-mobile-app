import 'dart:async';
import 'dart:ui' as ui;

import 'package:branch_ops/app.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/platform.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/auth/data/session.dart';
import 'package:branch_ops/features/booking/presentation/booking_page.dart';
import 'package:branch_ops/features/booking/presentation/quick_booking_page.dart';
import 'package:branch_ops/features/booking/data/party_text.dart';
import 'package:branch_ops/features/booking/presentation/photo_details.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

ui.Image _testImage(int w, int h) {
  final r = ui.PictureRecorder();
  Canvas(r).drawColor(Colors.white, BlendMode.src);
  return r.endRecording().toImageSync(w, h);
}

Session _session(List<String> roles, {List<String> permissions = const ['SHIPMENT_CREATE']}) =>
    Session.fromLoginResponse(loginJson(roles: roles, permissions: permissions));

void main() {
  group('who sees Quick booking (as on the web branch login)', () {
    test('managers and booking operators who can book', () {
      for (final role in [
        'COMPANY_ADMIN',
        'BRANCH_MANAGER',
        'HUB_MANAGER',
        'BOOKING_OPERATOR',
        'DELIVERY_OPERATOR',
        'DELIVERY_PERSON',
      ]) {
        expect(canQuickBook(_session([role])), isTrue, reason: role);
      }
    });

    test('not other roles, and not without the booking permission', () {
      expect(canQuickBook(_session(['DELIVERY_OPERATOR'], permissions: ['DELIVERY_READ'])), isFalse);
      expect(canQuickBook(_session(['ACCOUNTS'])), isFalse);
      expect(canQuickBook(_session(['BRANCH_MANAGER'], permissions: ['SHIPMENT_READ'])), isFalse);
      expect(canQuickBook(null), isFalse);
    });
  });

  group('quick booking screen', () {
    late List<RequestOptions> creates;
    late List<RequestOptions> rates;
    var noRates = false;

    /// The signed-in branch (branch-1) is a hub.
    var hubBranch = false;

    Future<FakeResponse> server(RequestOptions r) async {
      switch (r.path) {
        case '/api/v1/auth/refresh':
          return (status: 200, body: ok(loginJson(roles: ['BRANCH_MANAGER'])));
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
                {'id': 'pay-3', 'code': 'TBB', 'name': 'Credit'},
              ],
            }),
          );
        case '/api/v1/customers':
          return (
            status: 200,
            body: ok({
              'content': [
                {
                  'id': 'cust-1',
                  'customerCode': 'BC01',
                  'displayName': 'Acme Ltd',
                  'mobile': '+91 98000 00001',
                  'customerType': 'BUSINESS',
                },
              ],
            }),
          );
        case '/api/v1/customers/cust-1':
          return (
            status: 200,
            body: ok({
              'id': 'cust-1',
              'displayName': 'Acme Ltd',
              'mobile': '+91 98000 00001',
              'defaultPaymentMode': 'CREDIT',
              'billingAddressLine1': '5 Mill Road',
              'billingCity': 'Pune',
            }),
          );
        case '/api/v1/global-masters/pincodes':
          final code = r.queryParameters['search'];
          return (
            status: 200,
            body: ok({
              'content': [
                {'id': 'pin-$code', 'code': code},
              ],
            }),
          );
        case '/api/v1/global-masters/pincodes/pin-415001/areas':
          return (
            status: 200,
            body: ok([
              {'areaId': 'area-1', 'areaName': 'Satara City', 'cityName': 'Satara', 'primary': true},
            ]),
          );
        case '/api/v1/district-level-freight/calculate':
          rates.add(r);
          if (noRates) return (status: 422, body: errorBody('Rate card has no rate.'));
          return switch ((r.data as Map)['serviceTypeId']) {
            'svc-3' => (status: 200, body: ok({'totalFreight': 600, 'tatHours': 24})),
            _ => (status: 200, body: ok({'totalFreight': 420, 'tatHours': 72})),
          };
        case '/api/v1/serviceability/check':
          return (status: 200, body: ok({'serviceable': true, 'cityName': 'Satara'}));
        case '/api/v1/shipments' when r.method == 'POST':
          creates.add(r);
          final n = creates.length;
          return (
            status: 201,
            body: ok({'id': 'shp-$n', 'shipmentNumber': 'BK-$n', 'trackingNumber': 'AWB$n', 'status': 'BOOKED'}),
          );
        default:
          return (status: 200, body: ok(null));
      }
    }

    Future<void> open(
      WidgetTester tester, {
      bool rated = true,
      List<TextLine> photo = const [],
      bool inBrowser = false,
      bool atHub = false,
    }) async {
      hubBranch = atHub;
      creates = [];
      rates = [];
      noRates = !rated;
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final adapter = FakeAdapter(server);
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
            bookingScannerProvider.overrideWithValue((_) async => ' dkt-9 '),
            runsInBrowserProvider.overrideWithValue(inBrowser),
            photoPathProvider.overrideWithValue((_) async => 'photo.jpg'),
            photoImageProvider.overrideWithValue((_) async => _testImage(400, 300)),
            photoTextProvider.overrideWithValue((_) async => photo),
          ],
          child: const BranchOpsApp(),
        ),
      );
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
      unawaited(container.read(routerProvider).push('/bookings/quick'));
      await tester.pumpAndSettle();
    }

    Future<void> type(WidgetTester tester, String label, String text) async {
      final field = find.widgetWithText(TextField, label);
      await tester.ensureVisible(field);
      await tester.enterText(field, text);
      await tester.pumpAndSettle();
    }

    Future<void> tapText(WidgetTester tester, String text) async {
      await tester.ensureVisible(find.text(text).first);
      await tester.tap(find.text(text).first);
      await tester.pumpAndSettle();
    }

    Future<void> fillBatch(WidgetTester tester) async {
      await tapText(tester, 'Choose credit client');
      await tester.tap(find.text('Acme Ltd'));
      await tester.pumpAndSettle();
      await type(tester, 'Sender pincode', '411001');
    }

    Future<void> fillParcel(WidgetTester tester, {String grams = '2500'}) async {
      await type(tester, 'Pieces', '2');
      await type(tester, 'Weight (g)', grams);
      await type(tester, 'Consignee name', 'Ravi Kumar');
      await type(tester, 'Receiver pincode', '415001');
      await type(tester, 'Address', '4 Station Road');
      await type(tester, 'Phone', '9123456780');
      await type(tester, 'Declared value (₹)', '1500');
    }

    testWidgets('books a parcel To Be Billed to the client, as the web Quick Booking does', (tester) async {
      await open(tester);
      expect(find.text('Quick booking'), findsWidgets);
      await fillBatch(tester);
      // The consignor defaults to the client's name.
      expect(find.widgetWithText(TextField, 'Acme Ltd'), findsOneWidget);
      await fillParcel(tester);

      // Every service priced for the client, cheapest picked.
      await tester.ensureVisible(find.text('STANDARD'));
      expect(find.text('STANDARD'), findsOneWidget);
      expect(find.text('EXPRESS'), findsOneWidget);
      expect((rates.last.data as Map)['businessCustomerId'], 'cust-1');
      expect((rates.last.data as Map)['chargeableWeight'], 2.5);

      await tapText(tester, 'Book shipment');

      final body = creates.single.data as Map;
      expect(body['bookedVia'], 'QUICK');
      expect(body['bookedAt'], 'HUB', reason: 'not a hub: no choice, booked at the branch');
      expect(find.text('Customer'), findsNothing);
      expect(body['businessCustomerId'], 'cust-1');
      expect(body['paymentModeId'], 'pay-3', reason: 'To Be Billed');
      expect(body['codAmount'], isNull);
      expect(body['serviceTypeId'], 'svc-1');
      expect(body['packageTypeId'], 'pkg-non');
      expect(body['deliveryType'], 'DOOR');
      expect(body['remarks'], 'Quick Booking');
      expect(body['manualShipmentNumber'], isNull);
      expect(body['senderName'], 'Acme Ltd');
      expect(body['senderContact'], '9800000001');
      expect(body['senderAddress'], '5 Mill Road, Pune');
      expect(body['pickupPincode'], '411001');
      expect(body['deliveryPincode'], '415001');
      expect(body['destinationAreaId'], 'area-1');
      expect(body['receiverName'], 'Ravi Kumar');
      expect(body['receiverContact'], '9123456780');
      expect(body['numberOfPackages'], 2);
      expect(body['declaredValue'], 1500);
      final item = (body['items'] as List).single as Map;
      expect(item['itemName'], 'Parcel');
      expect(item['quantity'], 2);
      expect(item['weight'], 2.5);
      expect(creates.single.headers['Idempotency-Key'], isNotNull);

      // Booked: listed, the parcel cleared, the batch kept.
      expect(find.textContaining('BK-1'), findsWidgets);
      expect(find.text('1 parcel · 2.5 kg'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Ravi Kumar'), findsNothing);
      expect(find.widgetWithText(TextField, '411001'), findsOneWidget);
      expect(find.text('Acme Ltd'), findsWidgets);
    });

    testWidgets('at a hub: Booked at Hub by default; Customer is kept for the next parcel', (tester) async {
      await open(tester, atHub: true);
      await fillBatch(tester);
      expect(tester.widget<SegmentedButton<String>>(find.byKey(const ValueKey('booked-at'))).selected, {'HUB'});
      await tapText(tester, 'Customer');
      await fillParcel(tester);
      await tapText(tester, 'Book shipment');
      expect((creates.single.data as Map)['bookedAt'], 'CUSTOMER');

      await fillParcel(tester);
      await tapText(tester, 'Book shipment');
      expect(creates, hasLength(2));
      expect((creates.last.data as Map)['bookedAt'], 'CUSTOMER', reason: 'a batch from one customer');
    });

    testWidgets('an amount to collect goes with the booking, which stays To Be Billed', (tester) async {
      await open(tester);
      await fillBatch(tester);
      await fillParcel(tester);
      await type(tester, 'Amount to collect (₹)', '3500');
      await tapText(tester, 'Book shipment');

      final body = creates.single.data as Map;
      expect(body['codAmount'], 3500);
      expect(body['paymentModeId'], 'pay-3', reason: 'To Be Billed');
      // Cleared for the next parcel, so it is never collected twice.
      expect(find.widgetWithText(TextField, '3500'), findsNothing);
    });

    testWidgets('the next parcel is a new booking, with its own key', (tester) async {
      await open(tester);
      await fillBatch(tester);
      await fillParcel(tester);
      await tapText(tester, 'Book shipment');
      await fillParcel(tester, grams: '400');
      await tapText(tester, 'Book shipment');

      expect(creates, hasLength(2));
      expect(creates[0].headers['Idempotency-Key'], isNot(creates[1].headers['Idempotency-Key']));
      expect(((creates[1].data as Map)['items'] as List).single['weight'], 0.4);
      expect(find.text('2 parcels · 2.9 kg'), findsOneWidget);
    });

    testWidgets('a locked parcel field is kept for the next parcel', (tester) async {
      await open(tester);
      await fillBatch(tester);
      await fillParcel(tester);
      await tester.ensureVisible(find.byTooltip('Keep Consignee name for the next parcel'));
      await tester.tap(find.byTooltip('Keep Consignee name for the next parcel'));
      await tester.pumpAndSettle();
      await tapText(tester, 'Book shipment');

      expect(find.widgetWithText(TextField, 'Ravi Kumar'), findsOneWidget);
      expect(find.widgetWithText(TextField, '4 Station Road'), findsNothing);
    });

    testWidgets('Document books with the Document package type', (tester) async {
      await open(tester);
      await fillBatch(tester);
      await tapText(tester, 'Document');
      await fillParcel(tester);
      await tapText(tester, 'Book shipment');

      final body = creates.single.data as Map;
      expect(body['packageTypeId'], 'pkg-doc');
      expect(((body['items'] as List).single as Map)['itemName'], 'Document');
    });

    testWidgets('the shipment no. can be scanned from the label', (tester) async {
      await open(tester);
      await fillBatch(tester);
      await tester.ensureVisible(find.byTooltip('Scan shipment no.'));
      await tester.tap(find.byTooltip('Scan shipment no.'));
      await tester.pumpAndSettle();
      await fillParcel(tester);
      await tapText(tester, 'Book shipment');

      expect((creates.single.data as Map)['manualShipmentNumber'], 'DKT-9');
    });

    testWidgets('consignee details are filled from a photo of the address, after a check', (tester) async {
      await open(
        tester,
        photo: const [
          TextLine('Ravi Kumar'),
          TextLine('4 Station Road'),
          TextLine('Satara 415001'),
          TextLine('Mob 9123456780'),
        ],
      );
      await fillBatch(tester);
      await tapText(tester, 'Consignee from photo');
      await tester.tap(find.text('Take photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read details'));
      await tester.pumpAndSettle();
      expect(find.text('Check receiver details'), findsOneWidget);
      await tester.tap(find.text('Use details'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(TextField, 'Ravi Kumar'), findsOneWidget);
      expect(find.widgetWithText(TextField, '9123456780'), findsOneWidget);
      expect(find.widgetWithText(TextField, '415001'), findsOneWidget);

      await type(tester, 'Pieces', '1');
      await type(tester, 'Weight (g)', '500');
      await type(tester, 'Declared value (₹)', '800');
      await tapText(tester, 'Book shipment');

      final body = creates.single.data as Map;
      expect(body['receiverName'], 'Ravi Kumar');
      expect(body['receiverContact'], '9123456780');
      expect(body['deliveryPincode'], '415001');
      expect(body['destinationAreaId'], 'area-1');
      expect(body['receiverAddress'], contains('4 Station Road'));
    });

    testWidgets('in the browser there is no photo reading, so no Consignee from photo', (tester) async {
      await open(tester, inBrowser: true);
      expect(find.text('Consignee from photo'), findsNothing);
      expect(find.text('Book shipment'), findsOneWidget);
    });

    testWidgets('nothing is booked until the client is chosen', (tester) async {
      await open(tester);
      await tapText(tester, 'Book shipment');
      expect(find.text('Choose the credit client.'), findsOneWidget);
      expect(creates, isEmpty);
    });

    testWidgets('no service with a rate: says so and books nothing', (tester) async {
      await open(tester, rated: false);
      await fillBatch(tester);
      await fillParcel(tester);
      expect(find.text('No service has a rate for this client and destination.'), findsWidgets);
      await tapText(tester, 'Book shipment');
      expect(creates, isEmpty);
    });
  });
}
