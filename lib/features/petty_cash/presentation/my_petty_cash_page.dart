import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../../wallet/presentation/wallet_widgets.dart';
import '../application/petty_cash_state.dart';
import '../data/petty_cash_models.dart';
import 'petty_cash_widgets.dart';

/// My Petty Cash (web: Finance › My Petty Cash): the user's own cash in hand, what made it up, and the two jobs,
/// hand it over or record an expense. Laid out like Branch Wallet.
class MyPettyCashPage extends ConsumerWidget {
  const MyPettyCashPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(pettyCashAccessProvider);
    final view = ref.watch(pettyCashProvider);
    Future<void> refresh() async {
      refreshPettyCash(ref);
      try {
        await ref.read(pettyCashProvider.future);
      } catch (_) {
        // Shown by the error view.
      }
    }

    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: const Text('My Petty Cash'),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => refreshPettyCash(ref)),
        ],
      ),
      body: HeaderBand(
        child: ResponsiveBody(
          child: !access
              ? const EmptyView(
                  message: 'My Petty Cash is for users placed at a branch. You are not placed at one.',
                  icon: Icons.store_mall_directory_outlined,
                )
              : RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      switch (view) {
                        AsyncData(:final value) => _Body(view: value),
                        AsyncError(:final error) => ErrorView(error: error, onRetry: () => refreshPettyCash(ref)),
                        _ => const Padding(
                          padding: EdgeInsets.all(48),
                          child: LoadingView(message: 'Loading your cash…'),
                        ),
                      },
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.view});

  final PettyCashView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final branch = (ref.watch(branchNamesProvider).value ?? const {})[session?.branchId]?.label;
    final period = ref.watch(pettyPeriodProvider);
    final row = view.row;

    Future<void> open(String route) async {
      final changed = await context.push<bool>(route);
      if (changed == true) refreshPettyCash(ref);
    }

    final activity = <(DateTime, Widget)>[
      for (final s in view.shipments)
        (
          s.when,
          ActivityTile(
            icon: Icons.south_west,
            color: AppColors.green,
            title: s.label,
            subtitle: '${s.reference} · ${Fmt.date(s.when)}${s.online ? ' · not in your cash' : ''}',
            chip: s.atBooking
                ? null
                : TintPill(s.online ? 'Online' : 'Cash', color: s.online ? AppColors.indigo : AppColors.green),
            amount: s.amount,
            incoming: true,
            muted: s.status != CashShipmentStatus.collected || s.online,
          ),
        ),
      for (final h in view.handovers)
        (
          h.when,
          ActivityTile(
            icon: view.incoming(h) ? Icons.south_west : Icons.north_east,
            color: view.incoming(h) ? AppColors.teal : AppColors.indigo,
            title: view.incoming(h) ? 'From ${h.userName ?? 'a colleague'}' : 'To ${h.toUserName ?? 'branch desk'}',
            subtitle: '${h.kindText} · ${Fmt.date(h.handoverDate)}',
            chip: statusPill(h, incoming: view.incoming(h)),
            amount: h.amount,
            incoming: view.incoming(h),
            muted: h.status == 'REJECTED' || h.status == 'VOIDED',
          ),
        ),
      for (final e in view.expenses)
        (
          e.when,
          ActivityTile(
            icon: categoryLook(e.category).$2,
            color: categoryLook(e.category).$1,
            title: e.categoryText,
            subtitle: [e.remarks ?? 'Expense', Fmt.date(e.handoverDate)].join(' · '),
            chip: statusPill(e),
            amount: e.amount,
            incoming: false,
            muted: e.status == 'REJECTED' || e.status == 'VOIDED',
          ),
        ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        HeroCard(
          color: AppColors.purple,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [session?.displayName ?? '', ?branch].where((s) => s.isNotEmpty).join(' · ').toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              const Text('CASH IN HAND', style: TextStyle(color: Colors.white, fontSize: 11, letterSpacing: 1)),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  Fmt.money(row.closingOutstanding),
                  style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w800),
                ),
              ),
              Text(
                '${Fmt.money(row.free)} free to hand over',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            // The tiles centre in a fixed height, as in the Home job grid.
            child: SizedBox(
              height: 76 + 34 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6),
              child: Row(
                children: [
                  Expanded(
                    child: QuickActionTile(
                      label: 'Cash handover',
                      icon: Icons.payments_outlined,
                      color: AppColors.primary,
                      onTap: () => open('/petty-cash/handover'),
                    ),
                  ),
                  Expanded(
                    child: QuickActionTile(
                      label: 'Add expense',
                      icon: Icons.receipt_long_outlined,
                      color: AppColors.orange,
                      onTap: () => open('/petty-cash/expense'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, c) {
            final w = (c.maxWidth - 10) / 2;
            Widget tile(Widget t) => SizedBox(width: w, child: t);
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                tile(
                  BalanceTile(
                    label: 'Collected',
                    amount: row.cashCollected,
                    icon: Icons.trending_up,
                    color: AppColors.green,
                    hint: Fmt.count(view.collectedCount, 'shipment'),
                  ),
                ),
                tile(
                  BalanceTile(
                    label: 'Handed over',
                    amount: row.handedOver,
                    icon: Icons.north_east,
                    color: AppColors.indigo,
                    hint: 'Approved',
                  ),
                ),
                tile(
                  BalanceTile(
                    label: 'Waiting',
                    amount: row.awaitingApproval,
                    icon: Icons.hourglass_top,
                    color: AppColors.amber,
                    hint: 'Not approved yet',
                  ),
                ),
                tile(
                  BalanceTile(
                    label: 'Expenses',
                    amount: row.expenses,
                    icon: Icons.receipt_long_outlined,
                    color: AppColors.pink,
                    hint: '${Fmt.money(view.rejectedExpenses)} rejected',
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        if (view.pending.isNotEmpty)
          NextStepCard(
            title: '${view.pending.length} waiting for you',
            subtitle: 'Check and approve',
            icon: Icons.fact_check_outlined,
            color: AppColors.amber,
            onTap: () => open('/petty-cash/approvals'),
          ),
        Text(
          'Opening ${Fmt.money(row.openingOutstanding)} + collected ${Fmt.money(row.cashCollected)} − handed over '
          '${Fmt.money(row.handedOver)} − expenses ${Fmt.money(row.expenses)} = ${Fmt.money(row.closingOutstanding)}',
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          children: [
            for (final p in PettyPeriod.values)
              ChoiceChip(
                label: Text(p.label),
                selected: p == period,
                onSelected: (_) => ref.read(pettyPeriodProvider.notifier).select(p),
              ),
          ],
        ),
        const SizedBox(height: 12),
        const SectionTitle('Activity', icon: Icons.history, color: AppColors.purple),
        const SizedBox(height: 10),
        if (activity.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'No cash collected, handed over or spent ${period == PettyPeriod.today ? 'today' : 'in this period'}.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          for (final (_, tile) in activity) tile,
      ],
    );
  }
}
