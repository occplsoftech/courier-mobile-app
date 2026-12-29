import 'dart:async';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/shell/branch_header.dart';
import 'package:branch_ops/features/tracking/presentation/track_page.dart';
import 'package:branch_ops/router.dart';
import 'package:dio/dio.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  Future<FakeResponse> server(RequestOptions r) async => switch (r.path) {
    '/api/v1/dashboard/summary' => (
      status: 200,
      body: ok({
        'branchOverview': {
          'readyForManifest': 7,
          'manifestsAwaitingDispatch': 1,
          'podOverview': {'pendingUpload': 0},
        },
      }),
    ),
    _ => (status: 200, body: ok(<String, dynamic>{})),
  };

  test('greeting follows the clock and leaves out an e-mail address', () {
    expect(greeting(DateTime(2026, 1, 1, 9), 'Mohan Rao'), 'Good morning, Mohan');
    expect(greeting(DateTime(2026, 1, 1, 13), 'Mohan'), 'Good afternoon, Mohan');
    expect(greeting(DateTime(2026, 1, 1, 18), 'mohan@qa.test'), 'Good evening');
    expect(greeting(DateTime(2026, 1, 1, 18), ''), 'Good evening');
  });

  testWidgets('Do this next lists only waiting work this person may do', (t) async {
    await pumpSignedInApp(t, server, permissions: const ['SHIPMENT_READ', 'MANIFEST_CREATE', 'DELIVERY_UPLOAD']);
    expect(find.text('7 parcels to load'), findsOneWidget);
    expect(find.textContaining('to dispatch'), findsNothing, reason: 'no MANIFEST_DISPATCH');
    expect(find.textContaining('POD photo'), findsNothing, reason: 'none waiting');
  });

  testWidgets('one waiting item is not a plural', (t) async {
    await pumpSignedInApp(t, server, permissions: const ['MANIFEST_DISPATCH']);
    expect(find.text('1 manifest to dispatch'), findsOneWidget);
  });

  testWidgets('Home reads its counts again when it is shown after a change was sent, and only then', (t) async {
    var loads = 0;
    final c = await pumpSignedInApp(t, (r) async {
      if (r.path == '/api/v1/dashboard/summary') loads++;
      return server(r);
    });
    final router = c.read(routerProvider);
    Future<void> leaveAndReturn() async {
      unawaited(router.push('/track'));
      await t.pumpAndSettle();
      router.pop();
      await t.pumpAndSettle();
    }

    final first = loads;
    await leaveAndReturn();
    expect(loads, first, reason: 'nothing changed');

    unawaited(c.read(apiClientProvider).post<void>('/api/v1/anything', parse: (_) {}));
    await t.pumpAndSettle();
    await leaveAndReturn();
    expect(loads, first + 1);

    await leaveAndReturn();
    expect(loads, first + 1, reason: 'already up to date');
  });

  testWidgets('a number typed on Home opens tracking with it', (t) async {
    await pumpSignedInApp(t, server, permissions: const ['SHIPMENT_READ']);
    await t.enterText(find.byType(TextField), 'PUN-000006');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(t.widget<TrackPage>(find.byType(TrackPage)).initialAwb, 'PUN-000006');
  });

  testWidgets('Scan offers the scans this person may do', (t) async {
    await pumpSignedInApp(
      t,
      server,
      permissions: const ['SHIPMENT_READ', 'MANIFEST_RECEIVE'],
      roles: const ['BOOKING_OPERATOR'],
    );
    await t.tap(find.byTooltip('Scan a parcel'));
    await t.pumpAndSettle();
    expect(find.text('Find a shipment'), findsWidgets);
    expect(find.text('Quick Out Scan'), findsNothing, reason: 'hub staff only');
    await t.tap(find.text('Quick In-scan'));
    await t.pumpAndSettle();
    expect(find.text('Quick In-scan'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing, reason: 'the quick scan page is open');
  });

  testWidgets('no Scan button for an account that may scan nothing', (t) async {
    await pumpSignedInApp(t, server, permissions: const ['MANIFEST_DISPATCH']);
    expect(find.byTooltip('Scan a parcel'), findsNothing);
    expect(find.byType(NavigationDestination), findsNWidgets(4));
  });

  testWidgets('the Back key closes the open menu and stays in the app', (t) async {
    // Android 13 and later sends Back to the app only after the app has asked for it.
    bool? appHandlesBack;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.setFrameworkHandlesBack') appHandlesBack = call.arguments as bool;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpSignedInApp(t, server);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.tap(find.byTooltip('Menu'));
    await t.pumpAndSettle();
    expect(find.text('Sign out'), findsOneWidget);
    expect(appHandlesBack, isTrue);
    expect(await t.binding.handlePopRoute(), isTrue, reason: 'false hands Back to Android, which leaves the app');
    await t.pumpAndSettle();
    expect(find.text('Sign out'), findsNothing);
  });
}
