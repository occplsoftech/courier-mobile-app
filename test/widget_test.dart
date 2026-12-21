import 'package:branch_ops/app.dart';
import 'package:branch_ops/core/network/api_response.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/core/widgets/status_badge.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  Widget app(FakeAdapter adapter, {MemoryStore? store}) {
    Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
    return ProviderScope(
      retry: (_, _) => null,
      overrides: [
        secureStoreProvider.overrideWithValue(store ?? MemoryStore()),
        bareDioProvider.overrideWith((ref) => dio()),
        dioProvider.overrideWith((ref) {
          final d = dio();
          d.interceptors.add(AuthInterceptor(d, () => ref.read(tokenSourceProvider)));
          return d;
        }),
        tokenSourceProvider.overrideWith((ref) => ref.watch(authControllerProvider.notifier)),
      ],
      child: const BranchOpsApp(),
    );
  }

  testWidgets('no saved session opens the login screen', (tester) async {
    await tester.pumpWidget(app(FakeAdapter((_) async => (status: 500, body: null))));
    await tester.pumpAndSettle();

    expect(find.text('Sign in with your branch account'), findsOneWidget);
  });

  testWidgets('the app is called Saarthi', (tester) async {
    await tester.pumpWidget(app(FakeAdapter((_) async => (status: 500, body: null))));
    await tester.pumpAndSettle();

    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).title, 'Saarthi');
    expect(find.text('Saarthi'), findsOneWidget, reason: 'login screen heading');
    expect(find.textContaining('Courier Pro'), findsNothing);
  });

  testWidgets('login validates fields, then shows the server error', (tester) async {
    await tester.pumpWidget(app(FakeAdapter((_) async => (status: 401, body: errorBody('Invalid email or password')))));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Sign in'));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Enter your company code'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Company code'), 'ACME');
    await tester.enterText(find.widgetWithText(TextFormField, 'Email or mobile number'), 'a@b.test');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'wrong');
    await tester.ensureVisible(find.text('Sign in'));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();

    expect(find.text('Invalid email or password'), findsOneWidget);
  });

  group('first sign-in on a given password', () {
    Future<List<Map<String, dynamic>>> firstSignIn(WidgetTester tester) async {
      final bodies = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        app(
          FakeAdapter((r) async {
            if (r.path != '/api/v1/auth/login') return (status: 200, body: ok(<String, dynamic>{}));
            final body = Map<String, dynamic>.from(r.data as Map);
            bodies.add(body);
            if (body['newPassword'] == null) {
              return (
                status: 403,
                body: errorBody(
                  'This is your first sign-in: set a new password to continue.',
                  code: 'PASSWORD_CHANGE_REQUIRED',
                ),
              );
            }
            return (status: 200, body: ok(loginJson()));
          }),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextFormField, 'Company code'), 'OCCPL');
      await tester.enterText(find.widgetWithText(TextFormField, 'Email or mobile number'), 'rider@b.test');
      await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'Given@123');
      await tester.ensureVisible(find.text('Sign in'));
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      return bodies;
    }

    Future<void> setNew(WidgetTester tester, String password, String again) async {
      await tester.enterText(find.widgetWithText(TextFormField, 'New password'), password);
      await tester.enterText(find.widgetWithText(TextFormField, 'Confirm new password'), again);
      await tester.ensureVisible(find.text('Set password and sign in'));
      await tester.tap(find.text('Set password and sign in'));
      await tester.pumpAndSettle();
    }

    testWidgets('asks for a new password and signs in with it', (tester) async {
      final bodies = await firstSignIn(tester);
      expect(find.textContaining('First sign-in'), findsOneWidget);

      await setNew(tester, 'Rider2026safe', 'Rider2026safe');

      expect(bodies, hasLength(2));
      expect(bodies.last['password'], 'Given@123');
      expect(bodies.last['newPassword'], 'Rider2026safe');
      expect(find.text('Sign in with your branch account'), findsNothing, reason: 'signed in');
    });

    testWidgets('checks the new password before sending it', (tester) async {
      final bodies = await firstSignIn(tester);

      await setNew(tester, 'Rider2026', 'Rider2026');
      expect(find.text('At least 10 characters'), findsOneWidget);
      await setNew(tester, 'ridersafepassword', 'ridersafepassword');
      expect(find.text('Add at least one digit'), findsOneWidget);
      await setNew(tester, 'Rider2026safe', 'Rider2026safx');
      expect(find.text('The two passwords do not match'), findsOneWidget);

      expect(bodies, hasLength(1), reason: 'nothing sent until the new password is acceptable');
    });
  });

  testWidgets('saved session lands on the dashboard with permitted actions only', (tester) async {
    final store = MemoryStore()..values['refresh'] = 'saved';
    final adapter = FakeAdapter((r) async {
      if (r.path == '/api/v1/auth/refresh') return (status: 200, body: ok(loginJson()));
      if (r.path == '/api/v1/shipments/summary' && r.queryParameters.containsKey('bookingDateFrom')) {
        return (status: 200, body: ok({'totalCount': 12}));
      }
      return (status: 200, body: ok(<String, dynamic>{}));
    });

    await tester.pumpWidget(app(adapter, store: store));
    await tester.pumpAndSettle();

    expect(find.text('12'), findsOneWidget, reason: 'booked today');
    expect(find.text('Cash booking'), findsOneWidget);
    expect(find.text('Book'), findsNothing, reason: 'renamed to Cash booking');
    expect(find.text('Find a shipment'), findsOneWidget);
    expect(find.text('Dispatch'), findsNothing, reason: 'no MANIFEST_DISPATCH permission');
  });

  testWidgets('dashboard fits a small phone with large text', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final store = MemoryStore()..values['refresh'] = 'saved';
    final adapter = FakeAdapter(
      (r) async => r.path == '/api/v1/auth/refresh'
          ? (
              status: 200,
              body: ok(
                loginJson(
                  permissions: [
                    'SHIPMENT_CREATE',
                    'SHIPMENT_READ',
                    'MANIFEST_CREATE',
                    'MANIFEST_DISPATCH',
                    'DELIVERY_ASSIGN',
                    'DELIVERY_UPLOAD',
                  ],
                ),
              ),
            )
          : (status: 200, body: ok(<String, dynamic>{})),
    );

    await tester.pumpWidget(app(adapter, store: store));
    await tester.pumpAndSettle();

    expect(find.text('Upload POD'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('account with no branch is stopped', (tester) async {
    final store = MemoryStore()..values['refresh'] = 'saved';
    await tester.pumpWidget(
      app(FakeAdapter((_) async => (status: 200, body: ok(loginJson(branchId: null)))), store: store),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('not assigned to a branch'), findsOneWidget);
  });

  test('status labels follow server values and do not guess unknown ones', () {
    expect(statusStyle('MANIFEST_CREATED').label, 'Manifest Created');
    expect(statusStyle('SOMETHING_NEW').label, 'SOMETHING_NEW');
  });

  test('ApiResponse parses the courier-service envelope', () {
    final res = ApiResponse.fromJson({
      'success': false,
      'message': 'Invalid pincode',
      'errors': [
        {'field': 'deliveryPincode', 'message': 'not serviceable'},
      ],
    }, (d) => d);
    expect(res.success, isFalse);
    expect(res.errors.single.field, 'deliveryPincode');
  });
}
