import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/application/auth_controller.dart';
import '../../vendor/data/vendor_repository.dart';
import '../data/petty_cash_models.dart';
import '../data/petty_cash_repository.dart';

enum PettyPeriod {
  today('Today'),
  week('This week'),
  month('This month');

  const PettyPeriod(this.label);
  final String label;
}

/// Today on this phone; tests pin it.
final pettyTodayProvider = Provider<DateTime>((ref) => DateTime.now());

class PettyPeriodNotifier extends Notifier<PettyPeriod> {
  @override
  PettyPeriod build() => PettyPeriod.week;

  void select(PettyPeriod p) => state = p;
}

final pettyPeriodProvider = NotifierProvider<PettyPeriodNotifier, PettyPeriod>(PettyPeriodNotifier.new);

/// My Petty Cash is for company staff placed at a branch (the web's rule); hub-only users and vendors have none.
final pettyCashAccessProvider = Provider<bool>((ref) {
  final session = ref.watch(sessionProvider);
  if (session == null || session.branchId == null) return false;
  return session.isDeliveryPerson || !ref.watch(isVendorProvider);
});

/// Approve / reject: never your own; handed to a colleague, only they decide; else expense or handover rights.
bool canDecide(CashHandover h, String me, PettyReport report) {
  if (h.userId == me) return false;
  if (h.toUserId != null) return h.toUserId == me;
  return h.isExpense ? report.canApproveExpense : report.canApproveHandover;
}

/// Everything My Petty Cash shows for the chosen period.
class PettyCashView {
  const PettyCashView({
    required this.me,
    required this.report,
    required this.row,
    required this.shipments,
    required this.handovers,
    required this.expenses,
    required this.pending,
  });

  final String me;
  final PettyReport report;
  final CashRow row;
  final List<CashShipment> shipments;

  /// Own handovers and cash handed to the user (not expenses).
  final List<CashHandover> handovers;

  /// Own expenses.
  final List<CashHandover> expenses;

  /// Waiting items this user may approve or reject.
  final List<CashHandover> pending;

  num get rejectedExpenses => expenses.where((e) => e.status == 'REJECTED').fold<num>(0, (s, e) => s + e.amount);

  int get collectedCount => shipments.where((s) => s.status == CashShipmentStatus.collected && !s.online).length;

  bool incoming(CashHandover h) => h.userId != me && h.toUserId == me;
}

final pettyCashProvider = FutureProvider.autoDispose<PettyCashView>((ref) async {
  final session = ref.watch(sessionProvider)!;
  final repo = ref.watch(pettyCashRepositoryProvider);
  final today = ref.watch(pettyTodayProvider);
  final to = DateTime(today.year, today.month, today.day);
  final from = switch (ref.watch(pettyPeriodProvider)) {
    PettyPeriod.today => to,
    PettyPeriod.week => weekStart(to),
    PettyPeriod.month => DateTime(to.year, to.month),
  };
  final me = session.userId;
  Future<List<T>> orEmpty<T>(Future<List<T>> f) => f.catchError((Object _) => <T>[]);
  final results = await Future.wait<Object>([
    repo.report(from, to),
    orEmpty(repo.details(from, to, me, 'COUNTER')),
    orEmpty(repo.details(from, to, me, 'DELIVERIES')),
    orEmpty(repo.handovers(from, to, me)),
    orEmpty(repo.pending()),
  ]);
  final report = results[0] as PettyReport;
  final all = results[3] as List<CashHandover>;
  return PettyCashView(
    me: me,
    report: report,
    row: report.own(me),
    shipments: cashShipments(results[1] as List<DetailRow>, results[2] as List<DetailRow>),
    handovers: all.where((h) => !h.isExpense).toList()..sort((a, b) => b.when.compareTo(a.when)),
    expenses: all.where((h) => h.isExpense && h.userId == me).toList()..sort((a, b) => b.when.compareTo(a.when)),
    pending: (results[4] as List<CashHandover>).where((h) => canDecide(h, me, report)).toList(),
  );
});

void refreshPettyCash(WidgetRef ref) => ref.invalidate(pettyCashProvider);
