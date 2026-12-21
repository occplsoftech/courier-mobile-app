import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _perms = [
  'COMPANY_READ',
  'BRANCH_READ',
  'MENU_READ',
  'SHIPMENT_READ',
  'MANIFEST_READ',
  'DELIVERY_READ',
  'DELIVERY_DELIVER',
  'DELIVERY_UPLOAD',
  'TRACKING_CREATE',
  'DASHBOARD_READ',
];

String _day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// On duty, with the device location faked (no platform channels).
List<Override> _onDuty() => [dutyLocationSourceProvider.overrideWithValue(FakeDutyLocation())];

void main() {
  late List<RequestOptions> seen;

  FakeHandler server({List<Map<String, dynamic>>? runs}) {
    seen = [];
    final today = DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1));
    final list =
        runs ??
        [
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(today),
            'drsNumber': 'DRS-001',
            'shipmentCount': 5,
            'deliveredCount': 2,
            'pendingCount': 3,
            'coLoaderId': null,
          },
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(yesterday),
            'drsNumber': 'DRS-000',
            'shipmentCount': 4,
            'deliveredCount': 4,
            'pendingCount': 0,
          },
        ];
    return (r) async {
      seen.add(r);
      return switch (r.path) {
        '/api/v1/me/drs' => (status: 200, body: ok(list)),
        // Release 2: runs open only on duty.
        '/api/v1/me/duty' => (status: 200, body: ok(dutyJson())),
        '/api/v1/me/locations' => (status: 200, body: ok({'accepted': 0, 'dropped': 0})),
        '/api/v1/me/thc' => (
          status: 200,
          body: ok([
            {
              'id': 'm-1',
              'manifestNumber': 'THC-77',
              'destinationCity': 'Pune',
              'status': 'DISPATCHED',
              'dispatchedAt': '2026-12-01T05:00:00Z',
              'shipmentCount': 12,
            },
          ]),
        ),
        '/api/v1/shipment-movement/drs/detail' => (
          status: 200,
          body: ok({
            'drsNumber': 'DRS-001',
            'shipments': [
              {'shipmentId': 's-1', 'trackingNumber': 'AWB1', 'status': 'OUT_FOR_DELIVERY', 'receiverName': 'Asha'},
            ],
          }),
        ),
        '/api/v1/branches/directory' => (
          status: 200,
          body: ok({
            'content': [
              {'id': 'branch-1', 'branchCode': 'KOP', 'branchName': 'Kolhapur', 'branchType': 'BRANCH'},
            ],
          }),
        ),
        _ => (status: 200, body: ok(null)),
      };
    };
  }

  testWidgets('home lists own runs and opens run', (t) async {
    await pumpSignedInApp(t, server(), roles: const ['DELIVERY_PERSON'], permissions: _perms, overrides: _onDuty());

    expect(find.text("Today's runs"), findsOneWidget);
    expect(find.text('DRS-001'), findsOneWidget);
    expect(find.text('DRS-000'), findsOneWidget);
    final req = seen.firstWhere((r) => r.path == '/api/v1/me/drs');
    expect(req.queryParameters['date'], _day(DateTime.now()));
    expect(find.byTooltip('Scan a parcel'), findsOneWidget, reason: 'his bar: Home, Scan, Menu');
    expect(find.text('Bookings'), findsNothing);

    await t.ensureVisible(find.text('DRS-000'));
    await t.pumpAndSettle();
    await t.tap(find.text('DRS-000'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    final yesterday = _day(DateTime.now().subtract(const Duration(days: 1)));
    final drsRun = seen.firstWhere((r) => r.path == '/api/v1/shipment-movement/drs/detail');
    expect(drsRun.queryParameters['runDate'], yesterday, reason: "opens the run's own date");
    expect(drsRun.queryParameters['deliveryUserId'], 'u-1');
  });

  testWidgets('Delivery Operator is a delivery boy: sees only own runs', (t) async {
    await pumpSignedInApp(
      t,
      server(),
      roles: const ['DELIVERY_OPERATOR'],
      permissions: const [..._perms, 'SHIPMENT_UPDATE', 'MANIFEST_RECEIVE', 'DELIVERY_UPDATE'],
      overrides: _onDuty(),
    );

    expect(find.text("Today's runs"), findsOneWidget);
    expect(find.text('DRS-001'), findsOneWidget);
    expect(seen.any((r) => r.path == '/api/v1/me/drs'), isTrue);
    expect(
      seen.any((r) => r.path == '/api/v1/shipment-movement/drs'),
      isFalse,
      reason: "never loads the whole branch's DRS list",
    );
    expect(find.byTooltip('Scan a parcel'), findsOneWidget, reason: 'his bar: Home, Scan, Menu');
  });

  testWidgets('run card shows failed count', (t) async {
    await pumpSignedInApp(
      t,
      server(
        runs: [
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(DateTime.now()),
            'drsNumber': 'DRS-001',
            'shipmentCount': 5,
            'deliveredCount': 2,
            'pendingCount': 1,
            'failedCount': 2,
          },
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(DateTime.now().subtract(const Duration(days: 1))),
            'drsNumber': 'DRS-000',
            'shipmentCount': 4,
            'deliveredCount': 4,
            'pendingCount': 0,
            'failedCount': 0,
          },
        ],
      ),
      roles: const ['DELIVERY_PERSON'],
      permissions: _perms,
    );

    expect(find.text('2 failed'), findsOneWidget);
    expect(find.text('0 failed'), findsNothing);
    expect(find.textContaining('failed'), findsOneWidget, reason: 'only the run with failures shows a chip');
  });

  testWidgets('run card marks a DRS I made myself as Self DRS', (t) async {
    t.view.physicalSize = const Size(1080, 6000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await pumpSignedInApp(
      t,
      server(
        runs: [
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(DateTime.now()),
            'drsNumber': 'DRS-002',
            'shipmentCount': 2,
            'pendingCount': 2,
            'selfMade': true,
          },
          {
            'deliveryUserId': 'u-1',
            'deliveryBranchId': 'branch-1',
            'runDate': _day(DateTime.now()),
            'drsNumber': 'DRS-001',
            'shipmentCount': 1,
            'pendingCount': 1,
          },
        ],
      ),
      roles: const ['DELIVERY_OPERATOR'],
      permissions: _perms,
    );

    expect(find.text('Self DRS'), findsOneWidget, reason: 'only the run the rider made himself');
  });

  testWidgets('THCs read-only', (t) async {
    await pumpSignedInApp(t, server(), roles: const ['DELIVERY_PERSON'], permissions: _perms, overrides: _onDuty());

    await t.scrollUntilVisible(find.text('My THCs'), 100);
    expect(find.text('My THCs'), findsOneWidget);
    await t.scrollUntilVisible(find.text('THC-77'), 100);
    expect(find.text('THC-77'), findsOneWidget);
    expect(find.textContaining('Pune'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('THC-77'), matching: find.byType(InkWell)),
      findsNothing,
      reason: 'no tap target',
    );
    final before = seen.length;
    await t.tap(find.text('THC-77'));
    await t.pump();
    expect(seen.length, before);
    expect(find.text('THC-77'), findsOneWidget);
  });

  testWidgets('no runs message', (t) async {
    await pumpSignedInApp(
      t,
      server(runs: const []),
      roles: const ['DELIVERY_PERSON'],
      permissions: _perms,
      overrides: _onDuty(),
    );
    expect(find.text('No runs assigned today'), findsOneWidget);
  });

  group('home refreshes by itself', () {
    Map<String, dynamic> run(String number, {bool selfMade = false}) => {
      'deliveryUserId': 'u-1',
      'deliveryBranchId': 'branch-1',
      'runDate': _day(DateTime.now()),
      'drsNumber': number,
      'shipmentCount': 1,
      'pendingCount': 1,
      'selfMade': selfMade,
    };
    int drsCalls() => seen.where((r) => r.path == '/api/v1/me/drs').length;

    testWidgets('every minute: a new DRS shows up with a message, nothing announced on first open', (t) async {
      final runs = [run('DRS-001')];
      await pumpSignedInApp(
        t,
        server(runs: runs),
        roles: const ['DELIVERY_PERSON'],
        permissions: _perms,
        overrides: _onDuty(),
      );
      expect(find.text('DRS-001'), findsOneWidget);
      expect(find.textContaining('New DRS assigned'), findsNothing);
      final before = drsCalls();

      runs.add(run('DRS-002'));
      await t.pump(const Duration(seconds: 59));
      expect(drsCalls(), before, reason: 'not before a minute');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(drsCalls(), before + 1);
      expect(find.text('DRS-002'), findsOneWidget);
      expect(find.text('New DRS assigned: DRS-002'), findsOneWidget);
    });

    testWidgets('a DRS he made himself is not announced; no change, no message', (t) async {
      final runs = [run('DRS-001')];
      await pumpSignedInApp(
        t,
        server(runs: runs),
        roles: const ['DELIVERY_PERSON'],
        permissions: _perms,
        overrides: _onDuty(),
      );
      await t.pump(const Duration(seconds: 60));
      await t.pumpAndSettle();
      expect(find.textContaining('New DRS assigned'), findsNothing);

      runs.add(run('DRS-SELF', selfMade: true));
      await t.pump(const Duration(seconds: 60));
      await t.pumpAndSettle();
      expect(find.text('DRS-SELF'), findsOneWidget);
      expect(find.textContaining('New DRS assigned'), findsNothing);
    });

    testWidgets('coming back to the app refreshes at once', (t) async {
      final runs = [run('DRS-001')];
      await pumpSignedInApp(
        t,
        server(runs: runs),
        roles: const ['DELIVERY_PERSON'],
        permissions: _perms,
        overrides: _onDuty(),
      );
      final before = drsCalls();
      runs.add(run('DRS-002'));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump(const Duration(minutes: 5));
      expect(drsCalls(), before, reason: 'no ticks while in the background');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(drsCalls(), before + 1);
      expect(find.text('New DRS assigned: DRS-002'), findsOneWidget);
    });
  });

  group('booking for a delivery person', () {
    testWidgets('without the booking permission there are no booking buttons and the routes go home', (t) async {
      final c = await pumpSignedInApp(
        t,
        server(),
        roles: const ['DELIVERY_PERSON'],
        permissions: _perms,
        overrides: _onDuty(),
      );
      expect(find.text('Cash booking'), findsNothing);
      expect(find.text('Credit booking'), findsNothing);
      c.read(routerProvider).go('/bookings/new');
      await t.pumpAndSettle();
      expect(c.read(routerProvider).state.matchedLocation, '/home');
      c.read(routerProvider).go('/bookings/quick');
      await t.pumpAndSettle();
      expect(c.read(routerProvider).state.matchedLocation, '/home');
    });

    testWidgets('with the booking permission: Cash booking and Credit booking open the booking screens', (t) async {
      final c = await pumpSignedInApp(
        t,
        server(),
        roles: const ['DELIVERY_PERSON'],
        permissions: [..._perms, 'SHIPMENT_CREATE'],
        overrides: _onDuty(),
      );
      expect(find.text('Cash booking'), findsOneWidget);
      expect(find.text('Credit booking'), findsOneWidget);
      c.read(routerProvider).go('/bookings/new');
      await t.pump(const Duration(seconds: 1));
      expect(c.read(routerProvider).state.matchedLocation, '/bookings/new');
      c.read(routerProvider).go('/bookings/quick');
      await t.pump(const Duration(seconds: 1));
      expect(c.read(routerProvider).state.matchedLocation, '/bookings/quick');
      await t.pump(const Duration(seconds: 1));
    });
  });

  testWidgets('booking route redirects home', (t) async {
    final c = await pumpSignedInApp(
      t,
      server(),
      roles: const ['DELIVERY_PERSON'],
      permissions: _perms,
      overrides: _onDuty(),
    );
    c.read(routerProvider).go('/bookings');
    await t.pumpAndSettle();
    expect(c.read(routerProvider).state.matchedLocation, '/home');
    c.read(routerProvider).go('/track');
    await t.pumpAndSettle();
    expect(c.read(routerProvider).state.matchedLocation, '/home');
    c.read(routerProvider).go('/pod');
    await t.pump();
    expect(c.read(routerProvider).state.matchedLocation, '/pod');
  });

  testWidgets('branch manager home unchanged', (t) async {
    await pumpSignedInApp(
      t,
      server(),
      roles: const ['BRANCH_MANAGER'],
      permissions: const ['DASHBOARD_READ', 'SHIPMENT_READ', 'SHIPMENT_CREATE'],
    );
    expect(find.text("Today's runs"), findsNothing);
    expect(find.text('Bookings'), findsWidgets);
  });

  testWidgets('drawer shows only Home, Upload POD and Sign out', (t) async {
    await pumpSignedInApp(t, server(), roles: const ['DELIVERY_PERSON'], permissions: _perms, overrides: _onDuty());
    await t.tap(find.byTooltip('Menu'));
    await t.pumpAndSettle();
    expect(find.text('Upload POD'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    for (final gone in [
      'Shipment Search',
      'Track Shipment',
      'Manifest Create',
      'Manifest Receive (In-scan)',
      'Delivery',
    ]) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.text('FINANCE'), findsNothing);
  });

  testWidgets('run page offers Deliver and Could not deliver for an out-for-delivery row', (t) async {
    await pumpSignedInApp(t, server(), roles: const ['DELIVERY_PERSON'], permissions: _perms, overrides: _onDuty());
    await t.tap(find.text('DRS-001'));
    await t.pumpAndSettle();
    expect(find.text('Deliver'), findsOneWidget);
    expect(find.text('Could not deliver'), findsOneWidget);
  });

  FakeHandler withWallet(FakeHandler base) => (r) async {
    if (r.path != '/api/v1/branch-wallet') return base(r);
    seen.add(r);
    return (status: 200, body: ok({'availableBalance': 12500.5, 'holdBalance': 0}));
  };

  testWidgets('no branch wallet for delivery person', (t) async {
    await pumpSignedInApp(t, withWallet(server()), roles: const ['DELIVERY_PERSON'], permissions: _perms);

    expect(seen.where((r) => r.path == '/api/v1/branch-wallet'), isEmpty, reason: 'endpoint must not be called');
    expect(find.byIcon(Icons.account_balance_wallet_outlined), findsNothing);
    expect(find.text('₹12,500.50'), findsNothing);

    await t.tap(find.byTooltip('Menu'));
    await t.pumpAndSettle();
    expect(find.text('₹12,500.50'), findsNothing);
    expect(find.textContaining('Wallet'), findsNothing);
    expect(seen.where((r) => r.path == '/api/v1/branch-wallet'), isEmpty);
  });

  testWidgets('branch manager still sees the branch wallet', (t) async {
    await pumpSignedInApp(
      t,
      withWallet(server()),
      roles: const ['BRANCH_MANAGER'],
      permissions: const ['DASHBOARD_READ', 'SHIPMENT_READ', 'SHIPMENT_CREATE'],
    );

    expect(seen.where((r) => r.path == '/api/v1/branch-wallet'), isNotEmpty);
    expect(find.text('₹12,500.50'), findsWidgets);
  });
}
