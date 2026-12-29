import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../pod/data/pod_repository.dart';

/// Shipments the customer already paid for online that are not delivered yet.
class PaidNotDeliveredPage extends ConsumerWidget {
  const PaidNotDeliveredPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(paidNotDeliveredProvider);
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Paid online, not delivered')),
      body: HeaderBand(
        child: ResponsiveBody(
          child: RefreshIndicator(
            onRefresh: () => ref.refresh(paidNotDeliveredProvider.future),
            child: switch (list) {
              AsyncData(:final value) when value.isEmpty => ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 320, child: EmptyView(message: 'Nothing paid online is waiting for delivery.')),
                ],
              ),
              AsyncData(:final value) => ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  for (final p in value)
                    Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ListTile(
                        leading: const IconBadge(Icons.warning_amber_rounded, color: AppColors.amber, size: 40),
                        title: Text(p.shipmentNumber, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('Paid ${Fmt.dateTime(p.paidAt)}'),
                        trailing: Text(Fmt.money(p.amount), style: const TextStyle(fontWeight: FontWeight.w800)),
                        onTap: p.shipmentId.isEmpty ? null : () => context.push('/shipments/${p.shipmentId}'),
                      ),
                    ),
                ],
              ),
              _ => const LoadingView(),
            },
          ),
        ),
      ),
    );
  }
}
