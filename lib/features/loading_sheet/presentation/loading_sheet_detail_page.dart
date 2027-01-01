import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/permissions.dart';
import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../../shipments/presentation/bookings_list_page.dart';
import '../data/loading_sheet_repository.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';
import '../../../core/widgets/ui.dart';

typedef SheetWithShipments = ({LoadingSheet sheet, List<ShipmentSummary> shipments});

final loadingSheetDetailProvider = FutureProvider.autoDispose.family<SheetWithShipments, String>((ref, id) async {
  final repo = ref.watch(loadingSheetRepositoryProvider);
  final results = await Future.wait([repo.byId(id), repo.shipmentsOf(id)]);
  return (sheet: results[0] as LoadingSheet, shipments: results[1] as List<ShipmentSummary>);
});

class LoadingSheetDetailPage extends ConsumerWidget {
  const LoadingSheetDetailPage({super.key, required this.sheetId});

  final String sheetId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(loadingSheetDetailProvider(sheetId));
    final session = ref.watch(sessionProvider);
    final branches = ref.watch(branchNamesProvider).value ?? const {};
    Future<void> refresh() => ref.refresh(loadingSheetDetailProvider(sheetId).future);

    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: Text(data.value?.sheet.number ?? 'Manifest'),
        actions: [
          if (data.value case final v?)
            PopupMenuButton<bool>(
              tooltip: 'Print',
              icon: const Icon(Icons.print_outlined),
              onSelected: (asThc) => openDocument(
                context,
                title: '${asThc ? 'Manifest Finalize' : 'Manifest'} ${v.sheet.number}',
                fileName: '${asThc ? 'thc' : 'loading-sheet'}-${v.sheet.number}.pdf',
                build: () => ref.read(documentServiceProvider).sheet(sheetId, asThc: asThc),
              ),
              itemBuilder: (_) => [
                const PopupMenuItem(value: false, child: Text('Manifest')),
                if (!v.sheet.isOpen) const PopupMenuItem(value: true, child: Text('Manifest Finalize')),
              ],
            ),
        ],
      ),
      body: HeaderBand(
        child: ResponsiveBody(
          child: switch (data) {
            AsyncData(:final value) => RefreshIndicator(
              onRefresh: refresh,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  HeroCard(
                    color: AppColors.purple,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  value.sheet.number,
                                  style: const TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
                              child: Text(
                                statusStyle(value.sheet.status).label,
                                style: TextStyle(
                                  color: statusStyle(value.sheet.status).color,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        RouteStrip(
                          from: branches[value.sheet.bookingBranchId]?.label ?? '–',
                          to: branches[value.sheet.deliveryBranchId]?.label ?? '–',
                          onDark: true,
                        ),
                        const SizedBox(height: 14),
                        Text(
                          [
                            'Created ${Fmt.dateTime(value.sheet.createdAt)}',
                            if (value.sheet.dispatchedAt != null)
                              'Dispatched ${Fmt.dateTime(value.sheet.dispatchedAt)}',
                          ].join('\n'),
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                        ),
                        if (value.sheet.remarks != null)
                          Text(
                            'Remarks: ${value.sheet.remarks}',
                            style: const TextStyle(color: Colors.white, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      TotalChip(label: 'Shipments', value: '${value.sheet.shipmentCount}', color: AppColors.indigo),
                      TotalChip(label: 'Packages', value: '${value.sheet.totalPackages}', color: AppColors.purple),
                      TotalChip(label: 'Weight', value: Fmt.kg(value.sheet.totalWeight), color: AppColors.teal),
                    ],
                  ),
                  if (value.sheet.isOpen && (session?.can(Permissions.manifestDispatch) ?? false)) ...[
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => context.push('/thc?manifestId=${value.sheet.id}'),
                      icon: const Icon(Icons.local_shipping_outlined),
                      label: const Text('Finalize Manifest'),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SectionTitle(
                    'Shipments (${value.shipments.length})',
                    icon: Icons.inventory_2_outlined,
                    color: AppColors.purple,
                  ),
                  const SizedBox(height: 8),
                  for (final s in value.shipments)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: ShipmentTile(
                        shipment: s,
                        trailing: value.sheet.isOpen && (session?.can(Permissions.manifestCreate) ?? false)
                            ? IconButton(
                                tooltip: 'Remove from sheet',
                                icon: const Icon(Icons.remove_circle_outline, color: AppColors.danger),
                                onPressed: () => _remove(context, ref, value, s),
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ),
            AsyncError(:final error) => ErrorView(error: error, onRetry: refresh),
            _ => const LoadingView(),
          },
        ),
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, SheetWithShipments value, ShipmentSummary s) async {
    final last = value.shipments.length == 1;
    final ok = await confirmAction(
      context,
      title: 'Remove ${s.number}?',
      message: last
          ? 'This is the last shipment on the sheet. It goes back to the waiting list.'
          : 'The shipment goes back to the waiting list.',
      confirmLabel: 'Remove',
    );
    if (!ok) return;
    try {
      await ref.read(loadingSheetRepositoryProvider).removeShipment(value.sheet.id, s.id);
      if (context.mounted) showSuccess(context, '${s.number} removed.');
    } on ApiException catch (e) {
      if (context.mounted) showFailure(context, e);
    }
    ref.invalidate(loadingSheetDetailProvider(sheetId));
  }
}
