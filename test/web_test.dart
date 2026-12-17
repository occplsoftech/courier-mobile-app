import 'package:branch_ops/core/config/env.dart';
import 'package:branch_ops/core/platform.dart';
import 'package:branch_ops/features/duty/data/duty_location.dart';
import 'package:branch_ops/features/wallet/application/wallet_state.dart';
import 'package:branch_ops/features/wallet/data/wallet_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('API address', () {
    final page = Uri.parse('https://vendor.example.com/app/#/home');

    test('in the browser with no API_BASE_URL, the API is on the page\'s own server', () {
      expect(
        Env.resolveApiBaseUrl(web: true, defined: false, value: 'http://10.0.2.2:8080', page: page),
        'https://vendor.example.com',
      );
    });

    test('an API_BASE_URL given at build time wins, in the browser too', () {
      expect(
        Env.resolveApiBaseUrl(web: true, defined: true, value: 'https://api.test', page: page),
        'https://api.test',
      );
    });

    test('the phone app keeps its build-time address', () {
      expect(
        Env.resolveApiBaseUrl(web: false, defined: false, value: 'http://10.0.2.2:8080', page: page),
        'http://10.0.2.2:8080',
      );
    });
  });

  test('in the browser, duty needs no notification permission: a browser shows no on-duty notification', () async {
    final c = ProviderContainer(overrides: [runsInBrowserProvider.overrideWithValue(true)]);
    addTearDown(c.dispose);
    final gps = c.read(dutyLocationSourceProvider);
    expect(await gps.requestNotificationPermission(), isTrue);
    expect(await gps.notificationsEnabled(), isTrue);
  });

  test('in the browser, online recharge says to use the Android app instead of opening Razorpay', () async {
    final c = ProviderContainer(overrides: [runsInBrowserProvider.overrideWithValue(true)]);
    addTearDown(c.dispose);
    const order = RechargeOrder(
      walletNumber: 'W1',
      orderId: 'order_1',
      amountMinor: 50000,
      currency: 'INR',
      publicKey: 'rzp_test_key',
    );
    final result = await c.read(paymentCheckoutProvider).pay(order, name: 'Saarthi', description: 'Wallet recharge');
    expect(result, isA<CheckoutFailed>());
    expect((result as CheckoutFailed).message, contains('Android app'));
  });
}
