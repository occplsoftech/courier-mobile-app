import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/core/network/api_exception.dart';
import 'package:branch_ops/features/pod/data/delivery_collection.dart';
import 'package:branch_ops/features/pod/data/pod_repository.dart';
import 'package:branch_ops/features/pod/presentation/payment_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.utc(2026, 12, 17, 10);

DeliveryCollection _due({
  num amount = 450,
  CollectionKind kind = CollectionKind.toPay,
  bool online = true,
  bool paid = false,
  String? qr,
  DateTime? closeBy,
  String? paymentId,
  num? paidAmount,
}) => DeliveryCollection(
  amount: amount,
  kind: kind,
  onlineAvailable: online,
  method: paid ? 'ONLINE' : null,
  paid: paid,
  qrImageUrl: qr,
  qrCloseBy: closeBy,
  paidAt: paid ? _now : null,
  paymentId: paymentId,
  paidAmount: paidAmount,
);

/// Answers the collection calls from queues; records how often each was called.
class _Repo extends PodRepository {
  _Repo() : super(ApiClient(Dio()));

  final qrs = <Object>[];
  final statuses = <Object>[];
  int opens = 0;
  int checks = 0;

  Future<DeliveryCollection> _next(List<Object> q) async {
    final v = q.length > 1 ? q.removeAt(0) : q.first;
    if (v is Exception) throw v;
    return v as DeliveryCollection;
  }

  @override
  Future<DeliveryCollection> openQr(String shipmentId) {
    opens++;
    return _next(qrs);
  }

  @override
  Future<DeliveryCollection> collectionStatus(String shipmentId) {
    checks++;
    return _next(statuses);
  }
}

Future<List<PaymentChoice?>> _show(WidgetTester tester, _Repo repo, DeliveryCollection c) async {
  tester.view.physicalSize = const Size(420, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final settled = <PaymentChoice?>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [podRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PaymentCard(shipmentId: 's1', collection: c, onSettled: settled.add, now: () => _now),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settled;
}

/// The card at the top of a long list, as on the POD page. The list disposes children that scroll far away.
Future<List<PaymentChoice?>> _showInList(WidgetTester tester, _Repo repo, DeliveryCollection c) async {
  tester.view.physicalSize = const Size(420, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final settled = <PaymentChoice?>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [podRepositoryProvider.overrideWithValue(repo)],
      child: MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              PaymentCard(shipmentId: 's1', collection: c, onSettled: settled.add, now: () => _now),
              for (var i = 0; i < 10; i++) SizedBox(height: 400, child: Text('row $i')),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settled;
}

Future<void> _scrollTo(WidgetTester tester, double offset) async {
  tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(offset);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text));
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

String? _qrUrl(WidgetTester tester) {
  final images = find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage);
  if (images.evaluate().isEmpty) return null;
  return (tester.widget<Image>(images).image as NetworkImage).url;
}

void main() {
  final open = _now.add(const Duration(minutes: 30));

  testWidgets('amount, kind and both choices', (tester) async {
    await _show(tester, _Repo(), _due(amount: 4999, kind: CollectionKind.cod));
    expect(find.text('₹4,999.00'), findsOneWidget);
    expect(find.text('COD'), findsOneWidget);
    expect(find.text('How is the customer paying?'), findsOneWidget);
    expect(find.text('Cash (or UPI to you)'), findsOneWidget);
    expect(find.text('Online (UPI QR)'), findsOneWidget);
  });

  testWidgets('online hidden when the company has no Razorpay', (tester) async {
    await _show(tester, _Repo(), _due(online: false));
    expect(find.text('Cash (or UPI to you)'), findsOneWidget);
    expect(find.text('Online (UPI QR)'), findsNothing);
  });

  testWidgets('cash: tick settles with the amount, untick takes it back', (tester) async {
    final settled = await _show(tester, _Repo(), _due());
    await _tap(tester, 'Cash (or UPI to you)');
    expect(find.text('I collected ₹450.00 cash from the customer'), findsOneWidget);
    expect(find.text('Adds ₹450.00 to your cash in hand. Hand it over to your branch manager.'), findsOneWidget);
    expect(settled.whereType<PaidCash>(), isEmpty, reason: 'choosing Cash is not collecting it');

    await _tap(tester, 'I collected ₹450.00 cash from the customer');
    expect(settled.last, isA<PaidCash>().having((p) => p.amount, 'amount', 450));
    await _tap(tester, 'I collected ₹450.00 cash from the customer');
    expect(settled.last, isNull);
  });

  testWidgets('online: QR, waiting, time left; polls every 3 s until paid', (tester) async {
    final repo = _Repo()
      ..qrs.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open))
      ..statuses.addAll([_due(qr: 'https://rzp.test/qr1.png', closeBy: open), _due(paid: true, paymentId: 'pay_123')]);
    final settled = await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');

    expect(repo.opens, 1);
    expect(_qrUrl(tester), 'https://rzp.test/qr1.png');
    expect(find.text('Waiting for payment…'), findsOneWidget);
    expect(find.textContaining('30 min'), findsOneWidget, reason: 'time left from qrCloseBy');
    expect(settled.whereType<PaidOnline>(), isEmpty);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(repo.checks, 1);
    expect(find.text('Waiting for payment…'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(repo.checks, 2);
    expect(find.text('₹450.00 received online'), findsOneWidget);
    expect(find.textContaining('pay_123'), findsOneWidget);
    expect(settled.last, isA<PaidOnline>());

    await tester.pump(const Duration(seconds: 10));
    expect(repo.checks, 2, reason: 'polling stops once paid');
  });

  testWidgets('charges rose after paying: the new QR and full amount from the server are shown', (tester) async {
    final repo = _Repo()
      ..qrs.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open))
      ..statuses.add(_due(amount: 600, qr: 'https://rzp.test/qr2.png', closeBy: open));
    await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(_qrUrl(tester), 'https://rzp.test/qr2.png');
    expect(find.text('₹600.00'), findsWidgets);
  });

  testWidgets('take cash instead switches to cash and stops polling', (tester) async {
    final repo = _Repo()
      ..qrs.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open))
      ..statuses.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open));
    await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(repo.checks, 1);

    await _tap(tester, 'Take cash instead');
    expect(find.text('I collected ₹450.00 cash from the customer'), findsOneWidget);
    expect(_qrUrl(tester), isNull);
    await tester.pump(const Duration(seconds: 10));
    expect(repo.checks, 1);
  });

  testWidgets('expired QR offers New QR which opens another', (tester) async {
    final repo = _Repo()
      ..qrs.addAll([
        _due(qr: 'https://rzp.test/old.png', closeBy: _now.subtract(const Duration(seconds: 1))),
        _due(qr: 'https://rzp.test/new.png', closeBy: open),
      ])
      ..statuses.add(_due(qr: 'https://rzp.test/new.png', closeBy: open));
    await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');
    expect(find.text('QR expired'), findsOneWidget);
    expect(find.text('Waiting for payment…'), findsNothing);

    await _tap(tester, 'New QR');
    expect(repo.opens, 2);
    expect(_qrUrl(tester), 'https://rzp.test/new.png');
    expect(find.text('Waiting for payment…'), findsOneWidget);
  });

  testWidgets('no internet for the QR: says so and offers cash', (tester) async {
    final repo = _Repo()..qrs.add(const ApiException(ApiErrorKind.network, 'No connection.'));
    await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');
    expect(find.text('Online payment needs internet. Take cash or try again when online.'), findsOneWidget);
    await _tap(tester, 'Take cash instead');
    expect(find.text('I collected ₹450.00 cash from the customer'), findsOneWidget);
  });

  testWidgets('already paid on load: straight to paid', (tester) async {
    final settled = await _show(tester, _Repo(), _due(paid: true, paymentId: 'pay_9'));
    expect(find.text('₹450.00 received online'), findsOneWidget);
    expect(find.text('How is the customer paying?'), findsNothing);
    expect(settled.single, isA<PaidOnline>());
  });

  testWidgets('paid state shows the amount actually received online', (tester) async {
    await _show(tester, _Repo(), _due(paid: true, paymentId: 'pay_9', paidAmount: 480));
    expect(find.text('₹480.00 received online'), findsOneWidget);
  });

  testWidgets('cash stays ticked after scrolling the card away and back', (tester) async {
    final settled = await _showInList(tester, _Repo(), _due());
    await _tap(tester, 'Cash (or UPI to you)');
    await tester.tap(find.byKey(const Key('cash-collected')));
    await tester.pumpAndSettle();
    expect(settled.last, isA<PaidCash>());

    await _scrollTo(tester, 3000);
    expect(find.text('row 0'), findsNothing);
    await _scrollTo(tester, 0);

    expect(find.text('How is the customer paying?'), findsNothing);
    expect(tester.widget<CheckboxListTile>(find.byKey(const Key('cash-collected'))).value, isTrue);
    expect(settled.last, isA<PaidCash>());
  });

  testWidgets('QR keeps checking while scrolled away, so a payment made then is seen', (tester) async {
    final waiting = _due(qr: 'https://qr/1.png', closeBy: open);
    final repo = _Repo()
      ..qrs.add(waiting)
      ..statuses.addAll([waiting, _due(paid: true, paymentId: 'pay_1')]);
    final settled = await _showInList(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');

    await _scrollTo(tester, 3000);
    await tester.pump(PaymentCard.pollEvery);
    await tester.pump(PaymentCard.pollEvery);
    await tester.pump();
    expect(settled.last, isA<PaidOnline>());

    await _scrollTo(tester, 0);
    expect(find.text('₹450.00 received online'), findsOneWidget);
    expect(repo.opens, 1);
  });

  testWidgets('polling stops when the card goes away', (tester) async {
    final repo = _Repo()
      ..qrs.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open))
      ..statuses.add(_due(qr: 'https://rzp.test/qr1.png', closeBy: open));
    await _show(tester, repo, _due());
    await _tap(tester, 'Online (UPI QR)');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    expect(repo.checks, 0);
  });
}
