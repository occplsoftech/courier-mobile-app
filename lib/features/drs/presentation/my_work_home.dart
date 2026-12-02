import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../duty/application/duty_controller.dart';
import '../../duty/presentation/duty_card.dart';
import '../data/drs_repository.dart';
import '../data/my_work_repository.dart';

/// Home for a delivery person: their own runs (today and yesterday, as the server
/// returns them) and the THCs they are driving.
class MyWorkHome extends ConsumerWidget {
  const MyWorkHome({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.watch(myRunsProvider);
    final thcs = ref.watch(myThcsProvider);

    Future<void> refresh() {
      ref.invalidate(myThcsProvider);
      return ref.refresh(myRunsProvider.future);
    }

    return Scaffold(
      body: ResponsiveBody(
        child: RefreshIndicator(
          onRefresh: refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              const DutyCard(),
              const _Heading("Today's runs"),
              ...switch (runs) {
                AsyncData(:final value) when value.isEmpty => [
                  const SizedBox(height: 160, child: EmptyView(message: 'No runs assigned today')),
                ],
                AsyncData(:final value) => [for (final r in value) _RunCard(run: r)],
                AsyncError(:final error) => [ErrorView(error: error, onRetry: refresh)],
                _ => [const Padding(padding: EdgeInsets.all(32), child: LoadingView())],
              },
              const _Heading('My THCs'),
              ...switch (thcs) {
                AsyncData(:final value) when value.isEmpty => [
                  const SizedBox(height: 140, child: EmptyView(message: 'No THCs assigned')),
                ],
                AsyncData(:final value) => [for (final t in value) _ThcCard(thc: t)],
                AsyncError(:final error) => [ErrorView(error: error, onRetry: () => ref.invalidate(myThcsProvider))],
                _ => [const Padding(padding: EdgeInsets.all(32), child: LoadingView())],
              },
            ],
          ),
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 10),
    child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
  );
}

class _RunCard extends ConsumerWidget {
  const _RunCard({required this.run});

  final DrsRun run;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: AccentCard(
      color: run.pendingCount == 0 ? AppColors.success : AppColors.orange,
      icon: Icons.delivery_dining_outlined,
      title: run.drsNumber ?? 'DRS',
      // Open the run with its own date: the list spans two days. Runs open only on duty.
      onTap: () => ref.read(dutyControllerProvider) is! OnDuty
          ? (ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(const SnackBar(content: Text(dutyRequiredMessage))))
          : context.push(
              Uri(
                path: '/drs/run',
                queryParameters: {
                  'user': run.deliveryUserId,
                  'branch': run.deliveryBranchId,
                  'date': Fmt.apiDate(run.runDate),
                },
              ).toString(),
            ),
      children: [
        Text(Fmt.date(run.runDate), style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _Chip('${run.shipmentCount} total', AppColors.indigo),
            _Chip('${run.deliveredCount} delivered', AppColors.success),
            _Chip('${run.pendingCount} pending', AppColors.orange),
            if (run.failedCount > 0) _Chip('${run.failedCount} failed', AppColors.danger),
          ],
        ),
      ],
    ),
  );
}

/// Read-only: a plain card, deliberately without a tap target.
class _ThcCard extends StatelessWidget {
  const _ThcCard({required this.thc});

  final MyThc thc;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          const Icon(Icons.local_shipping_outlined, color: AppColors.teal),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(thc.manifestNumber, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  [
                    if (thc.destinationCity != null) 'To ${thc.destinationCity}',
                    '${thc.shipmentCount} shipments',
                    if (thc.dispatchedAt != null) 'Dispatched ${Fmt.dateTime(thc.dispatchedAt)}',
                  ].join(' · '),
                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          _Chip(thc.status.replaceAll('_', ' '), AppColors.teal),
        ],
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
    child: Text(
      text,
      style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
    ),
  );
}
