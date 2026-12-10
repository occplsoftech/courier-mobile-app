import 'package:branch_ops/features/drs/presentation/drs_camera.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/shell/smart_scan.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  const perms = [
    'SHIPMENT_READ',
    'MANIFEST_READ',
    'DELIVERY_READ',
    'DELIVERY_UPLOAD',
    'DELIVERY_DELIVER',
    'DASHBOARD_READ',
  ];
  late List<RequestOptions> seen;

  Map<String, dynamic> check(String n) => switch (n) {
    'MINE1' => {
      'ok': false,
      'mine': true,
      'shipmentId': 's-9',
      'trackingNumber': 'MINE1',
      'receiverName': 'Ravi',
      'area': '411001',
      'codAmount': 120,
      'reason': 'Already on your DRS.',
    },
    'FREE1' => {
      'ok': true,
      'shipmentId': 's-1',
      'trackingNumber': 'FREE1',
      'kind': 'LOCAL_BOOKING',
      'receiverName': 'Asha',
      'area': '411038',
    },
    _ => {'ok': false, 'trackingNumber': n, 'reason': 'On DRS-12 of Vikas.'},
  };

  FakeHandler server() {
    seen = [];
    return (r) async {
      seen.add(r);
      return switch (r.path) {
        '/api/v1/me/drs/check' => (status: 200, body: ok(check(r.queryParameters['number'] as String))),
        '/api/v1/me/duty' => (status: 200, body: ok(dutyJson())),
        '/api/v1/me/locations' => (status: 200, body: ok({'accepted': 0, 'dropped': 0})),
        '/api/v1/me/drs' || '/api/v1/me/thc' => (status: 200, body: ok([])),
        _ => (status: 200, body: ok(null)),
      };
    };
  }

  Future<ProviderContainer> open(WidgetTester t, String code) => pumpSignedInApp(
    t,
    server(),
    roles: const ['DELIVERY_OPERATOR'],
    permissions: perms,
    overrides: [
      dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation()),
      smartScanReaderProvider.overrideWithValue((_) async => code),
      drsCameraProvider.overrideWithValue((_) => const Text('camera on')),
    ],
  );

  Future<void> scan(WidgetTester t) async {
    await t.tap(find.byTooltip('Scan a parcel'));
    await t.pumpAndSettle();
  }

  testWidgets('a delivery boy has the Scan button', (t) async {
    await open(t, 'MINE1');
    expect(find.byTooltip('Scan a parcel'), findsOneWidget);
  });

  testWidgets('scanned shipment on my DRS: Deliver opens its POD', (t) async {
    final c = await open(t, ' mine1 ');
    await scan(t);
    expect(seen.last.queryParameters['number'], 'MINE1');
    expect(find.text('MINE1'), findsOneWidget);
    expect(find.text('Ravi · 411001'), findsOneWidget);
    expect(find.text('On your DRS'), findsOneWidget);
    expect(find.textContaining('120'), findsOneWidget, reason: 'COD to collect');
    expect(find.text('Could not deliver'), findsOneWidget);
    expect(find.text('Add to my DRS'), findsNothing);
    await t.tap(find.text('Deliver (POD)'));
    await t.pumpAndSettle();
    final at = c.read(routerProvider).state;
    expect(at.matchedLocation, '/pod');
    expect(at.uri.queryParameters['shipmentId'], 's-9');
  });

  testWidgets('scanned shipment free at my branch: Add to my DRS opens Make my DRS with it added', (t) async {
    final c = await open(t, 'FREE1');
    await scan(t);
    expect(find.text('Can go on your DRS'), findsOneWidget);
    expect(find.text('Deliver (POD)'), findsNothing);
    await t.tap(find.text('Add to my DRS'));
    await t.pumpAndSettle();
    expect(c.read(routerProvider).state.matchedLocation, '/drs/self');
    expect(find.text('FREE1'), findsOneWidget);
    expect(find.text('Take 1 on my DRS'), findsOneWidget);
  });

  testWidgets('scanned shipment that is not mine to touch: the reason, no actions', (t) async {
    await open(t, 'OTHER1');
    await scan(t);
    expect(find.text('On DRS-12 of Vikas.'), findsOneWidget);
    expect(find.text('Deliver (POD)'), findsNothing);
    expect(find.text('Add to my DRS'), findsNothing);
    expect(find.text('Scan another'), findsOneWidget);
  });
}
