import 'dart:async';
import 'dart:typed_data';

import 'package:branch_ops/features/pod/presentation/pod_photo_crop.dart';
import 'package:branch_ops/app.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/features/pod/data/pod_stamp.dart';
import 'package:branch_ops/features/pod/presentation/proof_photos_section.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

const _title = 'Proof photos (optional, up to 5)';

final _jpegPhoto = Uint8List.fromList(img.encodeJpg(img.Image(width: 600, height: 400)));

Map<String, dynamic> _shipment(String status) => {
  'id': 's1',
  'shipmentNumber': 'BK-1',
  'trackingNumber': 'AWB1',
  'status': status,
  'receiverName': 'Ravi Kumar',
};

Map<String, dynamic> _proofJson(int n) => {
  'id': 'p$n',
  'url': 'https://files.test/p$n.jpg',
  'capturedAt': '2026-12-01T10:15:30Z',
  'latitude': 12.9716,
  'longitude': 77.5946,
  'accuracyM': 12,
  'locationAvailable': true,
  'uploadedAt': '2026-12-01T10:15:32Z',
};

class _Server {
  _Server({this.status = 'OUT_FOR_DELIVERY', this.roles = const ['BOOKING_OPERATOR'], this.proofGate});

  final String status;
  final List<String> roles;

  /// When set, proof uploads wait for it before answering.
  final Completer<void>? proofGate;

  /// Answers for the next proof uploads, in order; empty means success.
  final failures = <FakeResponse>[];
  final proofs = <RequestOptions>[];
  final delivers = <RequestOptions>[];
  var stored = 0;
  var getFails = false;

  /// What GET returns (newest first); empty by default.
  final existing = <Map<String, dynamic>>[];

  Future<FakeResponse> handle(RequestOptions r) async {
    switch (r.path) {
      case '/api/v1/auth/refresh':
        return (
          status: 200,
          body: ok(loginJson(permissions: ['SHIPMENT_READ', 'DELIVERY_UPLOAD', 'DELIVERY_DELIVER'], roles: roles)),
        );
      case '/api/v1/shipments/s1':
      case '/api/v1/shipments/track/AWB1':
        return (status: 200, body: ok(_shipment(status)));
      case '/api/v1/shipments/s1/pod/verification':
        return (
          status: 200,
          body: ok({'id': 'pod-0', 'verificationStatus': 'PENDING', 'capturedAt': '2026-12-01T10:15:30Z'}),
        );
      case '/api/v1/shipments/s1/pod/proof-photos':
        if (r.method == 'GET') {
          return getFails ? (status: 500, body: errorBody('down')) : (status: 200, body: ok(existing));
        }
        proofs.add(r);
        if (proofGate != null) await proofGate!.future;
        if (failures.isNotEmpty) return failures.removeAt(0);
        stored++;
        return (status: 200, body: ok([for (var i = 1; i <= stored; i++) _proofJson(i)]));
      case '/api/v1/me/duty':
        return (status: 200, body: ok(dutyJson())); // POD opens only on duty
      case '/api/v1/shipment-movement/s1/collection':
        return (status: 200, body: ok({'kind': 'NONE', 'amount': 0, 'onlineAvailable': false})); // nothing due
      case '/api/v1/shipment-movement/deliver':
        delivers.add(r);
        return (status: 200, body: ok(_shipment('DELIVERED')));
      default:
        return (status: 200, body: ok(<Object>[]));
    }
  }
}

Future<void> _open(
  WidgetTester tester,
  _Server server, {
  String route = '/pod?shipmentId=s1',
  PodFix? fix,
  Future<PodFix?> Function()? locate,
  Future<Uint8List> Function(Uint8List jpeg, PodStamp stamp)? stamp,
  List<ImageSource>? picked,
}) async {
  tester.view.physicalSize = const Size(420, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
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
        // The crop page needs real image decoding: keep the whole photo.
        podPhotoCropperProvider.overrideWithValue((_, photo, {required camera}) async => PodCropUse(photo)),
        podImagePickerProvider.overrideWithValue((source) async {
          picked?.add(source);
          return _jpegPhoto;
        }),
        podLocationProvider.overrideWithValue(locate ?? () async => fix),
        podClockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 1, 10, 15, 30)),
        podStampRunnerProvider.overrideWithValue(stamp ?? (jpeg, _) async => burnStamp(jpeg, _overlay)),
        podSurroundingsProvider.overrideWithValue((_) async => (place: null, map: null)),
        dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation()),
      ],
      child: const BranchOpsApp(),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
  unawaited(container.read(routerProvider).push(route));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String text, {bool settle = true}) async {
  await tester.ensureVisible(find.text(text));
  await tester.tap(find.text(text));
  settle ? await tester.pumpAndSettle() : await tester.pump();
}

OutlinedButton _button(WidgetTester tester, String label) => tester.widget<OutlinedButton>(
  find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w is OutlinedButton)),
);

/// Stands in for the drawn stamp: drawing needs real time, which the widget-test clock does not give.
final _overlay = StampOverlay(Uint8List(4 * 4 * 4), 4, 4);

void main() {
  testWidgets('proof section hidden until out-for-delivery shipment loaded', (tester) async {
    await _open(tester, _Server(), route: '/pod');
    expect(find.text(_title), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'AWB1');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(find.text('Add photo'), findsOneWidget);
  });

  testWidgets('proof section hidden for a shipment that is not out for delivery', (tester) async {
    await _open(tester, _Server(status: 'IN_SCAN'));
    expect(find.text(_title), findsNothing);
  });

  testWidgets('add photo uploads stamped bytes with capture fields', (tester) async {
    final server = _Server(roles: ['DELIVERY_PERSON']);
    late Uint8List stamped;
    PodStamp? text;
    await _open(
      tester,
      server,
      fix: const PodFix(lat: 12.9716, lng: 77.5946, accuracyM: 12),
      stamp: (jpeg, l) async {
        text = l;
        return stamped = burnStamp(jpeg, _overlay);
      },
    );
    await _tap(tester, 'Add photo');

    expect(server.proofs, hasLength(1));
    final form = server.proofs.single.data as FormData;
    final fields = Map.fromEntries(form.fields);
    expect(fields['capturedAt'], '2026-12-01T10:15:30.000Z');
    expect(fields['latitude'], '12.9716');
    expect(fields['longitude'], '77.5946');
    expect(fields['accuracyM'], '12');
    expect(fields['locationAvailable'], 'true');
    expect(form.files.single.key, 'photo');
    expect(form.files.single.value.length, stamped.length, reason: 'the stamped bytes are sent, not the raw photo');
    expect(text!.reference, contains('BK-1'), reason: 'the photo stamp shows the shipment number');
    expect(find.byIcon(Icons.error_outline), findsNothing);
  });

  testWidgets('add photo disabled at five', (tester) async {
    final server = _Server();
    await _open(tester, server);
    for (var i = 0; i < 5; i++) {
      expect(_button(tester, 'Add photo').onPressed, isNotNull, reason: 'photo ${i + 1}');
      await _tap(tester, 'Add photo');
    }
    expect(server.proofs, hasLength(5));
    expect(_button(tester, 'Add photo').onPressed, isNull);
    expect(_button(tester, 'Add from gallery').onPressed, isNull);
  });

  testWidgets('add photo disabled while a capture is in progress', (tester) async {
    final gate = Completer<Uint8List>();
    await _open(tester, _Server(), stamp: (_, _) => gate.future);
    await _tap(tester, 'Add photo', settle: false);
    await tester.pump();
    expect(_button(tester, 'Add photo').onPressed, isNull);
    gate.complete(_jpegPhoto);
    await tester.pumpAndSettle();
    expect(_button(tester, 'Add photo').onPressed, isNotNull);
  });

  testWidgets('failedProofRetry', (tester) async {
    final server = _Server()..failures.add((status: 500, body: errorBody('Storage is down.')));
    await _open(tester, server);
    await _tap(tester, 'Add photo');

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(_button(tester, 'Add photo').onPressed, isNotNull);

    await _tap(tester, 'Retry');
    expect(server.proofs, hasLength(2));
    final first = (server.proofs[0].data as FormData);
    final second = (server.proofs[1].data as FormData);
    expect(Map.fromEntries(second.fields), Map.fromEntries(first.fields), reason: 'same capture');
    expect(second.files.single.value.length, first.files.single.value.length, reason: 'same bytes');
    expect(find.text('Retry'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsNothing);
  });

  testWidgets('deliverWhileProofUploading', (tester) async {
    final gate = Completer<void>();
    final server = _Server(proofGate: gate);
    await _open(tester, server);
    await _tap(tester, 'Add photo', settle: false);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CircularProgressIndicator), findsWidgets, reason: 'thumbnail spinner');

    await _tap(tester, 'Complete delivery', settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Deliver without the remaining proof photos?'), findsOneWidget);
    await tester.tap(find.text('Wait'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Deliver without the remaining proof photos?'), findsNothing);
    expect(server.delivers, isEmpty);

    await _tap(tester, 'Complete delivery', settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Deliver'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Complete delivery?'), findsOneWidget, reason: 'the usual confirmation follows');
    await tester.tap(find.text('Complete'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(server.delivers, hasLength(1));
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('no proof dialog when nothing is pending', (tester) async {
    final server = _Server();
    await _open(tester, server);
    await _tap(tester, 'Add photo');
    await _tap(tester, 'Complete delivery');
    expect(find.text('Deliver without the remaining proof photos?'), findsNothing);
    expect(find.text('Complete delivery?'), findsOneWidget);
  });

  testWidgets('delivery person has no gallery for proof', (tester) async {
    await _open(tester, _Server(roles: ['DELIVERY_PERSON']));
    expect(find.text('Add photo'), findsOneWidget);
    expect(find.text('Add from gallery'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('gallery pick for other roles: no stamp, pick time, location unavailable', (tester) async {
    final server = _Server();
    var stamped = false;
    final picked = <ImageSource>[];
    await _open(
      tester,
      server,
      fix: const PodFix(lat: 1, lng: 2, accuracyM: 3),
      picked: picked,
      stamp: (jpeg, l) async {
        stamped = true;
        return jpeg;
      },
    );
    await _tap(tester, 'Add from gallery');

    expect(picked, [ImageSource.gallery]);
    expect(stamped, isFalse);
    final fields = Map.fromEntries((server.proofs.single.data as FormData).fields);
    expect(fields['capturedAt'], '2026-12-01T10:15:30.000Z');
    expect(fields['locationAvailable'], 'false');
    for (final k in ['latitude', 'longitude', 'accuracyM']) {
      expect(fields.containsKey(k), isFalse, reason: k);
    }
  });

  testWidgets('reopen shows this attempt\'s photos and counts them', (tester) async {
    final server = _Server()
      ..existing.addAll([
        {..._proofJson(3), 'currentAttempt': true},
        {..._proofJson(2), 'currentAttempt': true},
        {..._proofJson(1), 'currentAttempt': true},
        {..._proofJson(0), 'currentAttempt': false},
      ]);
    server.stored = 3;
    await _open(tester, server);
    expect(find.byType(Image), findsNWidgets(3), reason: 'three current thumbnails, the old attempt hidden');
    expect(_button(tester, 'Add photo').onPressed, isNotNull);
    await _tap(tester, 'Add photo');
    await _tap(tester, 'Add photo');
    expect(_button(tester, 'Add photo').onPressed, isNull, reason: '3 + 2 = 5');
  });

  testWidgets('a failed GET on reopen blocks nothing', (tester) async {
    final server = _Server()..getFails = true;
    await _open(tester, server);
    expect(find.text(_title), findsOneWidget);
    expect(_button(tester, 'Add photo').onPressed, isNotNull);
    await _tap(tester, 'Add photo');
    expect(server.proofs, hasLength(1));
  });

  testWidgets('retry sends the identical capturedAt', (tester) async {
    final server = _Server()..failures.add((status: 500, body: errorBody('Storage is down.')));
    await _open(tester, server);
    await _tap(tester, 'Add photo');
    await _tap(tester, 'Retry');
    String at(int i) => Map.fromEntries((server.proofs[i].data as FormData).fields)['capturedAt']!;
    expect(at(1), at(0));
    expect(at(0), '2026-12-01T10:15:30.000Z');
  });

  testWidgets('a refused photo is dropped, not kept for Retry', (tester) async {
    final server = _Server()..failures.add((status: 400, body: errorBody('Up to 5 proof photos per delivery.')));
    await _open(tester, server);
    await _tap(tester, 'Add photo');
    expect(find.text('Retry'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(_button(tester, 'Add photo').onPressed, isNotNull, reason: 'it no longer counts');
  });

  testWidgets('proof capture shows its progress inside the proof section', (tester) async {
    final gate = Completer<PodFix?>();
    await _open(tester, _Server(), locate: () => gate.future);
    await _tap(tester, 'Add photo', settle: false);
    await tester.pump();
    expect(
      find.descendant(of: find.byType(ProofPhotosSection), matching: find.text('Getting location…')),
      findsOneWidget,
    );
    gate.complete(null);
    await tester.pumpAndSettle();
    expect(find.text('Getting location…'), findsNothing);
  });

  testWidgets('Complete delivery during a proof capture asks first', (tester) async {
    final gate = Completer<PodFix?>();
    final server = _Server();
    await _open(tester, server, locate: () => gate.future);
    await _tap(tester, 'Add photo', settle: false);
    await tester.pump();

    await _tap(tester, 'Complete delivery', settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Deliver without the remaining proof photos?'), findsOneWidget);
    await tester.tap(find.text('Wait'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(server.delivers, isEmpty);
    gate.complete(null);
    await tester.pumpAndSettle();
  });

  testWidgets('server 400 message shown', (tester) async {
    const msg = 'Up to 5 proof photos per delivery.';
    final server = _Server()..failures.add((status: 400, body: errorBody(msg)));
    await _open(tester, server);
    await _tap(tester, 'Add photo');
    expect(find.text(msg), findsOneWidget);
  });
}
