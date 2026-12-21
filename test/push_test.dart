import 'dart:async';

import 'package:branch_ops/features/auth/application/auth_controller.dart';
import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:branch_ops/features/push/application/push_registrar.dart';
import 'package:branch_ops/features/push/application/push_setup.dart';
import 'package:branch_ops/features/push/data/device_token_api.dart';
import 'package:branch_ops/features/push/data/push_platform.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

/// The phone's push service, driven by the test.
class FakePushPlatform implements PushPlatform {
  FakePushPlatform({this.configured = true, this.currentToken = 'tok-1'});

  final bool configured;
  String? currentToken;
  int inits = 0;
  int permissionRequests = 0;
  final shown = <PushNotice>[];
  final refreshes = StreamController<String>.broadcast();
  final messages = StreamController<PushNotice>.broadcast();
  final taps = StreamController<PushNotice>.broadcast();

  @override
  Future<bool> init() async {
    inits++;
    return configured;
  }

  @override
  Future<void> requestPermission() async => permissionRequests++;

  @override
  Future<String?> token() async => currentToken;

  @override
  String get platformName => 'ANDROID';

  @override
  Stream<String> get tokenRefresh => refreshes.stream;

  @override
  Stream<PushNotice> get foreground => messages.stream;

  @override
  Stream<PushNotice> get opened => taps.stream;

  @override
  Future<PushNotice?> initialOpened() async => null;

  @override
  Future<void> show(PushNotice notice) async => shown.add(notice);
}

/// The server's device list, recorded.
class FakeDeviceTokenApi implements DeviceTokenApi {
  final calls = <String>[];
  bool fail = false;

  @override
  Future<void> register(String token, {required String platform}) async {
    calls.add('register $token $platform');
    if (fail) throw Exception('offline');
  }

  @override
  Future<void> unregister(String token) async {
    calls.add('unregister $token');
    if (fail) throw Exception('offline');
  }
}

Future<void> _settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('PushRegistrar', () {
    test('after sign-in: asks for permission and registers the token', () async {
      final platform = FakePushPlatform();
      final api = FakeDeviceTokenApi();
      final r = PushRegistrar(platform, api);

      await r.signedIn();

      expect(platform.permissionRequests, 1);
      expect(api.calls, ['register tok-1 ANDROID']);
      expect(r.registeredToken, 'tok-1');
    });

    test('Firebase not configured: nothing is asked or sent, init runs once', () async {
      final platform = FakePushPlatform(configured: false);
      final api = FakeDeviceTokenApi();
      final r = PushRegistrar(platform, api);

      await r.signedIn();
      await r.signedIn();
      await r.signingOut();

      expect(platform.inits, 1);
      expect(platform.permissionRequests, 0);
      expect(api.calls, isEmpty);
    });

    test('a refreshed token is sent again while signed in, not after logout', () async {
      final platform = FakePushPlatform();
      final api = FakeDeviceTokenApi();
      final r = PushRegistrar(platform, api);
      await r.signedIn();

      platform.refreshes.add('tok-2');
      await _settle();
      await r.signingOut();
      platform.refreshes.add('tok-3');
      await _settle();

      expect(api.calls, ['register tok-1 ANDROID', 'register tok-2 ANDROID', 'unregister tok-2']);
    });

    test('logout removes the token; server errors never escape', () async {
      final platform = FakePushPlatform();
      final api = FakeDeviceTokenApi()..fail = true;
      final r = PushRegistrar(platform, api);

      await r.signedIn();
      await r.signingOut();
      await r.signingOut();

      expect(api.calls, ['register tok-1 ANDROID', 'unregister tok-1']);
      expect(r.registeredToken, isNull);
    });

    test('no token from Firebase: nothing is sent', () async {
      final api = FakeDeviceTokenApi();
      await PushRegistrar(FakePushPlatform(currentToken: null), api).signedIn();
      expect(api.calls, isEmpty);
    });
  });

  group('wired into the app', () {
    test('registers over HTTP after login, shows a foreground DRS push, and unregisters before logout', () async {
      final adapter = FakeAdapter((_) async => (status: 200, body: ok(loginJson(roles: ['DELIVERY_PERSON']))));
      final platform = FakePushPlatform();
      final container = testContainer(adapter: adapter, push: platform);
      addTearDown(container.dispose);

      await settledAuth(container);
      container.read(pushSetupProvider);
      await container.read(authControllerProvider.notifier).login(companyCode: 'A', emailOrMobile: 'x', password: 'y');
      await _settle();

      final register = adapter.requests.where((r) => r.path == '/api/v1/me/devices').toList();
      expect(register, hasLength(1));
      expect(register.single.method, 'POST');
      expect(register.single.data, {'token': 'tok-1', 'platform': 'ANDROID', 'app': 'SAARTHI'});
      expect(register.single.headers['Authorization'], startsWith('Bearer '));

      // A DRS push while the app is open: shown, and the runs list is read again.
      var runsLoads = 0;
      final sub = container.listen(myRunsProvider, (_, _) {});
      addTearDown(sub.close);
      adapter.handler = (r) async {
        if (r.path.startsWith('/api/v1/me/drs')) runsLoads++;
        return (status: 200, body: ok(<Object>[]));
      };
      await _settle();
      final before = runsLoads;
      platform.messages.add(const PushNotice(type: 'DRS_ASSIGNED', drsNumber: 'DRS9', title: 'New DRS assigned'));
      platform.messages.add(const PushNotice(type: 'SOMETHING_ELSE'));
      await _settle();
      expect(platform.shown.map((n) => n.drsNumber), ['DRS9']);
      expect(runsLoads, greaterThan(before));

      adapter.requests.clear();
      adapter.handler = (_) async => (status: 200, body: ok(null));
      await container.read(authControllerProvider.notifier).logout();

      expect(adapter.requests.map((r) => '${r.method} ${r.path}'), [
        'DELETE /api/v1/me/devices/tok-1',
        'POST /api/v1/auth/logout',
      ]);
      expect(adapter.requests.first.headers['Authorization'], startsWith('Bearer '));
    });
  });
}
