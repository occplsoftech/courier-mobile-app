import 'dart:async';
import 'dart:typed_data';

import 'package:branch_ops/core/network/api_client.dart';
import 'package:branch_ops/features/pod/data/pod_capture.dart';
import 'package:branch_ops/features/petty_cash/presentation/cash_entry_page.dart';
import 'package:branch_ops/router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:branch_ops/features/petty_cash/application/petty_cash_state.dart';
import 'package:branch_ops/features/petty_cash/data/petty_cash_models.dart';
import 'package:branch_ops/features/petty_cash/data/petty_cash_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

Map<String, dynamic> handoverJson({
  String id = 'h1',
  String userId = 'user-2',
  String? kind,
  String status = 'PENDING',
  String? toUserId,
  String? category,
  String? decisionRemarks,
  num amount = 500,
}) => {
  'id': id,
  'branchId': 'branch-1',
  'userId': userId,
  'userName': 'Suresh P.',
  'amount': amount,
  'mode': 'CASH',
  'handoverDate': '2026-12-09',
  'submittedAt': '2026-12-09T08:00:00Z',
  'status': status,
  'kind': ?kind,
  'category': ?category,
  'decisionRemarks': ?decisionRemarks,
  'toUserId': ?toUserId,
};

final _png = Uint8List.fromList(img.encodePng(img.Image(width: 8, height: 8)));

/// courier-service petty cash endpoints for one user (user-1) at branch-1.
class _Cash {
  _Cash({
    this.pending = const [],
    this.canApproveHandover = false,
    this.canApproveExpense = false,
    this.dueError,
    this.loseSubmit = false,
  });

  List<Map<String, dynamic>> pending;
  final bool canApproveHandover;
  final bool canApproveExpense;
  final String? dueError;
  bool loseSubmit;
  final submits = <Map<String, dynamic>>[];
  final uploads = <RequestOptions>[];
  final decisions = <RequestOptions>[];
  final saved = <Map<String, dynamic>>[];

  Future<FakeResponse> handle(RequestOptions r) async {
    const base = '/api/v1/branch-wallet';
    switch (r.path) {
      case '$base/user-performance':
        return (
          status: 200,
          body: ok({
            'rows': [
              {
                'userId': 'user-1',
                'openingOutstanding': 1000,
                'cashCollected': 6100,
                'handedOver': 1500,
                'expenses': 350,
                'closingOutstanding': 4250,
                'awaitingApproval': 500,
              },
            ],
            'canApproveHandover': canApproveHandover,
            'canApproveExpense': canApproveExpense,
          }),
        );
      case '$base/user-performance/details' when r.queryParameters['metric'] == 'DELIVERIES':
        return (
          status: 200,
          body: ok([
            {
              'day': '2026-12-09',
              'at': '2026-12-09T06:00:00Z',
              'reference': 'BK-1042',
              'type': 'COD',
              'status': 'DELIVERED',
              'amount': 2400,
            },
            {
              'day': '2026-12-09',
              'at': '2026-12-09T05:00:00Z',
              'reference': 'BK-2000',
              'type': 'TO_PAY',
              'status': 'PAID_ONLINE',
              'amount': 900,
            },
          ]),
        );
      case '$base/user-performance/details':
        return (status: 200, body: ok(<Object>[]));
      case '$base/cash-handovers' when r.method == 'POST':
        final body = Map<String, dynamic>.from(r.data as Map);
        submits.add(body);
        final row = {
          ...handoverJson(id: 'new-${submits.length}', userId: 'user-1', amount: body['amount'] as num),
          'kind': body['kind'] ?? 'HANDOVER',
          'category': body['category'],
          'proofImageUrl': body['proofImageUrl'],
          'status': instant(body) ? 'APPROVED' : 'PENDING',
          'handoverDate': body['handoverDate'],
        };
        saved.add(row);
        if (loseSubmit) {
          loseSubmit = false;
          throw DioException(requestOptions: r, type: DioExceptionType.receiveTimeout);
        }
        return (status: 201, body: ok(row));
      case '$base/cash-handovers':
        return (
          status: 200,
          body: ok([
            handoverJson(id: 'mine', userId: 'user-1', amount: 500),
            ...saved,
            handoverJson(
              id: 'petrol',
              userId: 'user-1',
              kind: 'EXPENSE',
              category: 'PETROL',
              status: 'APPROVED',
              decisionRemarks: 'Auto-approved: petrol',
              amount: 200,
            ),
          ]),
        );
      case '$base/cash-handovers/pending':
        return (status: 200, body: ok(pending));
      case '$base/cash-handovers/recipients':
        return (
          status: 200,
          body: ok([
            {'userId': 'user-7', 'name': 'Ravi Kumar', 'branchManager': false},
            {'userId': 'user-8', 'name': 'Meena Shah', 'branchManager': true},
          ]),
        );
      case '$base/cash-handovers/shipment-due':
        return dueError != null
            ? (status: 400, body: errorBody(dueError!))
            : (status: 200, body: ok({'shipmentNumber': 'BK-9', 'amount': 4000}));
      case '$base/cash-handovers/upload-proof':
        uploads.add(r);
        return (status: 200, body: ok({'url': 'https://files.test/proof-${uploads.length}.jpg'}));
      default:
        if (r.path.endsWith('/approve') || r.path.endsWith('/reject')) {
          decisions.add(r);
          pending = [];
          return (status: 200, body: ok(handoverJson()));
        }
        return (status: 200, body: ok(null));
    }
  }

  static bool instant(Map<String, dynamic> b) =>
      b['kind'] == 'EXPENSE' && {'PETROL', 'REFRESHMENTS'}.contains(b['category']);
}

Future<ProviderContainer> _open(
  WidgetTester tester,
  _Cash server,
  String route, {
  List<String> roles = const ['BRANCH_OPERATOR'],
}) async {
  final c = await pumpSignedInApp(
    tester,
    server.handle,
    roles: roles,
    overrides: [
      podImagePickerProvider.overrideWithValue((_) async => _png),
      pettyTodayProvider.overrideWithValue(DateTime(2026, 12, 9, 10)),
    ],
  );
  unawaited(c.read(routerProvider).push(route));
  await tester.pumpAndSettle();
  return c;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await _reveal(tester, f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

/// Scrolls the page until [f] is built and on screen (a long form builds its lower cards lazily).
Future<void> _reveal(WidgetTester tester, Finder f) async {
  final list = find.byType(Scrollable).first;
  if (f.evaluate().isEmpty) {
    await tester.scrollUntilVisible(f, 200, scrollable: list);
  }
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
}

void main() {
  group('My Petty Cash page', () {
    testWidgets('shows cash in hand, free cash, figures and activity', (tester) async {
      await _open(tester, _Cash(), '/petty-cash');

      expect(find.text('₹4,250.00'), findsOneWidget);
      expect(find.text('₹3,750.00 free to hand over'), findsOneWidget);
      expect(find.text('Collected'), findsOneWidget);
      expect(find.text('₹6,100.00'), findsOneWidget);
      expect(find.textContaining('waiting for you'), findsNothing, reason: 'nothing to decide');
      await tester.scrollUntilVisible(find.text('COD collected'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('+₹2,400.00'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Approved (auto)'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Petrol / Fuel'), findsOneWidget);
    });

    testWidgets('a waiting card appears only for items you may decide', (tester) async {
      await _open(
        tester,
        _Cash(
          canApproveHandover: true,
          pending: [
            handoverJson(id: 'p1'),
            handoverJson(id: 'own', userId: 'user-1'),
          ],
        ),
        '/petty-cash',
      );
      expect(find.text('1 waiting for you'), findsOneWidget);
    });

    testWidgets('online deliveries are tagged Online and not counted; cash ones are tagged Cash', (tester) async {
      await _open(tester, _Cash(), '/petty-cash');
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.textContaining('BK-2000'), 200, scrollable: list);
      expect(find.text('To-Pay collected'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      expect(find.text('Cash'), findsWidgets, reason: 'the COD row carries a Cash tag');
      // Collected stays the server figure; the online row is not added to anything shown.
      expect(find.text('₹6,100.00'), findsOneWidget);
      expect(find.text('₹4,250.00'), findsOneWidget);
      expect(find.text('1 shipment'), findsOneWidget, reason: 'the online delivery is not a cash collection');
    });

    testWidgets('a delivery person may open it', (tester) async {
      await _open(tester, _Cash(), '/petty-cash', roles: ['DELIVERY_PERSON']);
      expect(find.text('My Petty Cash'), findsOneWidget);
      expect(find.text('₹4,250.00'), findsOneWidget);
    });
  });

  group('cash handover form', () {
    testWidgets('starts with the free cash; the branch desk needs a photo, a colleague does not', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/handover');
      expect(find.widgetWithText(TextFormField, '3750'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Branch desk'), -200, scrollable: find.byType(Scrollable).first);
      await _tap(tester, find.text('Branch desk'));
      await _tap(tester, find.text('Send for approval'));
      await _reveal(tester, find.text('Attach a proof photo before sending.'));
      expect(server.submits, isEmpty);

      await tester.scrollUntilVisible(find.text('Ravi Kumar'), -200, scrollable: find.byType(Scrollable).first);
      await _tap(tester, find.text('Ravi Kumar'));
      await _tap(tester, find.text('Send for approval'));
      expect(server.submits.single, containsPair('toUserId', 'user-7'));
      expect(server.submits.single, containsPair('amount', 3750));
      expect(server.submits.single, containsPair('mode', 'CASH'));
      expect(server.submits.single, containsPair('handoverDate', '2026-12-09'));
      expect(server.submits.single['proofImageUrl'], isNull);
      expect(server.uploads, isEmpty);
    });

    testWidgets('the branch manager is listed first and pre-selected, so no photo is needed', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/handover');
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(find.text('Meena Shah'), -200, scrollable: list);
      final meena = tester.getTopLeft(find.text('Meena Shah'));
      final ravi = tester.getTopLeft(find.text('Ravi Kumar'));
      final desk = tester.getTopLeft(find.text('Branch desk'));
      expect(meena.dy < ravi.dy || (meena.dy == ravi.dy && meena.dx < ravi.dx), isTrue, reason: 'manager before Ravi');
      expect(meena.dy < desk.dy || (meena.dy == desk.dy && meena.dx < desk.dx), isTrue, reason: 'manager before desk');
      await _tap(tester, find.text('Send for approval'));
      expect(server.submits.single, containsPair('toUserId', 'user-8'));
      expect(server.submits.single, containsPair('amount', 3750));
    });

    testWidgets('picking the branch desk instead is kept', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/handover');
      await tester.scrollUntilVisible(find.text('Branch desk'), -200, scrollable: find.byType(Scrollable).first);
      await _tap(tester, find.text('Branch desk'));
      await _tap(tester, find.text('Send for approval'));
      await _reveal(tester, find.text('Attach a proof photo before sending.'));
      expect(server.submits, isEmpty);
    });

    testWidgets('with a photo, uploads it then sends to the branch desk', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/handover');
      await tester.scrollUntilVisible(find.text('Branch desk'), -200, scrollable: find.byType(Scrollable).first);
      await _tap(tester, find.text('Branch desk'));
      await _tap(tester, find.text('UPI'));
      await _tap(tester, find.text('Gallery'));
      await _tap(tester, find.text('Send for approval'));
      expect(server.uploads, hasLength(1));
      expect(server.submits.single['proofImageUrl'], 'https://files.test/proof-1.jpg');
      expect(server.submits.single['mode'], 'UPI');
      expect(server.submits.single['toUserId'], isNull);
    });

    testWidgets('a shipment number raises the amount to what is due', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/handover');
      final field = find.widgetWithText(TextFormField, 'Shipment no. (optional)');
      await tester.ensureVisible(field);
      await tester.enterText(field, 'bk-9');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('₹4,000.00 due on BK-9'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('AMOUNT'), -200, scrollable: find.byType(Scrollable).first);
      expect(find.widgetWithText(TextFormField, '4000'), findsOneWidget);
    });

    testWidgets('a shipment that cannot be settled blocks sending', (tester) async {
      final server = _Cash(dueError: 'Shipment BK-9 is already paid');
      await _open(tester, server, '/petty-cash/handover');
      await _tap(tester, find.text('Ravi Kumar'));
      final field = find.widgetWithText(TextFormField, 'Shipment no. (optional)');
      await tester.ensureVisible(field);
      await tester.enterText(field, 'BK-9');
      await _tap(tester, find.text('Send for approval'));
      expect(find.text('Shipment BK-9 is already paid'), findsOneWidget);
      expect(server.submits, isEmpty);
    });

    testWidgets('a lost answer is not sent twice', (tester) async {
      final server = _Cash(loseSubmit: true);
      await _open(tester, server, '/petty-cash/handover');
      await _tap(tester, find.text('Gallery'));
      await _tap(tester, find.text('Send for approval'));
      expect(find.text(maybeSentMessage), findsWidgets);
      await closeResultCard(tester);

      await _tap(tester, find.text('Send for approval'));
      expect(server.submits, hasLength(1), reason: 'the first one landed: found, not sent again');
      expect(server.uploads, hasLength(1));
    });
  });

  group('expense form', () {
    testWidgets('petrol is saved and approved at once', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/expense');
      await _tap(tester, find.text('Petrol / Fuel'));
      expect(find.text('Approved automatically — no approval needed.'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '200');
      await _tap(tester, find.text('Save expense'));
      expect(server.submits.single, containsPair('kind', 'EXPENSE'));
      expect(server.submits.single, containsPair('category', 'PETROL'));
      expect(server.submits.single, containsPair('amount', 200));
      expect(find.text('Expense saved and approved.'), findsOneWidget);
    });

    testWidgets('Other needs a note and waits for approval', (tester) async {
      final server = _Cash();
      await _open(tester, server, '/petty-cash/expense');
      await _tap(tester, find.text('Send for approval'));
      expect(find.text('Choose what the money was spent on.'), findsOneWidget);
      await _tap(tester, find.text('Other'));
      await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '90');
      await _tap(tester, find.text('Send for approval'));
      expect(find.text('Write what the money was spent on.'), findsOneWidget);
      expect(server.submits, isEmpty);
      await tester.enterText(find.widgetWithText(TextFormField, 'Note'), 'Courier bags');
      await _tap(tester, find.text('Send for approval'));
      expect(server.submits.single, containsPair('remarks', 'Courier bags'));
      expect(find.text('Sent for approval.'), findsOneWidget);
    });
  });

  group('waiting for approval', () {
    testWidgets('approve asks first, then posts', (tester) async {
      final server = _Cash(canApproveHandover: true, pending: [handoverJson(id: 'p1', amount: 1200)]);
      await _open(tester, server, '/petty-cash/approvals');
      expect(find.text('1 waiting · ₹1,200.00'), findsOneWidget);
      await _tap(tester, find.text('Received ✓').first);
      await _tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Received ✓')));
      expect(server.decisions.single.path, endsWith('/p1/approve'));
      expect(find.text('Nothing is waiting for you.'), findsOneWidget);
    });

    testWidgets('an expense keeps the Approve button', (tester) async {
      final server = _Cash(
        canApproveExpense: true,
        pending: [handoverJson(id: 'e1', kind: 'EXPENSE', category: 'OTHER')],
      );
      await _open(tester, server, '/petty-cash/approvals');
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Received ✓'), findsNothing);
    });

    testWidgets('reject needs a reason; a quick reason fills it', (tester) async {
      final server = _Cash(canApproveHandover: true, pending: [handoverJson(id: 'p1')]);
      await _open(tester, server, '/petty-cash/approvals');
      await _tap(tester, find.text('Reject'));
      await _tap(tester, find.text('Reject').last);
      expect(find.text('Write a reason.'), findsOneWidget);
      await _tap(tester, find.text('Photo unclear'));
      await _tap(tester, find.text('Reject').last);
      expect(server.decisions.single.path, endsWith('/p1/reject'));
      expect(server.decisions.single.data, {'reason': 'Photo unclear'});
    });

    testWidgets('cash handed to someone else shows no buttons to you', (tester) async {
      await _open(
        tester,
        _Cash(
          canApproveHandover: true,
          pending: [handoverJson(id: 'p1', toUserId: 'user-9')],
        ),
        '/petty-cash/approvals',
      );
      expect(find.text('Nothing is waiting for you.'), findsOneWidget);
    });
  });

  group('models', () {
    test('cash shipments: counter cash by status and cash delivered, newest first', () {
      DetailRow r(String ref, String type, String status, num amount, String at) => DetailRow(
        day: at.substring(0, 10),
        at: DateTime.parse(at),
        reference: ref,
        type: type,
        status: status,
        amount: amount,
      );
      final list = cashShipments(
        [
          r('B1', 'CASH', 'PAID', 100, '2026-12-08T09:00:00Z'),
          r('B2', 'CASH', 'CANCELLED', 50, '2026-12-08T10:00:00Z'),
          r('B3', 'CASH', 'PENDING', 70, '2026-12-08T11:00:00Z'),
          r('B4', 'UPI', 'PAID', 90, '2026-12-08T12:00:00Z'),
        ],
        [
          r('D1', 'COD', 'DELIVERED', 2400, '2026-12-09T09:00:00Z'),
          r('D2', 'TO_PAY', 'DELIVERED', 0, '2026-12-09T10:00:00Z'),
          r('D3', 'TO_PAY', 'OUT_FOR_DELIVERY', 80, '2026-12-09T11:00:00Z'),
        ],
      );
      expect(list.map((s) => s.reference), ['D1', 'B3', 'B2', 'B1']);
      expect(list.map((s) => s.status), [
        CashShipmentStatus.collected,
        CashShipmentStatus.notPaid,
        CashShipmentStatus.cancelled,
        CashShipmentStatus.collected,
      ]);
      expect(list.first.label, 'COD collected');
      expect(list.last.label, 'Paid at counter');
    });

    test('paid-online deliveries stay listed, flagged online, with the same label', () {
      final list = cashShipments([], [
        DetailRow(
          day: '2026-12-09',
          at: DateTime.parse('2026-12-09T09:00:00Z'),
          reference: 'D1',
          type: 'TO_PAY',
          status: 'PAID_ONLINE',
          amount: 900,
        ),
        DetailRow(
          day: '2026-12-09',
          at: DateTime.parse('2026-12-09T08:00:00Z'),
          reference: 'D2',
          type: 'COD',
          status: 'DELIVERED',
          amount: 100,
        ),
      ]);
      expect(list.map((s) => s.reference), ['D1', 'D2']);
      expect(list.map((s) => s.online), [true, false]);
      expect(list.first.label, 'To-Pay collected');
    });

    test('a recipient knows whether they are a branch manager', () {
      expect(Recipient.fromJson({'userId': 'u', 'name': 'A', 'branchManager': true}).branchManager, isTrue);
      expect(Recipient.fromJson({'userId': 'u', 'name': 'A'}).branchManager, isFalse);
    });

    test('week starts on Monday', () {
      expect(weekStart(DateTime(2026, 12, 9)), DateTime(2026, 12, 7)); // Wednesday
      expect(weekStart(DateTime(2026, 12, 7)), DateTime(2026, 12, 7));
      expect(weekStart(DateTime(2026, 12, 13)), DateTime(2026, 12, 7)); // Sunday
    });

    test('handover without kind is a handover; auto-approved expense is told apart', () {
      expect(CashHandover.fromJson(handoverJson()).isExpense, isFalse);
      final auto = CashHandover.fromJson(
        handoverJson(kind: 'EXPENSE', status: 'APPROVED', category: 'PETROL', decisionRemarks: 'Auto-approved: petrol'),
      );
      expect(auto.isExpense, isTrue);
      expect(auto.isAuto, isTrue);
      expect(auto.categoryText, 'Petrol / Fuel');
    });

    test('free cash never goes below zero', () {
      final row = CashRow.fromJson({'userId': 'u', 'closingOutstanding': 300, 'awaitingApproval': 500});
      expect(row.free, 0);
      expect(row.expenses, 0, reason: 'older servers leave expenses out');
    });
  });

  group('who may decide', () {
    const report = PettyReport(rows: [], canApproveHandover: true, canApproveExpense: false);
    CashHandover h({String userId = 'user-2', String? toUserId, String? kind}) =>
        CashHandover.fromJson(handoverJson(userId: userId, toUserId: toUserId, kind: kind));

    test('never your own', () => expect(canDecide(h(userId: 'me'), 'me', report), isFalse));
    test('handed to a colleague: only that colleague', () {
      expect(canDecide(h(toUserId: 'me'), 'me', report), isTrue);
      expect(canDecide(h(toUserId: 'other'), 'me', report), isFalse);
      expect(
        canDecide(
          h(toUserId: 'me'),
          'me',
          const PettyReport(rows: [], canApproveHandover: false, canApproveExpense: false),
        ),
        isTrue,
      );
    });
    test('desk handover needs handover rights, expense needs expense rights', () {
      expect(canDecide(h(), 'me', report), isTrue);
      expect(canDecide(h(kind: 'EXPENSE'), 'me', report), isFalse);
    });
  });

  group('repository', () {
    late FakeAdapter adapter;
    PettyCashRepository repo() =>
        PettyCashRepository(ApiClient(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = adapter));

    test('report and lists use the web paths and dates', () async {
      adapter = FakeAdapter(
        (r) async => (
          status: 200,
          body: ok(r.path.endsWith('user-performance') ? {'rows': [], 'canApproveHandover': true} : <Object>[]),
        ),
      );
      final from = DateTime(2026, 12, 7);
      final to = DateTime(2026, 12, 9);
      final report = await repo().report(from, to);
      await repo().details(from, to, 'user-1', 'COUNTER');
      await repo().handovers(from, to, 'user-1');
      await repo().pending();
      expect(report.canApproveHandover, isTrue);
      expect(report.canApproveExpense, isFalse);
      final paths = adapter.requests.map((r) => r.path).toList();
      expect(paths, [
        '/api/v1/branch-wallet/user-performance',
        '/api/v1/branch-wallet/user-performance/details',
        '/api/v1/branch-wallet/cash-handovers',
        '/api/v1/branch-wallet/cash-handovers/pending',
      ]);
      expect(adapter.requests[1].queryParameters, {
        'from': '2026-12-07',
        'to': '2026-12-09',
        'userId': 'user-1',
        'metric': 'COUNTER',
      });
    });

    test('approve and reject post the reason', () async {
      adapter = FakeAdapter((r) async => (status: 200, body: ok(handoverJson())));
      await repo().approve('h1');
      await repo().reject('h1', 'Photo unclear');
      expect(adapter.requests[0].path, '/api/v1/branch-wallet/cash-handovers/h1/approve');
      expect(adapter.requests[0].data, {'reason': null});
      expect(adapter.requests[1].path, '/api/v1/branch-wallet/cash-handovers/h1/reject');
      expect(adapter.requests[1].data, {'reason': 'Photo unclear'});
    });
  });
}
