import 'dart:async';
import 'dart:typed_data';

import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/fakes.dart';

final _photo = Uint8List.fromList(img.encodeJpg(img.Image(width: 60, height: 40)));

class _Server {
  _Server({this.status = 'DELIVERED', int stored = 0}) {
    for (var i = 0; i < stored; i++) {
      _store(by: 'someone-else');
    }
  }

  final String status;

  /// Newest first, as the server answers.
  final files = <Map<String, dynamic>>[];
  final uploads = <RequestOptions>[];
  var _next = 0;

  /// What happens to the upload with this number (1-based): saved with the answer lost, lost before it was
  /// saved, or refused.
  final savedButLost = <int>{};
  final neverSaved = <int>{};
  final refused = <int>{};
  var listFails = false;

  /// The list cannot be read after the next lost upload.
  var offlineAfterLoss = false;

  void _store({String by = 'user-1'}) {
    _next++;
    files.insert(0, {
      'id': 'f$_next',
      'type': 'POD',
      'url': '/api/v1/files/f$_next.jpg',
      'pdf': false,
      'uploadedAt': '2026-12-22T05:00:00Z',
      'uploadedBy': by,
      'uploadedByName': 'Test Clerk',
    });
  }

  Future<FakeResponse> handle(RequestOptions r) async {
    switch (r.path) {
      case '/api/v1/shipments/s1':
      case '/api/v1/shipments/track/AWB1':
        return (
          status: 200,
          body: ok({
            'id': 's1',
            'shipmentNumber': 'BK-1',
            'trackingNumber': 'AWB1',
            'status': status,
            'receiverName': 'Ravi Kumar',
          }),
        );
      case '/api/v1/shipments/s1/pod/verification':
        return (status: 404, body: errorBody('No POD', code: 'NOT_FOUND'));
      case '/api/v1/shipment-movement/s1/pod-files':
        if (r.method == 'GET') {
          return listFails ? (status: 500, body: errorBody('down')) : (status: 200, body: ok([...files]));
        }
        uploads.add(r);
        final n = uploads.length;
        if (refused.contains(n)) return (status: 400, body: errorBody('Up to 20 POD/proof files per shipment.'));
        if (!neverSaved.contains(n)) _store();
        if (savedButLost.contains(n) || neverSaved.contains(n)) {
          listFails = offlineAfterLoss;
          throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        }
        return (status: 200, body: ok([...files]));
      case '/api/v1/me/duty':
        return (status: 200, body: ok(null));
      default:
        return (status: 200, body: ok(<Object>[]));
    }
  }
}

Future<void> _open(
  WidgetTester t,
  _Server server, {
  String route = '/pod?shipmentId=s1',
  int picks = 3,
  List<String> roles = const ['BRANCH_MANAGER'],
  List<String> permissions = const ['SHIPMENT_READ', 'DELIVERY_UPLOAD'],
}) async {
  final c = await pumpSignedInApp(
    t,
    server.handle,
    roles: roles,
    permissions: permissions,
    overrides: [
      podMultiImagePickerProvider.overrideWithValue(() async => [for (var i = 0; i < picks; i++) _photo]),
      podImagePickerProvider.overrideWithValue((_) async => _photo),
      podLocationProvider.overrideWithValue(() async => null),
      dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation()),
    ],
  );
  t.view.physicalSize = const Size(420, 1800);
  unawaited(c.read(routerProvider).push(route));
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String text) async {
  await t.ensureVisible(find.text(text).last);
  await t.tap(find.text(text).last);
  await t.pumpAndSettle();
}

/// The result card closes by itself.
Future<void> _settleCard(WidgetTester t) async {
  await t.pump(const Duration(seconds: 3));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('delivered shipment: several gallery photos are uploaded as POD files', (t) async {
    final server = _Server();
    await _open(t, server);
    expect(find.text('Take delivery photo'), findsNothing, reason: 'the server takes no second delivery photo');

    await _tap(t, 'Gallery');
    expect(server.uploads, isEmpty, reason: 'the photos are shown first');
    await _tap(t, 'Upload 3 photos');

    expect(server.uploads, hasLength(3));
    for (final u in server.uploads) {
      final form = u.data as FormData;
      expect(Map.fromEntries(form.fields)['type'], 'POD');
      expect(form.files.single.key, 'files');
      expect(form.files.single.value.filename, endsWith('.jpg'));
    }
    expect(find.text('3 POD photos uploaded.'), findsOneWidget);
    await _settleCard(t);
    expect(find.text('Uploaded: 3 of 20'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('camera photos add up, and one can be removed before the upload', (t) async {
    final server = _Server();
    await _open(t, server);
    await _tap(t, 'Camera');
    await _tap(t, 'Camera');
    expect(find.text('Upload 2 photos'), findsOneWidget);
    await t.tap(find.byTooltip('Remove photo').first);
    await t.pumpAndSettle();
    await _tap(t, 'Upload 1 photo');
    expect(server.uploads, hasLength(1));
    await _settleCard(t);
  });

  testWidgets('a delivered shipment found by its number can take POD files too', (t) async {
    await _open(t, _Server(), route: '/pod');
    await t.enterText(find.byType(TextField).first, 'AWB1');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('Gallery'), findsOneWidget);
    expect(find.text('Uploaded: 0 of 20'), findsOneWidget);
  });

  testWidgets('photos over the limit of 20 are left out, and the person is told', (t) async {
    final server = _Server(stored: 18);
    await _open(t, server);
    await _tap(t, 'Gallery');
    expect(find.text('Upload 2 photos'), findsOneWidget);
    expect(find.textContaining('1 photo was left out'), findsOneWidget);
  });

  testWidgets('a refused photo stops the upload and stays for another try', (t) async {
    final server = _Server()..refused.add(2);
    await _open(t, server);
    await _tap(t, 'Gallery');
    await _tap(t, 'Upload 3 photos');
    expect(server.uploads, hasLength(2));
    expect(find.textContaining('1 of 3 uploaded.'), findsOneWidget);
    expect(find.text('Upload 2 photos'), findsOneWidget);
  });

  testWidgets('answer lost but photo saved: it is not sent twice', (t) async {
    final server = _Server()..savedButLost.add(2);
    await _open(t, server);
    await _tap(t, 'Gallery');
    await _tap(t, 'Upload 3 photos');
    expect(server.uploads, hasLength(3));
    expect(server.files, hasLength(3));
    expect(find.text('3 POD photos uploaded.'), findsOneWidget);
    await _settleCard(t);
  });

  testWidgets('answer lost and list unreadable: the next try checks before sending again', (t) async {
    final server = _Server()
      ..savedButLost.add(1)
      ..offlineAfterLoss = true;
    await _open(t, server);
    await _tap(t, 'Gallery');
    await _tap(t, 'Upload 3 photos');
    expect(server.uploads, hasLength(1));
    await _tap(t, 'OK');

    server
      ..listFails = false
      ..offlineAfterLoss = false;
    await _tap(t, 'Upload 3 photos');
    expect(server.files, hasLength(3));
    expect(server.uploads, hasLength(3));
    await _settleCard(t);
  });

  testWidgets('photo never reached the server: it stays for another try', (t) async {
    final server = _Server()..neverSaved.add(1);
    await _open(t, server, picks: 1);
    await _tap(t, 'Gallery');
    await _tap(t, 'Upload 1 photo');
    expect(server.files, isEmpty);
    await _tap(t, 'OK');
    await _tap(t, 'Upload 1 photo');
    expect(server.files, hasLength(1));
    await _settleCard(t);
  });

  testWidgets('uploaded files that could not be read: retry before adding', (t) async {
    final server = _Server(stored: 1)..listFails = true;
    await _open(t, server);
    expect(find.text('Gallery'), findsNothing);
    server.listFails = false;
    await _tap(t, 'Retry');
    expect(find.text('Uploaded: 1 of 20'), findsOneWidget);
    expect(find.text('Gallery'), findsOneWidget);
  });

  testWidgets('a delivery person adds photos to his delivered shipment through his own POD form', (t) async {
    await _open(t, _Server(), route: '/pod?shipmentId=s1&after=1', roles: const ['DELIVERY_PERSON']);
    expect(find.text('Take delivery photo'), findsOneWidget);
    expect(find.text('Proof photos (optional, up to 5)'), findsOneWidget);
    expect(find.text('Gallery'), findsNothing);
  });

  group('shipment page', () {
    testWidgets('delivered: shows the POD files and opens the upload', (t) async {
      final server = _Server(stored: 2);
      await _open(t, server, route: '/shipments/s1');
      await t.scrollUntilVisible(find.text('POD files (2)'), 200, scrollable: find.byType(Scrollable).first);
      await _tap(t, 'Add POD');
      expect(find.text('Uploaded: 2 of 20'), findsOneWidget);

      await _tap(t, 'Gallery');
      await _tap(t, 'Upload 3 photos');
      await _settleCard(t);
      await _tap(t, 'Done');
      expect(find.text('POD files (5)'), findsOneWidget);
    });

    testWidgets('a booking operator, without the POD permission, opens the delivery from the shipment', (t) async {
      await _open(
        t,
        _Server(status: 'BOOKED'),
        route: '/shipments/s1',
        roles: const ['BOOKING_OPERATOR'],
        permissions: const ['SHIPMENT_READ'],
      );
      await _tap(t, 'Mark delivered');
      expect(find.textContaining('Not out for delivery yet'), findsOneWidget);
    });

    testWidgets('no upload button for other roles without the POD permission', (t) async {
      await _open(
        t,
        _Server(),
        route: '/shipments/s1',
        roles: const ['ACCOUNTS'],
        permissions: const ['SHIPMENT_READ'],
      );
      expect(find.text('BK-1'), findsWidgets);
      expect(find.text('Add POD'), findsNothing);
    });

    testWidgets('before delivery staff get Mark delivered, a delivery person does not', (t) async {
      await _open(t, _Server(status: 'BOOKED'), route: '/shipments/s1');
      expect(find.text('Mark delivered'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await _open(
        t,
        _Server(status: 'BOOKED'),
        route: '/shipments/s1',
        roles: const ['DELIVERY_PERSON'],
      );
      expect(find.text('BK-1'), findsWidgets);
      expect(find.text('Mark delivered'), findsNothing);
    });

    testWidgets('no Add POD before delivery', (t) async {
      await _open(t, _Server(status: 'IN_SCAN'), route: '/shipments/s1');
      expect(find.text('Add POD'), findsNothing);
      expect(find.textContaining('POD files'), findsNothing);
    });
  });
}
