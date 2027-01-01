import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:branch_ops/app.dart';
import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/auth_interceptor.dart';
import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/push/application/push_setup.dart';
import 'package:branch_ops/features/push/data/push_platform.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory replacement for the device keystore.
class MemoryStore extends SecureStore {
  MemoryStore() : super(const FlutterSecureStorage());

  final values = <String, String>{};

  @override
  Future<String?> readRefreshToken() async => values['refresh'];

  @override
  Future<void> writeRefreshToken(String token) async => values['refresh'] = token;

  @override
  Future<void> clearRefreshToken() async => values.remove('refresh');

  @override
  Future<String?> readCompanyCode() async => values['company'];

  @override
  Future<void> writeCompanyCode(String? code) async =>
      code == null ? values.remove('company') : values['company'] = code;

  @override
  Future<String?> readValue(String key) async => values['v:$key'];

  @override
  Future<void> writeValue(String key, String value) async => values['v:$key'] = value;

  @override
  Future<String> deviceId() async => 'test-device';
}

typedef FakeResponse = ({int status, Object? body});
typedef FakeHandler = Future<FakeResponse> Function(RequestOptions request);

/// Answers Dio requests from a function; records every request it sees.
class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);

  FakeHandler handler;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final r = await handler(options);
    return ResponseBody.fromString(
      jsonEncode(r.body),
      r.status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> ok(Object? data) => {'success': true, 'data': data};

Map<String, dynamic> errorBody(String message, {String code = 'ERROR'}) => {
  'success': false,
  'message': message,
  'errorCode': code,
};

Map<String, dynamic> loginJson({
  String access = 'access-1',
  String refresh = 'refresh-1',
  int expiresIn = 900,
  String? branchId = 'branch-1',
  List<String> permissions = const ['DASHBOARD_READ', 'SHIPMENT_CREATE', 'SHIPMENT_READ'],
  List<String> roles = const ['BOOKING_OPERATOR'],
}) => {
  'accessToken': access,
  'refreshToken': refresh,
  'tokenType': 'Bearer',
  'expiresIn': expiresIn,
  'refreshExpiresIn': 604800,
  'userId': 'user-1',
  'companyId': 'company-1',
  'email': 'clerk@example.test',
  'displayName': 'Test Clerk',
  'roles': roles,
  'permissions': permissions,
  'branchId': branchId,
  'hubId': null,
  'companyName': 'Test Couriers',
};

/// A container wired like the app, with both Dio instances answering from [adapter].
ProviderContainer testContainer({
  required FakeAdapter adapter,
  MemoryStore? store,
  PushPlatform push = const DisabledPushPlatform(),
}) {
  Dio dio() => Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter;
  final container = ProviderContainer(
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
      restoreRetryDelaysProvider.overrideWithValue(const [Duration.zero, Duration.zero]),
      pushPlatformProvider.overrideWithValue(push),
    ],
  );
  return container;
}

/// Waits until the auth controller leaves [AuthRestoring].
Future<AuthState> settledAuth(ProviderContainer c) async {
  c.read(authControllerProvider);
  for (var i = 0; i < 50; i++) {
    final s = c.read(authControllerProvider);
    if (s is! AuthRestoring) return s;
    await Future<void>.delayed(Duration.zero);
  }
  return c.read(authControllerProvider);
}

/// Pumps the whole app signed in (saved refresh token) against [handler] and
/// returns its container. Unhandled paths answer `success` with null data.
Future<ProviderContainer> pumpSignedInApp(
  WidgetTester tester,
  FakeHandler handler, {
  List<String> permissions = const [
    'DASHBOARD_READ',
    'SHIPMENT_CREATE',
    'SHIPMENT_READ',
    'MANIFEST_CREATE',
    'MANIFEST_READ',
    'MANIFEST_DISPATCH',
  ],
  String branchId = 'branch-1',
  List<String> roles = const ['BOOKING_OPERATOR'],
  List<Override> overrides = const [],
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final adapter = FakeAdapter((r) async {
    if (r.path == '/api/v1/auth/refresh') {
      return (status: 200, body: ok(loginJson(permissions: permissions, branchId: branchId, roles: roles)));
    }
    return handler(r);
  });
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
        pushPlatformProvider.overrideWithValue(const DisabledPushPlatform()),
        ...overrides,
      ],
      child: const BranchOpsApp(),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(BranchOpsApp)));
}

/// Device location for duty, driven by the test: no platform channels.
class FakeDutyLocation implements DutyLocationSource {
  bool enabled = true;
  LocationPermission permission = LocationPermission.whileInUse;

  /// What the permission prompt answers.
  LocationPermission onRequest = LocationPermission.whileInUse;
  int permissionRequests = 0;
  int notificationRequests = 0;

  /// What the Android 13+ notification prompt answers.
  bool notificationsAllowed = true;

  /// What the non-prompting "are notifications enabled" check answers.
  bool notificationsOn = true;

  /// What a one-off fix (the heartbeat) returns; null: no fix in time.
  Position? current;
  int currentRequests = 0;
  int _fixes = 0;
  int streamsOpened = 0;
  final _positions = StreamController<Position>.broadcast();

  /// True while the app listens, i.e. the foreground service would be running.
  bool get tracking => _positions.hasListener;

  /// Fix times start at 10:01:00Z and step one second per fix unless [at] is given.
  void emit(double lat, double lng, {double accuracy = 12, DateTime? at}) => _positions.add(
    Position(
      latitude: lat,
      longitude: lng,
      timestamp: at ?? DateTime.utc(2026, 12, 2, 10, 1).add(Duration(seconds: _fixes++)),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 2.5,
      speedAccuracy: 0,
    ),
  );

  /// What geolocator's stream reports when location goes off or permission is revoked.
  void fail(Object error) => _positions.addError(error);

  @override
  Future<bool> serviceEnabled() async => enabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    permissionRequests++;
    return permission = onRequest;
  }

  @override
  Future<bool> requestNotificationPermission() async {
    notificationRequests++;
    return notificationsAllowed;
  }

  @override
  Future<bool> notificationsEnabled() async => notificationsOn;

  @override
  Stream<Position> positions() {
    streamsOpened++;
    return _positions.stream;
  }

  @override
  Future<Position> currentPosition() async {
    currentRequests++;
    return current ?? (throw TimeoutException('no fix'));
  }

  /// A fix as geolocator reports it.
  static Position fix(double lat, double lng, DateTime at) => Position(
    latitude: lat,
    longitude: lng,
    timestamp: at,
    accuracy: 8,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

/// courier-service `DutyResponse` for an open session.
Map<String, dynamic> dutyJson({String id = 'duty-1', String startedAt = '2026-12-02T10:00:00Z'}) => {
  'id': id,
  'startedAt': startedAt,
  'endedAt': null,
  'endReason': null,
  'branchId': 'branch-1',
};

/// Closes the card that says a submit failed; it stays open until the user does.
Future<void> closeResultCard(WidgetTester tester) async {
  await tester.tap(find.text('OK'));
  await tester.pumpAndSettle();
}
