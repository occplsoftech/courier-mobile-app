import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/app.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/duty/application/duty_controller.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/features/pod/data/pod_stamp.dart';
import 'package:branch_ops/features/pod/data/pod_draft.dart';
import 'package:branch_ops/router.dart';
import 'package:branch_ops/features/booking/presentation/photo_crop_page.dart';
import 'package:branch_ops/features/pod/presentation/pod_page.dart';
import 'package:branch_ops/features/pod/presentation/pod_photo_crop.dart';
import 'package:dio/dio.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

Map<String, dynamic> _shipment({
  String status = 'OUT_FOR_DELIVERY',
  Map<String, dynamic>? undelivered,
  Map<String, dynamic>? installation,
  Map<String, dynamic> payment = const {},
}) => {
  'id': 's1',
  'shipmentNumber': 'BK-1',
  'trackingNumber': 'AWB1',
  'status': status,
  'receiverName': 'Ravi Kumar',
  'receiverContact': '9123456780',
  'receiverAddress': 'MG Road',
  'undelivered': undelivered,
  'installation': installation,
  ...payment,
};

/// courier-service `ShipmentResponse.undelivered`: the last attempt and the count.
Map<String, dynamic> _undelivered(int attempts, String reason, {String? note, bool open = true}) => {
  'attempts': attempts,
  'reason': reason,
  'reasonLabel': null,
  'note': note,
  'at': '2026-10-23T10:15:00Z',
  'open': open,
  'returnDue': attempts >= 3,
};

/// courier-service `DeliveryCollectionResponse`.
Map<String, dynamic> _collection({
  String kind = 'TO_PAY',
  num amount = 450,
  bool online = true,
  String? status,
  String? qr,
  DateTime? closeBy,
  String? paymentId,
}) => {
  'kind': kind,
  'amount': amount,
  'onlineAvailable': online,
  'method': status == 'PAID' ? 'ONLINE' : null,
  'status': status,
  'qrImageUrl': qr,
  'qrCloseBy': closeBy?.toIso8601String(),
  'paidAt': status == 'PAID' ? '2026-12-17T10:00:00Z' : null,
  'paymentId': paymentId,
};

/// A real decodable photo (the hand-written 1x1 PNG above is not a valid image for the stamp).
final _jpegPhoto = Uint8List.fromList(img.encodeJpg(img.Image(width: 600, height: 400)));

class _Server {
  _Server({
    this.status = 'OUT_FOR_DELIVERY',
    this.existingPod,
    this.uploadTimesOut = false,
    this.deliverTimesOut = false,
    this.failTimesOut = false,
    this.failLands = true,
    this.undelivered,
    this.roles = const ['BOOKING_OPERATOR'],
    this.deliverRefusal,
    this.installation,
    this.payment = const {},
    this.netAmount,
    this.permissions = const [],
    this.onDuty = true,
    Map<String, dynamic>? collection,
  }) : collection = collection ?? _collection(kind: 'NONE', amount: 0);

  /// `GET .../collection`: what is due at delivery. Nothing by default.
  Map<String, dynamic> collection;

  /// `GET .../collection` answers 500 this many times first.
  int collectionFailures = 0;
  int collectionReads = 0;

  /// `POST .../collection/qr` answer.
  Map<String, dynamic>? qr;
  final qrOpens = <RequestOptions>[];

  /// `GET .../collection/status` answers in turn; the last one repeats.
  final statuses = <Map<String, dynamic>>[];
  int statusChecks = 0;

  /// Whether the caller has an open duty.
  final bool onDuty;

  /// Granted on top of the POD permissions, e.g. SHIPMENT_CREATE to read charges.
  final List<String> permissions;

  /// `paymentModeId` and `codAmount` of the shipment. Its reply has no net amount: that is in `/charges`.
  final Map<String, dynamic> payment;
  final num? netAmount;

  /// courier-service `ShipmentResponse.installation`: set when the customer asked for installation.
  final Map<String, dynamic>? installation;

  final List<String> roles;

  /// When set, deliver answers 400 with this message.
  String? deliverRefusal;
  String status;
  Map<String, dynamic>? existingPod;
  final bool uploadTimesOut;
  final bool deliverTimesOut;
  final uploads = <RequestOptions>[];
  final delivers = <RequestOptions>[];
  final bool failTimesOut;

  /// With [failTimesOut]: whether the attempt was recorded before the answer was lost.
  final bool failLands;

  /// Last failed attempt as the server reports it on the shipment; null when none.
  Map<String, dynamic>? undelivered;
  final fails = <RequestOptions>[];
  final proofUploads = <RequestOptions>[];

  /// The delivery person has a DRS run holding s1.
  bool myRun = false;

  /// `POST .../take-for-delivery` calls, and what it refuses with.
  int takes = 0;
  String? takeRefusal;
  bool takeAnswerLost = false;

  /// The signal dies during the next upload or delivery: the server saves it, the answer is lost, and
  /// with [staysOffline] nothing works after it either.
  bool dropsAnswer = false;
  bool staysOffline = false;
  bool _offline = false;

  void backOnline() => dropsAnswer = staysOffline = _offline = false;

  Future<FakeResponse> handle(RequestOptions r) async {
    if (_offline) throw DioException.connectionError(requestOptions: r, reason: 'offline');
    final reply = await _handle(r);
    if (dropsAnswer && (r.path.endsWith('/pod/verify') || r.path.endsWith('/deliver'))) {
      _offline = staysOffline;
      throw DioException(requestOptions: r, error: const SocketException('Connection reset by peer'));
    }
    return reply;
  }

  Future<FakeResponse> _handle(RequestOptions r) async {
    switch (r.path) {
      case '/api/v1/auth/refresh':
        return (
          status: 200,
          body: ok(
            loginJson(
              permissions: ['SHIPMENT_READ', 'DELIVERY_UPLOAD', 'DELIVERY_DELIVER', ...permissions],
              roles: roles,
            ),
          ),
        );
      case '/api/v1/shipments/s1':
        return (
          status: 200,
          body: ok(_shipment(status: status, undelivered: undelivered, installation: installation, payment: payment)),
        );
      case '/api/v1/shipments/s1/charges':
        return netAmount == null
            ? (status: 500, body: errorBody('No'))
            : (status: 200, body: ok({'freight': netAmount, 'netAmount': netAmount}));
      case '/api/v1/master/payment-modes':
        return (
          status: 200,
          body: ok({
            'content': [
              {'id': 'cod', 'code': 'COD', 'name': 'COD', 'cashOnDelivery': true, 'collectAtDelivery': true},
              {'id': 'topay', 'code': 'TOPAY', 'name': 'To pay', 'collectAtDelivery': true},
              {'id': 'tbb', 'code': 'TBB', 'name': 'Credit'},
            ],
          }),
        );
      case '/api/v1/shipments/track/AWB1':
        return (status: 200, body: ok(_shipment(status: status, undelivered: undelivered)));
      case '/api/v1/shipments/s1/pod/verification':
        return existingPod == null ? (status: 404, body: errorBody('No POD')) : (status: 200, body: ok(existingPod));
      case '/api/v1/shipments/s1/pod/verify':
        uploads.add(r);
        final capturedAt = Map.fromEntries((r.data as FormData).fields)['capturedAt'];
        existingPod = {'id': 'pod-${uploads.length}', 'verificationStatus': 'PENDING', 'capturedAt': ?capturedAt};
        if (uploadTimesOut) throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        return (status: 200, body: ok(existingPod));
      case '/api/v1/shipment-movement/s1/take-for-delivery':
        takes++;
        if (takeRefusal != null) return (status: 422, body: errorBody(takeRefusal!));
        status = 'OUT_FOR_DELIVERY';
        if (takeAnswerLost) throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        return (status: 200, body: ok(null));
      case '/api/v1/shipment-movement/deliver':
        delivers.add(r);
        if (deliverRefusal != null) return (status: 400, body: errorBody(deliverRefusal!));
        status = 'DELIVERED';
        if (deliverTimesOut) throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        return (status: 200, body: ok(_shipment(status: 'DELIVERED')));
      case '/api/v1/shipment-movement/s1/collection':
        collectionReads++;
        if (collectionFailures > 0) {
          collectionFailures--;
          return (status: 500, body: errorBody('Collection could not be read'));
        }
        return (status: 200, body: ok(collection));
      case '/api/v1/shipment-movement/s1/collection/qr':
        qrOpens.add(r);
        return (status: 200, body: ok(qr));
      case '/api/v1/shipment-movement/s1/collection/status':
        statusChecks++;
        return (status: 200, body: ok(statuses.length > 1 ? statuses.removeAt(0) : statuses.first));
      case '/api/v1/me/duty':
        return (status: 200, body: ok(onDuty ? dutyJson() : null)); // POD opens only on duty
      case '/api/v1/me/locations':
        return (status: 200, body: ok({'accepted': 0, 'dropped': 0}));
      case '/api/v1/me/drs' when myRun:
        return (
          status: 200,
          body: ok([
            {'deliveryUserId': 'user-1', 'deliveryBranchId': 'branch-1', 'runDate': '2026-12-01'},
          ]),
        );
      case '/api/v1/shipment-movement/drs/detail':
        return (
          status: 200,
          body: ok({
            'shipments': [
              {'shipmentId': 's1', 'shipmentNumber': 'BK-1', 'trackingNumber': 'AWB1', 'status': 'OUT_FOR_DELIVERY'},
            ],
          }),
        );
      case '/api/v1/shipments/track/BK-1':
        return (status: 404, body: errorBody('Not found'));
      case '/api/v1/shipments' when roles.contains('DELIVERY_PERSON'):
        return (status: 403, body: errorBody('Forbidden'));
      case '/api/v1/me/drs':
      case '/api/v1/me/thc':
        return (status: 200, body: ok(<Object>[]));
      case '/api/v1/shipments/s1/history':
        return (status: 200, body: ok(<Object>[]));
      case '/api/v1/shipment-movement/s1/undelivered':
        fails.add(r);
        final body = r.data as Map;
        final n = ((undelivered?['attempts'] as int?) ?? 0) + 1;
        final after = _undelivered(n, body['reason'] as String, note: body['note'] as String?);
        if (!failTimesOut || failLands) {
          undelivered = after;
          status = 'IN_SCAN';
        }
        if (failTimesOut) throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        return (status: 200, body: ok(_shipment(status: 'IN_SCAN', undelivered: after)));
      case '/api/v1/shipments/s1/pod/proof-photos' when r.method == 'POST':
        proofUploads.add(r);
        return (
          status: 200,
          body: ok([
            for (var i = 0; i < proofUploads.length; i++)
              {'id': 'p$i', 'url': '', 'capturedAt': '2026-12-15T07:00:00Z', 'currentAttempt': true},
          ]),
        );
      default:
        return (status: 200, body: ok(null));
    }
  }
}

Future<void> _failWith(WidgetTester tester, String reason, {String? note, bool photo = true}) async {
  await tester.ensureVisible(find.text('Could not deliver?'));
  await tester.tap(find.text('Could not deliver?'));
  await tester.pumpAndSettle();
  if (photo) await _takeFailPhoto(tester);
  await tester.tap(find.text(reason));
  await tester.pumpAndSettle();
  if (note != null) await tester.enterText(find.byType(TextField).last, note);
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
}

Future<void> _takeFailPhoto(WidgetTester tester) async {
  final take = find.widgetWithText(OutlinedButton, 'Take photo');
  await tester.ensureVisible(take);
  await tester.tap(take);
  await tester.pumpAndSettle();
}

Future<void> _open(
  WidgetTester tester,
  _Server server, {
  String? route = '/pod?shipmentId=s1',
  Map<String, Object> prefs = const {},
  Future<Uint8List?> Function(ImageSource source)? picker,
  Future<Uint8List?> Function()? lostPhoto,
  PodFix? fix,
  Future<PodFix?> Function()? locate,
  DateTime Function()? clock,
  Uint8List? photo,
  Future<Uint8List> Function(Uint8List jpeg, PodStamp stamp)? stamp,
  PodPhotoCropper? crop,
}) async {
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  final adapter = FakeAdapter(server.handle);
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
        // A tiny JPEG stand-in instead of opening the camera.
        podImagePickerProvider.overrideWithValue(picker ?? (_) async => photo ?? _jpegPhoto),
        podLostPhotoProvider.overrideWithValue(lostPhoto ?? () async => null),
        podLocationProvider.overrideWithValue(locate ?? () async => fix),
        podClockProvider.overrideWithValue(clock ?? () => DateTime.utc(2026, 12, 1, 10, 15, 30)),
        // Isolates do not finish under the widget-test fake clock: stamp inline.
        podStampRunnerProvider.overrideWithValue(stamp ?? (jpeg, _) async => burnStamp(jpeg, _overlay)),
        podSurroundingsProvider.overrideWithValue((_) async => (place: null, map: null)),
        // The crop page needs real image decoding: keep the whole photo unless a test crops.
        podPhotoCropperProvider.overrideWithValue(crop ?? (_, photo, {required camera}) async => PodCropUse(photo)),
        dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation()),
      ],
      child: const BranchOpsApp(),
    ),
  );
  await tester.pumpAndSettle();
  if (route == null) return;
  final container = ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
  unawaited(container.read(routerProvider).push(route));
  await tester.pumpAndSettle();
}

Future<void> _complete(WidgetTester tester) async {
  await tester.tap(find.text('Complete delivery'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Complete'));
  await tester.pumpAndSettle();
}

/// Stands in for the drawn stamp: drawing needs real time, which the widget-test clock does not give.
final _overlay = StampOverlay(Uint8List(4 * 4 * 4), 4, 4);

void main() {
  group('capture fix and feedback', () {
    const warm = PodFix(lat: 1, lng: 2, accuracyM: 3);
    const fresh = PodFix(lat: 10, lng: 20, accuracyM: 5);

    Future<Map<String, String>> takeAndUpload(WidgetTester tester, _Server server) async {
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Upload POD'));
      await tester.pumpAndSettle();
      return Map.fromEntries((server.uploads.single.data as FormData).fields);
    }

    testWidgets('warm-up fix older than 2 minutes is replaced by a fresh request', (tester) async {
      var now = DateTime.utc(2026, 12, 1, 10);
      var calls = 0;
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server, clock: () => now, locate: () async => ++calls == 1 ? warm : fresh);
      expect(calls, 1, reason: 'warm-up at open');
      now = now.add(const Duration(minutes: 3));
      final f = await takeAndUpload(tester, server);
      expect(calls, 2);
      expect(f['latitude'], '10.0');
    });

    testWidgets('missing warm-up fix is requested again at capture', (tester) async {
      var calls = 0;
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server, locate: () async => ++calls == 1 ? null : fresh);
      final f = await takeAndUpload(tester, server);
      expect(calls, 2);
      expect(f['locationAvailable'], 'true');
      expect(f['latitude'], '10.0');
    });

    testWidgets('fresh warm-up fix is reused, no second request', (tester) async {
      var calls = 0;
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server, locate: () async => ++calls == 1 ? warm : fresh);
      final f = await takeAndUpload(tester, server);
      expect(calls, 1);
      expect(f['latitude'], '1.0');
    });

    testWidgets('other roles start no location at open, only at camera tap', (tester) async {
      var calls = 0;
      final server = _Server();
      await _open(
        tester,
        server,
        locate: () async {
          calls++;
          return null;
        },
      );
      expect(calls, 0);
      await takeAndUpload(tester, server);
      expect(calls, 1);
    });

    testWidgets('while the location is pending: progress shows and buttons are disabled', (tester) async {
      final c = Completer<PodFix?>();
      final server = _Server();
      await _open(tester, server, locate: () => c.future);
      await tester.tap(find.text('Take delivery photo'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Getting location…'), findsOneWidget);
      expect(tester.widget<InkWell>(find.byKey(const Key('take-photo'))).onTap, isNull);
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Gallery')).onPressed, isNull);
      c.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('Getting location…'), findsNothing);
      expect(find.text('Retake'), findsOneWidget);
    });

    testWidgets('unreadable photo is not kept or uploaded as a capture', (tester) async {
      final server = _Server();
      await _open(tester, server, photo: Uint8List.fromList([1, 2, 3]));
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Photo could not be processed'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget, reason: 'no photo kept');
      expect(find.text('Upload POD'), findsNothing, reason: 'nothing to upload: the button only takes a photo');
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('capture robustness', () {
    testWidgets('a stamp failure other than FormatException clears the photo and asks for a retake', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server, stamp: (_, _) async => throw RangeError('truncated JPEG'));
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Photo could not be processed. Retake it.'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget, reason: 'no photo kept');
      expect(find.text('Upload POD'), findsNothing, reason: 'nothing to upload: the button only takes a photo');
      await tester.pump(const Duration(seconds: 5));
      expect(server.uploads, isEmpty);
    });

    testWidgets('AWB field and scan are disabled while a capture runs', (tester) async {
      final c = Completer<PodFix?>();
      final server = _Server();
      await _open(tester, server, route: '/pod', locate: () => c.future);
      final awb = find.widgetWithText(TextField, 'Shipment no. of the delivered shipment');
      await tester.enterText(awb, 'AWB1');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Take delivery photo'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Getting location…'), findsOneWidget);
      expect(tester.widget<TextField>(awb).enabled, isFalse);
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.qr_code_scanner)).onPressed, isNull);
      c.complete(null);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(awb).enabled, isTrue);
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.qr_code_scanner)).onPressed, isNotNull);
      expect(find.text('Retake'), findsOneWidget);
    });

    testWidgets('a location fix arriving after the page is closed does not touch ref', (tester) async {
      final c = Completer<PodFix?>();
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server, locate: () => c.future);
      final container = ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
      container.read(routerProvider).pop();
      await tester.pumpAndSettle();
      expect(find.byType(PodPage), findsNothing);
      c.complete(const PodFix(lat: 1, lng: 2, accuracyM: 3));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('delivery person POD must be taken in the app', () {
    testWidgets('a POD on file without capturedAt is not ready: prompt to take the photo', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'});
      await _open(tester, server);
      expect(find.text('Complete delivery'), findsNothing);
      expect(find.textContaining('not taken in the app'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('an app POD (with capturedAt) is ready', (tester) async {
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING', 'capturedAt': '2026-12-01T10:15:30Z'},
      );
      await _open(tester, server);
      expect(find.text('Complete delivery'), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('office roles still reuse a POD without capturedAt', (tester) async {
      final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'});
      await _open(tester, server);
      expect(find.text('Complete delivery'), findsOneWidget);
      expect(find.textContaining('not taken in the app'), findsNothing);
      await tester.pumpAndSettle();
    });
  });

  testWidgets('camera upload sends capture fields with the fix', (tester) async {
    final server = _Server(roles: ['DELIVERY_PERSON']);
    await _open(tester, server, fix: const PodFix(lat: 12.9716, lng: 77.5946, accuracyM: 12));
    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    final fields = Map.fromEntries((server.uploads.single.data as FormData).fields);
    expect(fields['capturedAt'], '2026-12-01T10:15:30.000Z');
    expect(fields['latitude'], '12.9716');
    expect(fields['longitude'], '77.5946');
    expect(fields['accuracyM'], '12');
    expect(fields['locationAvailable'], 'true');
  });

  testWidgets('camera upload without a fix still sends capturedAt, locationAvailable=false', (tester) async {
    final server = _Server(roles: ['DELIVERY_PERSON']);
    await _open(tester, server);
    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    final fields = Map.fromEntries((server.uploads.single.data as FormData).fields);
    expect(fields['capturedAt'], '2026-12-01T10:15:30.000Z');
    expect(fields['locationAvailable'], 'false');
    expect(fields.containsKey('latitude'), isFalse);
    expect(fields.containsKey('longitude'), isFalse);
    expect(fields.containsKey('accuracyM'), isFalse);
  });

  testWidgets('delivery person sees no Gallery button', (tester) async {
    await _open(tester, _Server(roles: ['DELIVERY_PERSON']));
    expect(find.text('Take delivery photo'), findsOneWidget);
    expect(find.text('Gallery'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('other roles keep Gallery; gallery upload sends no capture fields', (tester) async {
    final server = _Server();
    await _open(tester, server, fix: const PodFix(lat: 1, lng: 2, accuracyM: 3));
    await tester.tap(find.text('Gallery'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    final fields = Map.fromEntries((server.uploads.single.data as FormData).fields);
    for (final k in ['capturedAt', 'latitude', 'longitude', 'accuracyM', 'locationAvailable']) {
      expect(fields.containsKey(k), isFalse, reason: k);
    }
  });

  testWidgets('the finish button takes the delivery photo when there is none yet', (tester) async {
    final server = _Server();
    await _open(tester, server);

    await tester.tap(find.text('Take a photo to finish'));
    await tester.pumpAndSettle();

    expect(find.text('Upload POD'), findsOneWidget, reason: 'the photo is taken, the next step is to upload it');
  });

  group('crop after the photo', () {
    final cropped = Uint8List.fromList(img.encodeJpg(img.Image(width: 300, height: 200)));

    testWidgets('the picked photo goes to the crop step; the cropped one is stamped and uploaded', (tester) async {
      final server = _Server();
      final offered = <(Uint8List, bool)>[];
      final stamped = <Uint8List>[];
      await _open(
        tester,
        server,
        crop: (_, photo, {required camera}) async {
          offered.add((photo, camera));
          return PodCropUse(cropped);
        },
        stamp: (jpeg, _) async {
          stamped.add(jpeg);
          return burnStamp(jpeg, _overlay);
        },
      );
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();

      expect(offered.single.$1, _jpegPhoto, reason: 'the photo as taken');
      expect(offered.single.$2, isTrue, reason: 'from the camera');
      expect(stamped.single, cropped, reason: 'the stamp goes on the cropped photo, never cut off by the crop');
      await tester.tap(find.text('Upload POD'));
      await tester.pumpAndSettle();
      expect(server.uploads, hasLength(1));
    });

    testWidgets('Retake opens the camera again', (tester) async {
      final server = _Server();
      var picks = 0;
      var crops = 0;
      await _open(
        tester,
        server,
        picker: (_) async {
          picks++;
          return _jpegPhoto;
        },
        crop: (_, photo, {required camera}) async => ++crops == 1 ? const PodCropRetake() : PodCropUse(photo),
      );
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();

      expect(picks, 2);
      expect(find.text('Upload POD'), findsOneWidget);
    });

    testWidgets('closing the crop page keeps no photo', (tester) async {
      final server = _Server();
      await _open(tester, server, crop: (_, _, {required camera}) async => null);
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();

      expect(find.text('Upload POD'), findsNothing);
      expect(find.text('Take delivery photo'), findsOneWidget);
      expect(server.uploads, isEmpty);
    });

    testWidgets('a proof photo can be cropped too', (tester) async {
      final server = _Server();
      var crops = 0;
      await _open(
        tester,
        server,
        crop: (_, photo, {required camera}) async {
          crops++;
          return PodCropUse(photo);
        },
      );
      await tester.tap(find.text('Add photo'));
      await tester.pumpAndSettle();

      expect(crops, 1);
    });
  });

  group('crop page buttons', () {
    Future<void> show(WidgetTester tester, Widget page) async {
      await tester.pumpWidget(MaterialApp(home: page));
      await tester.pump();
    }

    late ui.Image image;
    setUp(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 40, 30), Paint());
      image = recorder.endRecording().toImageSync(40, 30);
    });

    testWidgets('POD crop confirms with Use photo', (tester) async {
      await show(tester, PhotoCropPage(image: image, useLabel: 'Use photo', useIcon: Icons.check));
      expect(find.text('Use photo'), findsOneWidget);
      expect(find.text('Read details'), findsNothing);
    });

    testWidgets('booking crop still confirms with Read details', (tester) async {
      await show(tester, PhotoCropPage(image: image));
      expect(find.text('Read details'), findsOneWidget);
    });
  });

  testWidgets('a proof photo never stands in for the POD photo', (tester) async {
    final server = _Server();
    await _open(tester, server);
    expect(find.text('Proof photos (optional, up to 5)'), findsOneWidget);
    await tester.tap(find.text('Add photo'));
    await tester.pumpAndSettle();

    expect(find.text('Complete delivery'), findsNothing, reason: 'still no POD');
    expect(find.text('Take a photo to finish'), findsOneWidget);
    expect(server.uploads, isEmpty, reason: 'nothing went to the POD verify endpoint');
  });

  testWidgets('server 400 on deliver shows its message', (tester) async {
    const msg = 'Upload the POD photo from the app before marking BK-1 delivered.';
    final server = _Server(
      roles: ['DELIVERY_PERSON'],
      existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING', 'capturedAt': '2026-12-01T10:15:30Z'},
      deliverRefusal: msg,
    );
    await _open(tester, server);
    await _complete(tester);
    expect(find.textContaining(msg), findsOneWidget);
  });

  group('installation', () {
    final pod = {'id': 'pod-0', 'verificationStatus': 'PENDING', 'capturedAt': '2026-12-01T10:15:30Z'};

    testWidgets('a shipment booked with installation cannot be completed until Installed / Not installed is picked', (
      tester,
    ) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod, installation: {'status': null});
      await _open(tester, server);
      Finder button(String label) => find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());
      expect(tester.widget<ButtonStyleButton>(button('Choose installation to finish')).onPressed, isNull);

      await tester.tap(find.text('Installed'));
      await tester.pumpAndSettle();
      expect(tester.widget<ButtonStyleButton>(button('Complete delivery')).onPressed, isNotNull);
      await _complete(tester);

      expect((server.delivers.single.data as Map)['installed'], isTrue);
    });

    testWidgets('not installed is sent as false', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod, installation: {'status': null});
      await _open(tester, server);
      await tester.ensureVisible(find.text('Not installed'));
      await tester.tap(find.text('Not installed'));
      await tester.pumpAndSettle();
      await _complete(tester);

      expect((server.delivers.single.data as Map)['installed'], isFalse);
    });

    testWidgets('a shipment without installation shows no choice and sends nothing', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod);
      await _open(tester, server);
      expect(find.text('Installation'), findsNothing);
      await _complete(tester);

      expect((server.delivers.single.data as Map).containsKey('installed'), isFalse);
    });
  });

  group('POD photo optional (company setting)', () {
    Map<String, dynamic> optional() => {..._collection(kind: 'NONE', amount: 0), 'podPhotoRequired': false};

    testWidgets('a delivery person can mark delivered before any photo; the camera stays offered', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], collection: optional());
      await _open(tester, server);

      expect(find.text('POD photo optional: you can mark delivered without it.'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget);
      await tester.tap(find.text('Mark delivered'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Complete'));
      await tester.pumpAndSettle();

      expect(server.delivers, hasLength(1));
      expect(server.uploads, isEmpty, reason: 'no POD photo was sent');
      final body = server.delivers.single.data as Map;
      expect(body['photoUrl'], isNull);
      expect(body['signatureUrl'], isNull);
    });

    testWidgets('a photo taken but not uploaded is uploaded first', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], collection: optional());
      await _open(tester, server);
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();

      expect(find.text('Upload POD'), findsOneWidget);
      expect(find.text('Mark delivered'), findsNothing);
    });

    testWidgets('mark delivered still needs who received it', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], collection: optional());
      await _open(tester, server);
      await tester.enterText(find.widgetWithText(TextField, 'Received by'), '');
      await tester.tap(find.text('Mark delivered'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Enter who received the shipment.'), findsOneWidget);
      expect(server.delivers, isEmpty);
    });

    testWidgets('required (the server says so) keeps the photo step and says why', (tester) async {
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        collection: {
          ..._collection(kind: 'NONE', amount: 0),
          'podPhotoRequired': true,
        },
      );
      await _open(tester, server);

      expect(find.text('Mark delivered'), findsNothing);
      expect(find.text('Take a photo to finish'), findsOneWidget);
      expect(find.text('POD photo required: upload it to complete the delivery.'), findsOneWidget);
    });

    testWidgets('a server that does not send the setting is read as required', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(tester, server);

      expect(find.text('Mark delivered'), findsNothing);
      expect(find.text('Take a photo to finish'), findsOneWidget);
    });
  });

  group('office staff deliver from any status', () {
    Future<void> take(WidgetTester tester) async {
      await tester.tap(find.text('Mark delivered'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deliver now'));
      await tester.pumpAndSettle();
    }

    for (final status in ['BOOKED', 'READY_FOR_MANIFEST', 'MANIFEST_CREATED', 'DISPATCHED', 'IN_SCAN']) {
      testWidgets('$status: confirm, then the normal delivery with POD', (tester) async {
        final server = _Server(status: status);
        await _open(tester, server);
        await take(tester);
        expect(server.takes, 1);
        await tester.tap(find.text('Take delivery photo'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Upload POD'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await _complete(tester);
        expect(server.delivers, hasLength(1));
      });
    }

    testWidgets('money due: Cash or Online is asked before the delivery', (tester) async {
      await _open(tester, _Server(status: 'DISPATCHED', collection: _collection()));
      await take(tester);
      expect(find.text('How is the customer paying?'), findsOneWidget);
    });

    testWidgets('nothing changes without the confirmation', (tester) async {
      final server = _Server(status: 'BOOKED');
      await _open(tester, server);
      await tester.tap(find.text('Mark delivered'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.takes, 0);
    });

    testWidgets('a refusal is shown and the parcel stays as it was', (tester) async {
      final server = _Server(status: 'IN_SCAN')..takeRefusal = 'In-scanned at another branch.';
      await _open(tester, server);
      await take(tester);
      expect(find.text('In-scanned at another branch.'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsNothing);
    });

    testWidgets('answer lost but taken: it opens for delivery', (tester) async {
      final server = _Server(status: 'IN_SCAN')..takeAnswerLost = true;
      await _open(tester, server);
      await take(tester);
      expect(find.text('Take delivery photo'), findsOneWidget);
    });

    testWidgets('a returned or cancelled shipment is refused', (tester) async {
      await _open(tester, _Server(status: 'CANCELLED'));
      expect(find.text('Mark delivered'), findsNothing);
      expect(find.textContaining('POD is only for shipments'), findsOneWidget);
    });
  });

  group('POD after delivery', () {
    testWidgets('after-delivery upload does not call deliver', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON']);
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');

      expect(find.text('Could not deliver?'), findsNothing);
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Upload POD'));
      await tester.pumpAndSettle();

      expect(server.uploads, hasLength(1));
      expect(find.text('POD uploaded. The office will check it.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Complete delivery'), findsNothing);
      expect(find.text('Done'), findsOneWidget);
      expect(server.delivers, isEmpty);
    });

    testWidgets('no signature pad after delivery', (tester) async {
      await _open(
        tester,
        _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON']),
        route: '/pod?shipmentId=s1&after=1',
      );
      expect(find.text('Take delivery photo'), findsOneWidget);
      expect(find.text('Signature'), findsNothing);
    });

    testWidgets('rejected POD after delivery asks for a new photo', (tester) async {
      final server = _Server(
        status: 'DELIVERED',
        roles: ['DELIVERY_PERSON'],
        existingPod: {'id': 'pod-0', 'verificationStatus': 'FAIL'},
      );
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      expect(find.textContaining('Previous POD was rejected'), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget);
    });

    testWidgets('a delivery person off duty can still upload a POD after delivery', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON'], onDuty: false);
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      expect(find.byType(PodPage), findsOneWidget);
      expect(find.text('Take delivery photo'), findsOneWidget);
      expect(find.text(dutyRequiredMessage), findsNothing);
    });

    testWidgets('off duty, delivering (not after delivery) still needs duty', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], onDuty: false);
      await _open(tester, server, route: '/pod?shipmentId=s1');
      expect(find.byType(PodPage), findsNothing);
      expect(find.text(dutyRequiredMessage), findsOneWidget);
    });

    testWidgets('no amount to collect after delivery', (tester) async {
      await _open(
        tester,
        _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON'], payment: {'paymentModeId': 'topay'}, netAmount: 450),
        route: '/pod?shipmentId=s1&after=1',
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining('Collect'), findsNothing);
    });

    testWidgets('POD waiting for review after delivery offers no other photo', (tester) async {
      final server = _Server(
        status: 'DELIVERED',
        roles: ['DELIVERY_PERSON'],
        existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING'},
      );
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      expect(find.text('POD uploaded, waiting for company review'), findsOneWidget);
      expect(find.text('Upload a different photo'), findsNothing);
    });

    testWidgets('after delivery more photos can be added, with the POD waiting for review', (tester) async {
      final server = _Server(
        status: 'DELIVERED',
        roles: ['DELIVERY_PERSON'],
        existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING'},
      );
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      expect(find.text('Proof photos (optional, up to 5)'), findsOneWidget);

      for (var i = 0; i < 2; i++) {
        await tester.ensureVisible(find.text('Add photo'));
        await tester.tap(find.text('Add photo'));
        await tester.pumpAndSettle();
      }

      expect(server.proofUploads, hasLength(2));
      expect(server.uploads, isEmpty, reason: 'the POD on file stays as it is');
    });

    testWidgets('after delivery, before any POD, more photos can be added too', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON']);
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      await tester.ensureVisible(find.text('Add photo'));
      await tester.tap(find.text('Add photo'));
      await tester.pumpAndSettle();
      expect(server.proofUploads, hasLength(1));
    });

    testWidgets('before delivery a POD on file can still be replaced', (tester) async {
      final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING'});
      await _open(tester, server);
      expect(find.text('Upload a different photo'), findsOneWidget);
    });

    testWidgets('a delivered shipment opened without the after-delivery flag is upload only too', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON']);
      await _open(tester, server);
      expect(find.text('Take delivery photo'), findsOneWidget);
      expect(find.text('Could not deliver?'), findsNothing);
      expect(server.collectionReads, 0);
    });

    testWidgets('a delivery person cannot open a shipment not out for delivery', (tester) async {
      await _open(tester, _Server(status: 'IN_SCAN', roles: ['DELIVERY_PERSON']));
      expect(find.textContaining('POD is only for shipments out for delivery or delivered'), findsOneWidget);
    });
  });

  testWidgets('shipment not out for delivery cannot get a POD', (tester) async {
    await _open(tester, _Server(status: 'IN_SCAN', roles: ['DELIVERY_PERSON']));
    expect(find.textContaining('POD is only for shipments out for delivery'), findsOneWidget);
  });

  testWidgets('fresh POD: photo, upload with fields, then server closes the delivery', (tester) async {
    final server = _Server();
    await _open(tester, server);

    expect(find.text('Complete delivery'), findsNothing, reason: 'no POD yet');
    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    expect(server.uploads, hasLength(1));
    final form = server.uploads.single.data as FormData;
    final fields = Map.fromEntries(form.fields);
    expect(fields['receiverName'], 'Ravi Kumar');
    expect(fields['awbNumber'], 'AWB1');
    expect(form.files.map((f) => f.key), ['photo'], reason: 'no signature drawn');
    expect(find.text('POD uploaded, waiting for company review'), findsOneWidget);
    expect(find.text('POD uploaded'), findsOneWidget, reason: 'success card');
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('POD uploaded'), findsNothing, reason: 'it closes by itself');

    await _complete(tester);
    expect(server.delivers, hasLength(1));
    expect((server.delivers.single.data as Map)['receiverName'], 'Ravi Kumar');
    expect(find.text('Delivered'), findsOneWidget, reason: 'status badge from the server response');
  });

  testWidgets('existing POD is reused, no second upload', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING'});
    await _open(tester, server);

    expect(find.text('POD uploaded, waiting for company review'), findsOneWidget);
    await _complete(tester);
    expect(server.uploads, isEmpty);
    expect(server.delivers, hasLength(1));
  });

  testWidgets('uploaded POD card shows the whole photo, so its stamp along the bottom is not cut off', (tester) async {
    final server = _Server(
      existingPod: {'id': 'pod-0', 'verificationStatus': 'PENDING', 'photoUrl': 'https://files.test/pod.jpg'},
    );
    await _open(tester, server);

    final photo = tester.widget<Image>(find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage));
    expect((photo.image as NetworkImage).url, 'https://files.test/pod.jpg');
    expect(photo.fit, BoxFit.contain, reason: 'cover crops the bottom, where the location stamp is');
  });

  testWidgets('upload answer lost but POD landed: not uploaded twice', (tester) async {
    final server = _Server(uploadTimesOut: true);
    await _open(tester, server);

    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    expect(server.uploads, hasLength(1));
    expect(find.text('Complete delivery'), findsOneWidget);
  });

  testWidgets('rejected POD asks for a new photo', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'FAIL', 'reviewRemarks': 'Blurry'});
    await _open(tester, server);

    expect(find.textContaining('Previous POD was rejected: Blurry'), findsOneWidget);
    expect(find.text('Complete delivery'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('deliver answer lost: reads status back, shows delivered once', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'}, deliverTimesOut: true);
    await _open(tester, server);

    await _complete(tester);
    expect(server.delivers, hasLength(1));
    expect(find.text('Delivered'), findsOneWidget);
    expect(find.textContaining('confirmed by the server'), findsOneWidget);
  });

  testWidgets('connection drops after the delivery was saved: shows delivered', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'})..dropsAnswer = true;
    await _open(tester, server);

    await _complete(tester);
    expect(server.delivers, hasLength(1));
    expect(find.text('Delivered'), findsOneWidget);
  });

  testWidgets('connection drops and stays away: says not confirmed, never "not completed"', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'})
      ..dropsAnswer = true
      ..staysOffline = true;
    await _open(tester, server);

    await _complete(tester);
    expect(find.text('Delivery not confirmed'), findsOneWidget);
    expect(find.text('Delivery not completed'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 10));
  });

  testWidgets('not confirmed, then refused because it is already delivered: shows delivered', (tester) async {
    final server = _Server(existingPod: {'id': 'pod-0', 'verificationStatus': 'PASS'})
      ..dropsAnswer = true
      ..staysOffline = true;
    await _open(tester, server);
    await _complete(tester);
    expect(find.text('Delivery not confirmed'), findsOneWidget);
    await closeResultCard(tester);

    server
      ..backOnline()
      ..deliverRefusal = 'Shipment is DELIVERED';
    await _complete(tester);
    expect(find.text('Delivery not completed'), findsNothing);
    expect(find.text('Delivered'), findsOneWidget);
  });

  testWidgets('connection drops during the POD upload and stays away: says not confirmed', (tester) async {
    final server = _Server()
      ..dropsAnswer = true
      ..staysOffline = true;
    await _open(tester, server);

    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Upload POD'));
    await tester.pumpAndSettle();

    expect(find.text('POD not confirmed'), findsOneWidget);
    expect(find.text('POD not uploaded'), findsNothing);
    await tester.pumpAndSettle(const Duration(seconds: 10));
  });

  testWidgets('search by AWB from the POD screen', (tester) async {
    await _open(tester, _Server(), route: '/pod');
    await tester.enterText(find.widgetWithText(TextField, 'Shipment no. of the delivered shipment'), 'AWB1');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Take delivery photo'), findsOneWidget);
    expect(find.text('BK-1'), findsNWidgets(2), reason: 'the search box and the header show the shipment number');
    expect(find.text('AWB1'), findsNothing, reason: 'the AWB is not shown');
  });

  testWidgets('a delivery person finds the shipment by shipment no. on their own DRS run', (tester) async {
    final server = _Server(roles: ['DELIVERY_PERSON'])..myRun = true;
    await _open(tester, server, route: '/pod');
    await tester.enterText(find.widgetWithText(TextField, 'Shipment no. of the delivered shipment'), 'BK-1');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('Take delivery photo'), findsOneWidget);
  });

  group('failed delivery', () {
    testWidgets('OTHER needs a note; attempt 1 goes back for the next DRS', (tester) async {
      final server = _Server();
      await _open(tester, server);

      await _failWith(tester, 'Other');
      expect(find.text('Add a note for "Other".'), findsOneWidget);
      expect(server.fails, isEmpty);

      await tester.enterText(find.byType(TextField).last, 'Gate locked');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Record failed delivery?'), findsOneWidget, reason: 'confirm before recording');
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();

      expect(server.fails, hasLength(1));
      expect(server.fails.single.data, {'reason': 'OTHER', 'note': 'Gate locked'});
      expect(server.fails.single.path, '/api/v1/shipment-movement/s1/undelivered');
      expect(find.text('Attempt 1 recorded'), findsOneWidget);
      expect(find.textContaining('back at the branch for the next DRS'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.byType(PodPage), findsNothing, reason: 'POD screen closes, nothing left to do');
    });

    testWidgets('a photo at the address is compulsory: none, nothing is recorded', (tester) async {
      final server = _Server();
      await _open(tester, server);

      await _failWith(tester, 'Premises closed', photo: false);
      expect(find.text('Photo at the address (required)'), findsOneWidget);
      expect(find.text('Take a photo at the address.'), findsOneWidget);
      expect(find.text('Record failed delivery?'), findsNothing);
      expect(server.fails, isEmpty);

      await _takeFailPhoto(tester);
      expect(server.proofUploads, hasLength(1), reason: 'uploads at once, while still out for delivery');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();
      expect(server.fails, hasLength(1));
      expect(find.text('Attempt 1 recorded'), findsOneWidget);
    });

    testWidgets('the photo is optional for a reason not at the door', (tester) async {
      final server = _Server();
      await _open(tester, server);

      await tester.ensureVisible(find.text('Could not deliver?'));
      await tester.tap(find.text('Could not deliver?'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Receiver asked to deliver later'));
      await tester.pumpAndSettle();
      expect(find.text('Photo at the address (optional)'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();
      expect(server.proofUploads, isEmpty);
      expect(server.fails, hasLength(1));
    });

    testWidgets('cancel at confirm records nothing', (tester) async {
      final server = _Server();
      await _open(tester, server);
      await _failWith(tester, 'Receiver refused');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(server.fails, isEmpty);
    });

    testWidgets('third attempt flags the shipment for return', (tester) async {
      final server = _Server(undelivered: _undelivered(2, 'ADDRESS_INCORRECT', open: false));
      await _open(tester, server);
      await _failWith(tester, 'Receiver refused');
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();

      expect(server.fails.single.data, {'reason': 'REFUSED', 'note': null});
      expect(find.text('Attempt 3 recorded'), findsOneWidget);
      expect(find.textContaining('due for return'), findsOneWidget);
    });

    testWidgets('answer lost and not recorded: says not confirmed, no auto-retry', (tester) async {
      final server = _Server(failTimesOut: true, failLands: false);
      await _open(tester, server);
      await _failWith(tester, 'COD amount not ready');
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();

      expect(server.fails, hasLength(1));
      expect(find.text('Not confirmed'), findsOneWidget);
      expect(find.textContaining('check its delivery attempts before trying again'), findsOneWidget);
    });

    testWidgets('answer lost but recorded: reads attempts back, shows the result once', (tester) async {
      final server = _Server(failTimesOut: true);
      await _open(tester, server);
      await _failWith(tester, 'Receiver asked to deliver later');
      await tester.tap(find.text('Record'));
      await tester.pumpAndSettle();

      expect(server.fails, hasLength(1));
      expect(find.text('Attempt 1 recorded'), findsOneWidget);
      expect(find.text('Not confirmed'), findsNothing);
    });
  });

  testWidgets('shipment detail shows the failed-attempt count and last reason', (tester) async {
    final server = _Server(
      status: 'IN_SCAN',
      undelivered: _undelivered(3, 'OTHER', note: 'Shop closed'),
    );
    await _open(tester, server, route: '/shipments/s1');

    await tester.scrollUntilVisible(find.text('Delivery attempts'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('3 failed attempts · last: Other'), findsOneWidget);
    expect(find.textContaining('Shop closed'), findsOneWidget);
    expect(find.textContaining('Due for return'), findsOneWidget);
  });

  for (final (mode, shown) in [('tbb', false), ('topay', true)]) {
    testWidgets('shipment detail ${shown ? 'shows' : 'hides'} amounts for payment mode $mode', (tester) async {
      await _open(
        tester,
        _Server(payment: {'paymentModeId': mode, 'netAmount': 250}, netAmount: 250, permissions: ['SHIPMENT_CREATE']),
        route: '/shipments/s1',
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('Net amount'), shown ? findsWidgets : findsNothing);
      expect(find.text('₹250.00'), shown ? findsWidgets : findsNothing);
      await tester.scrollUntilVisible(find.text('Package'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Charges'), shown ? findsOneWidget : findsNothing);
      if (!shown) expect(find.text('Credit (TBB)'), findsOneWidget, reason: 'the mode itself still shows');
    });
  }

  group('payment at delivery', () {
    final pod = {'id': 'pod-0', 'verificationStatus': 'PENDING', 'capturedAt': '2026-12-01T10:15:30Z'};
    final closeBy = DateTime.now().toUtc().add(const Duration(minutes: 30));
    Finder button(String label) => find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());

    testWidgets('nothing due: no payment card, Deliver enabled', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod);
      await _open(tester, server);
      expect(server.collectionReads, 1);
      expect(find.text('How is the customer paying?'), findsNothing);
      expect(tester.widget<ButtonStyleButton>(button('Complete delivery')).onPressed, isNotNull);
      await _complete(tester);
      expect((server.delivers.single.data as Map).containsKey('collectionMode'), isFalse);
    });

    testWidgets('the amount due comes from the server, with what it is', (tester) async {
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: pod,
        collection: _collection(kind: 'COD', amount: 4999),
      );
      await _open(tester, server);
      expect(find.text('₹4,999.00'), findsOneWidget);
      expect(find.text('COD'), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(button('Choose payment to deliver')).onPressed, isNull);
    });

    testWidgets('cash: tick enables Deliver and sends CASH', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod, collection: _collection());
      await _open(tester, server);
      expect(tester.widget<ButtonStyleButton>(button('Choose payment to deliver')).onPressed, isNull);

      await tester.tap(find.text('Cash (or UPI to you)'));
      await tester.pumpAndSettle();
      expect(tester.widget<ButtonStyleButton>(button('Choose payment to deliver')).onPressed, isNull);
      await tester.tap(find.text('I collected ₹450.00 cash from the customer'));
      await tester.pumpAndSettle();
      await _complete(tester);

      expect((server.delivers.single.data as Map)['collectionMode'], 'CASH');
      expect(find.text('Delivered'), findsOneWidget);
    });

    testWidgets('online: QR shown, Deliver locked until status says paid, then sends ONLINE', (tester) async {
      final pending = _collection(status: 'PENDING', qr: 'https://rzp.test/qr.png', closeBy: closeBy);
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod, collection: _collection())
        ..qr = pending
        ..statuses.addAll([pending, pending, _collection(status: 'PAID', paymentId: 'pay_1')]);
      await _open(tester, server);

      await tester.tap(find.text('Online (UPI QR)'));
      await tester.pumpAndSettle();
      expect(server.qrOpens, hasLength(1));
      expect(find.text('Waiting for payment…'), findsOneWidget);
      final qr = tester.widget<Image>(
        find.byWidgetPredicate(
          (w) => w is Image && w.image is NetworkImage && (w.image as NetworkImage).url.contains('rzp'),
        ),
      );
      expect((qr.image as NetworkImage).url, 'https://rzp.test/qr.png');

      for (var i = 0; i < 2; i++) {
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(tester.widget<ButtonStyleButton>(button('Choose payment to deliver')).onPressed, isNull);
      }
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(server.statusChecks, 3);
      expect(find.text('₹450.00 received online'), findsOneWidget);

      await _complete(tester);
      expect((server.delivers.single.data as Map)['collectionMode'], 'ONLINE');
      expect(find.text('Delivered'), findsOneWidget);
    });

    testWidgets('already paid online on a later attempt: Deliver unlocked', (tester) async {
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: pod,
        collection: _collection(status: 'PAID', paymentId: 'pay_1'),
      );
      await _open(tester, server);
      expect(find.text('₹450.00 received online'), findsOneWidget);
      expect(find.text('How is the customer paying?'), findsNothing);
      await _complete(tester);
      expect((server.delivers.single.data as Map)['collectionMode'], 'ONLINE');
    });

    testWidgets('online delivery whose answer was lost resumes as delivered', (tester) async {
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: pod,
        collection: _collection(status: 'PAID', paymentId: 'pay_1'),
        deliverTimesOut: true,
      );
      await _open(tester, server);
      await _complete(tester);
      expect(server.delivers, hasLength(1));
      expect(find.text('Delivered'), findsOneWidget);
      expect(find.textContaining('confirmed by the server'), findsOneWidget);
    });

    testWidgets('the server refusing an unpaid ONLINE delivery is shown as it says', (tester) async {
      const msg = "Payment not received yet. Wait for the customer's payment or take cash.";
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: pod,
        collection: _collection(status: 'PAID'),
        deliverRefusal: msg,
      );
      await _open(tester, server);
      server.collection = _collection(amount: 600, online: true);
      await _complete(tester);
      expect(find.textContaining(msg), findsOneWidget);
      await closeResultCard(tester);
      expect(server.collectionReads, 2, reason: 'what is due is read again');
      expect(find.text('₹600.00'), findsOneWidget);
      expect(find.text('How is the customer paying?'), findsOneWidget);
    });

    testWidgets('a cash delivery refused because the customer paid online reads the collection again', (tester) async {
      const msg = 'Customer already paid ₹450.00 online. Deliver as Online and return any cash taken.';
      final server = _Server(
        roles: ['DELIVERY_PERSON'],
        existingPod: pod,
        collection: _collection(),
        deliverRefusal: msg,
      );
      await _open(tester, server);
      await tester.tap(find.text('Cash (or UPI to you)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('I collected ₹450.00 cash from the customer'));
      await tester.pumpAndSettle();
      server.collection = _collection(status: 'PAID', paymentId: 'pay_1');
      await _complete(tester);
      expect(find.textContaining(msg), findsOneWidget);
      await closeResultCard(tester);
      expect(server.collectionReads, 2, reason: 'what is due is read again after any refusal');
      expect(find.text('₹450.00 received online'), findsOneWidget);
    });

    testWidgets('collection not readable: Deliver blocked, Retry reads it again', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON'], existingPod: pod)..collectionFailures = 1;
      await _open(tester, server);
      expect(find.textContaining('Collection could not be read'), findsOneWidget);
      expect(find.text('Complete delivery'), findsNothing, reason: 'never read as nothing to collect');

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(server.collectionReads, 2);
      expect(tester.widget<ButtonStyleButton>(button('Complete delivery')).onPressed, isNotNull);
    });

    testWidgets('after delivery nothing is collected and nothing is read', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON'], collection: _collection());
      await _open(tester, server, route: '/pod?shipmentId=s1&after=1');
      expect(server.collectionReads, 0);
      expect(find.text('How is the customer paying?'), findsNothing);
    });
  });

  group('Android closes the app while the camera is open', () {
    String draftJson({String target = 'pod', String userId = 'user-1', DateTime? savedAt, bool after = false}) =>
        jsonEncode(
          PodDraft(
            userId: userId,
            shipmentId: 's1',
            afterDelivery: after,
            target: target == 'proof' ? PodPhotoTarget.proof : PodPhotoTarget.pod,
            gallery: false,
            receiver: 'Sita (neighbour)',
            remarks: 'Left at gate',
            savedAt: savedAt ?? DateTime.now(),
          ).toJson(),
        );

    testWidgets('the camera keeps a draft only while it is open', (tester) async {
      String? during;
      final server = _Server();
      await _open(
        tester,
        server,
        picker: (_) async {
          during = (await SharedPreferences.getInstance()).getString('pod.cameraDraft');
          return _jpegPhoto;
        },
      );
      await tester.enterText(find.widgetWithText(TextField, 'Ravi Kumar'), 'Sita (neighbour)');
      await tester.tap(find.text('Take delivery photo'));
      await tester.pumpAndSettle();

      final draft = PodDraft.fromJson(jsonDecode(during!))!;
      expect(draft.shipmentId, 's1');
      expect(draft.userId, 'user-1');
      expect(draft.receiver, 'Sita (neighbour)');
      expect(draft.target, PodPhotoTarget.pod);
      expect((await SharedPreferences.getInstance()).getString('pod.cameraDraft'), isNull, reason: 'cleared after');
    });

    testWidgets('next start reopens the POD with the draft and the photo, ready to upload', (tester) async {
      final server = _Server();
      await _open(
        tester,
        server,
        route: null,
        prefs: {'pod.cameraDraft': draftJson()},
        lostPhoto: () async => _jpegPhoto,
      );

      expect(find.byType(PodPage), findsOneWidget, reason: 'reopened by itself');
      expect(find.text('Sita (neighbour)'), findsOneWidget);
      expect(find.text('Retake'), findsOneWidget, reason: 'the photo is back');
      expect((await SharedPreferences.getInstance()).getString('pod.cameraDraft'), isNull);

      await tester.tap(find.text('Upload POD'));
      await tester.pumpAndSettle();
      final fields = Map.fromEntries((server.uploads.single.data as FormData).fields);
      expect(fields['receiverName'], 'Sita (neighbour)');
      expect(fields['capturedAt'], isNotNull, reason: 'a camera photo is stamped');
    });

    testWidgets('a delivery person gets the POD back once duty is restored', (tester) async {
      final server = _Server(roles: ['DELIVERY_PERSON']);
      await _open(
        tester,
        server,
        route: null,
        prefs: {'pod.cameraDraft': draftJson()},
        lostPhoto: () async => _jpegPhoto,
        fix: const PodFix(lat: 1, lng: 2, accuracyM: 3),
      );

      expect(find.byType(PodPage), findsOneWidget);
      expect(find.text('Retake'), findsOneWidget);
    });

    testWidgets('a proof photo taken then is uploaded as a proof photo', (tester) async {
      final server = _Server();
      await _open(
        tester,
        server,
        route: null,
        prefs: {'pod.cameraDraft': draftJson(target: 'proof')},
        lostPhoto: () async => _jpegPhoto,
      );

      expect(server.uploads, isEmpty, reason: 'not used as the POD photo');
      expect(find.text('Take delivery photo'), findsOneWidget);
      expect(server.proofUploads, hasLength(1));
    });

    testWidgets('an after-delivery draft reopens in after-delivery mode', (tester) async {
      final server = _Server(status: 'DELIVERED', roles: ['DELIVERY_PERSON']);
      await _open(
        tester,
        server,
        route: null,
        prefs: {'pod.cameraDraft': draftJson(after: true)},
        lostPhoto: () async => _jpegPhoto,
      );

      expect(find.textContaining('POD is only for shipments out for delivery'), findsNothing);
      expect(find.text('Retake'), findsOneWidget, reason: 'the photo is back');
    });

    testWidgets('photo not recoverable: the page says so instead of failing silently', (tester) async {
      await _open(tester, _Server(), route: null, prefs: {'pod.cameraDraft': draftJson()});

      expect(find.byType(PodPage), findsOneWidget);
      expect(find.textContaining('closed while the camera was open'), findsOneWidget);
      expect(find.text('Sita (neighbour)'), findsOneWidget, reason: 'typed details are kept');
    });

    testWidgets('an old draft or another person\'s draft is ignored', (tester) async {
      await _open(
        tester,
        _Server(),
        route: null,
        prefs: {'pod.cameraDraft': draftJson(savedAt: DateTime.now().subtract(const Duration(hours: 2)))},
        lostPhoto: () async => _jpegPhoto,
      );
      expect(find.byType(PodPage), findsNothing);

      await _open(
        tester,
        _Server(),
        route: null,
        prefs: {'pod.cameraDraft': draftJson(userId: 'someone-else')},
        lostPhoto: () async => _jpegPhoto,
      );
      expect(find.byType(PodPage), findsNothing);
    });
  });

  testWidgets('camera that cannot open shows why', (tester) async {
    await _open(tester, _Server(), picker: (_) async => throw PlatformException(code: 'camera_access_denied'));
    await tester.tap(find.text('Take delivery photo'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Camera permission is off'), findsOneWidget);
  });

  group('compression', () {
    test('a large camera photo becomes an upright JPEG of at most 1600 px', () {
      final big = img.Image(width: 4000, height: 3000);
      big.exif.imageIfd.orientation = 6; // stored sideways, as many phones do
      final out = img.decodeJpg(compressPhoto(Uint8List.fromList(img.encodeJpg(big, quality: 95))))!;

      expect((out.width, out.height), (1200, 1600), reason: 'rotated upright, long side 1600');
    });

    test('a PNG from the gallery is sent as JPEG', () {
      final png = Uint8List.fromList(img.encodePng(img.Image(width: 800, height: 600)));
      final out = compressPhoto(png);
      expect(img.findDecoderForData(out), isA<img.JpegDecoder>());
    });

    test('not an image is a clear error', () {
      expect(() => compressPhoto(Uint8List.fromList([1, 2, 3])), throwsFormatException);
    });
  });
}
