import 'dart:collection';

import 'package:branch_ops/core/widgets/scanner_page.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/drs/presentation/make_my_drs_page.dart';
import 'package:branch_ops/features/drs/presentation/new_drs_page.dart';
import 'package:branch_ops/features/pod/presentation/pod_page.dart';
import 'package:branch_ops/features/quick_scan/presentation/quick_scan_page.dart';
import 'package:branch_ops/features/scan/scan_and_act.dart';
import 'package:branch_ops/features/shipments/presentation/shipment_detail_page.dart';
import 'package:branch_ops/features/tracking/presentation/track_page.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  late Queue<String?> codes;
  late Map<String, String> status;
  late Map<String, Map<String, dynamic>> checks;
  // Shipments that exist only once the DRS check has issued them: number to status.
  late Map<String, String> issues;
  late bool offline;
  late List<String> asked;
  late bool badCheck;
  late bool slow;

  Map<String, dynamic> shipment(String awb) => {
    'id': 's-$awb',
    'shipmentNumber': 'S-$awb',
    'trackingNumber': awb,
    'status': status[awb],
    'receiverName': 'Asha',
    'currentLocationId': 'branch-1',
    'items': [],
  };

  FakeHandler server() => (r) async {
    asked.add(r.uri.toString());
    if (offline && r.path.startsWith('/api/v1/shipments')) {
      throw DioException.connectionError(requestOptions: r, reason: 'down');
    }
    if (r.path.startsWith('/api/v1/shipments/track/')) {
      if (slow) await Future<void>.delayed(const Duration(seconds: 1));
      final awb = r.path.split('/').last;
      if (!status.containsKey(awb)) return (status: 404, body: errorBody('Not found.'));
      return (status: 200, body: ok(shipment(awb)));
    }
    if (r.path.startsWith('/api/v1/shipments/s-')) {
      return (status: 200, body: ok(shipment(r.path.split('/s-').last)));
    }
    if (r.path == '/api/v1/shipments') {
      if (r.queryParameters.containsKey('search')) return (status: 404, body: errorBody('Not found.'));
      // Ready for delivery here: every IN_SCAN shipment.
      return (
        status: 200,
        body: ok({
          'content': [
            for (final e in status.entries)
              if (e.value == 'IN_SCAN') shipment(e.key),
          ],
        }),
      );
    }
    if (r.path == '/api/v1/me/drs/check') {
      final number = r.queryParameters['number'];
      if (issues.remove(number) case final issued?) status['$number'] = issued;
    }
    if (badCheck && r.path == '/api/v1/me/drs/check') return (status: 200, body: ok('not a check'));
    return switch (r.path) {
      '/api/v1/me/drs/check' => (
        status: 200,
        body: ok(checks[r.queryParameters['number']] ?? {'ok': false, 'reason': 'Not at your branch.'}),
      ),
      '/api/v1/me/duty' => (status: 200, body: ok(dutyJson())),
      '/api/v1/me/locations' => (status: 200, body: ok({'accepted': 0, 'dropped': 0})),
      '/api/v1/me/thc' || '/api/v1/me/drs' => (status: 200, body: ok([])),
      _ => (status: 200, body: ok(null)),
    };
  };

  final scanner = shipmentScannerProvider.overrideWithValue((_) async => codes.isEmpty ? null : codes.removeFirst());

  Future<void> rider(WidgetTester t) => pumpSignedInApp(
    t,
    server(),
    roles: const ['DELIVERY_OPERATOR'],
    permissions: const ['SHIPMENT_READ', 'DELIVERY_READ', 'DELIVERY_UPLOAD', 'DELIVERY_DELIVER', 'DASHBOARD_READ'],
    overrides: [scanner, dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation())],
  );

  Future<void> office(WidgetTester t, {List<String> permissions = const ['SHIPMENT_READ', 'DELIVERY_ASSIGN']}) =>
      pumpSignedInApp(t, server(), permissions: permissions, overrides: [scanner]);

  Future<void> scan(WidgetTester t, String code) async {
    codes.add(code);
    await t.tap(find.byTooltip('Scan a parcel'));
    await t.pumpAndSettle();
  }

  setUp(() {
    codes = Queue();
    status = {};
    checks = {};
    issues = {};
    offline = false;
    asked = [];
    badCheck = false;
    slow = false;
  });

  group('delivery boy', () {
    testWidgets('has Scan in a bottom bar', (t) async {
      await rider(t);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byTooltip('Scan a parcel'), findsOneWidget);
    });

    testWidgets('a shipment on his DRS: Deliver opens POD for it', (t) async {
      status['AWB1'] = 'OUT_FOR_DELIVERY';
      checks['AWB1'] = {'ok': false, 'mine': true, 'shipmentId': 's-AWB1', 'trackingNumber': 'AWB1'};
      await rider(t);
      await scan(t, 'AWB1');
      expect(find.text('S-AWB1'), findsOneWidget, reason: 'the shipment no. is shown, not the AWB');
      expect(find.text('AWB1'), findsNothing);
      expect(find.text('Asha'), findsOneWidget);
      expect(find.text('Deliver'), findsOneWidget);
      expect(find.text('Not delivered'), findsOneWidget);
      await t.tap(find.text('Deliver'));
      await t.pumpAndSettle();
      expect(t.widget<PodPage>(find.byType(PodPage)).shipmentId, 's-AWB1');
    });

    testWidgets('while looking up a scan, the AWB from the barcode is not shown', (t) async {
      status['AWB1'] = 'OUT_FOR_DELIVERY';
      slow = true;
      await rider(t);
      codes.add('AWB1');
      await t.tap(find.byTooltip('Scan a parcel'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('Looking up the shipment…'), findsOneWidget);
      expect(find.textContaining('AWB1'), findsNothing);
      await t.pumpAndSettle();
    });

    testWidgets('Not delivered from a scan names the shipment no., not the AWB', (t) async {
      status['AWB1'] = 'OUT_FOR_DELIVERY';
      checks['AWB1'] = {'ok': false, 'mine': true, 'shipmentId': 's-AWB1', 'trackingNumber': 'AWB1'};
      await rider(t);
      await scan(t, 'AWB1');
      await t.tap(find.text('Not delivered'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Other'));
      await t.tap(find.text('Other'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'Gate locked');
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(find.text('Record failed delivery?'), findsOneWidget);
      expect(find.textContaining('S-AWB1: Other'), findsOneWidget);
      expect(find.textContaining(RegExp(r'(^|\s)AWB1:')), findsNothing);
    });

    testWidgets('a customer booking still waiting as a pickup: the check issues it, then Take on my DRS', (t) async {
      issues['OCC100'] = 'BOOKED';
      checks['OCC100'] = {
        'ok': true,
        'shipmentId': 's-OCC100',
        'trackingNumber': 'OCC100',
        'shipmentNumber': 'S-OCC100',
      };
      await rider(t);
      await scan(t, 'OCC100');
      expect(find.text('S-OCC100'), findsOneWidget);
      expect(find.text('Take on my DRS'), findsOneWidget);
    });

    testWidgets('a customer pickup of another branch: says why', (t) async {
      checks['OCC101'] = {'ok': false, 'reason': 'Only a pickup request: the branch has to book it first.'};
      await rider(t);
      await scan(t, 'OCC101');
      expect(find.text('Only a pickup request: the branch has to book it first.'), findsOneWidget);
      expect(find.text('Take on my DRS'), findsNothing);
    });

    testWidgets('a free one at his branch: Take on my DRS', (t) async {
      status['AWB2'] = 'IN_SCAN';
      checks['AWB2'] = {'ok': true, 'shipmentId': 's-AWB2', 'trackingNumber': 'AWB2', 'shipmentNumber': 'S-AWB2'};
      await rider(t);
      await scan(t, 'AWB2');
      expect(find.text('Take on my DRS'), findsOneWidget);
      expect(find.text('Deliver'), findsNothing);
      await t.tap(find.text('Take on my DRS'));
      await t.pumpAndSettle();
      expect(find.byType(MakeMyDrsPage), findsOneWidget);
      expect(find.text('S-AWB2'), findsOneWidget, reason: 'already on the list to take, by its shipment no.');
      expect(find.text('AWB2'), findsNothing);
      expect(asked.where((u) => u.contains('/me/drs/check?number=AWB2')), hasLength(2));
    });

    testWidgets('someone else\'s: the reason and Open shipment only', (t) async {
      status['AWB3'] = 'OUT_FOR_DELIVERY';
      checks['AWB3'] = {'ok': false, 'mine': false, 'reason': 'On another DRS.'};
      await rider(t);
      await scan(t, 'AWB3');
      expect(find.text('On another DRS.'), findsOneWidget);
      expect(find.text('Deliver'), findsNothing);
      await t.tap(find.text('Open shipment'));
      await t.pumpAndSettle();
      expect(find.byType(ShipmentDetailPage), findsOneWidget);
    });
  });

  testWidgets('a broken check answer still shows the shipment, to open', (t) async {
    status['AWB8'] = 'OUT_FOR_DELIVERY';
    badCheck = true;
    await rider(t);
    await scan(t, 'AWB8');
    expect(find.text('S-AWB8'), findsOneWidget);
    expect(find.text('Open shipment'), findsOneWidget);
  });

  group('office user', () {
    testWidgets('one scan choice goes straight to the camera; Track opens tracking', (t) async {
      status['AWB4'] = 'OUT_FOR_DELIVERY';
      await office(t, permissions: const ['SHIPMENT_READ']);
      await scan(t, 'AWB4');
      expect(find.text('Track'), findsOneWidget);
      await t.tap(find.text('Track'));
      await t.pumpAndSettle();
      expect(t.widget<TrackPage>(find.byType(TrackPage)).initialAwb, 'AWB4');
    });

    testWidgets('arrived, not in-scanned: In-scan, from "Scan a shipment"', (t) async {
      status['AWB5'] = 'DISPATCHED';
      await office(t, permissions: const ['SHIPMENT_READ', 'MANIFEST_RECEIVE']);
      codes.add('AWB5');
      await t.tap(find.byTooltip('Scan a parcel'));
      await t.pumpAndSettle();
      await t.tap(find.text('Scan a shipment'));
      await t.pumpAndSettle();
      await t.tap(find.text('In-scan'));
      await t.pumpAndSettle();
      expect(find.byType(QuickScanPage), findsOneWidget);
      expect(asked.where((u) => u.contains('/shipments/track/AWB5')), hasLength(2), reason: 'opened on it');
      expect(find.text('No shipment found for AWB5.'), findsNothing);
    });

    testWidgets('free at my branch: Add to a DRS', (t) async {
      status['AWB6'] = 'IN_SCAN';
      await office(t);
      await scan(t, 'AWB6');
      expect(find.text('Add to a DRS'), findsOneWidget);
      await t.tap(find.text('Add to a DRS'));
      await t.pumpAndSettle();
      expect(find.byType(NewDrsPage), findsOneWidget);
      expect(find.text('S-AWB6 added.'), findsOneWidget);
    });
  });

  group('trouble', () {
    testWidgets('unknown number: says so, Scan again scans again', (t) async {
      status['AWB7'] = 'DELIVERED';
      await office(t, permissions: const ['SHIPMENT_READ']);
      await scan(t, 'NOPE');
      expect(find.text('No shipment with this number'), findsOneWidget);
      codes.add('AWB7');
      await t.tap(find.text('Scan again'));
      await t.pumpAndSettle();
      expect(find.text('View POD'), findsOneWidget);
    });

    testWidgets('no network: the error and Scan again, nothing else', (t) async {
      offline = true;
      await office(t, permissions: const ['SHIPMENT_READ']);
      await scan(t, 'AWB1');
      expect(find.text('No shipment with this number'), findsNothing);
      expect(find.text('Scan again'), findsOneWidget);
      expect(find.text('Track'), findsNothing);
    });

    testWidgets('the camera closed without a code: nothing opens', (t) async {
      await office(t, permissions: const ['SHIPMENT_READ']);
      await t.tap(find.byTooltip('Scan a parcel'));
      await t.pumpAndSettle();
      expect(find.text('Scan again'), findsNothing);
    });
  });

  testWidgets('Type no. gives back the typed number; empty gives nothing', (t) async {
    String? got = 'unset';
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => TextButton(onPressed: () async => got = await askShipmentNo(c), child: const Text('go')),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('typed-shipment-no')), ' AWB9 ');
    await t.tap(find.text('Find'));
    await t.pumpAndSettle();
    expect(got, 'AWB9');

    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    await t.tap(find.text('Find'));
    await t.pumpAndSettle();
    expect(got, isNull);
  });
}
