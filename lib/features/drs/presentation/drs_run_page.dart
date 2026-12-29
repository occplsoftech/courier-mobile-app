import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../../core/auth/permissions.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../data/drs_repository.dart';
import '../../pod/presentation/failed_delivery.dart';
import 'drs_widgets.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';
import '../../../core/widgets/ui.dart';

/// The run as the route names it; who took it out is one of [user], [coLoader] and [vendor].
typedef DrsRunKey = ({String? user, String? coLoader, String? vendor, String branch, String date, String? drs});

extension on DrsRunKey {
  DrsRun run({String? drsNumber}) => DrsRun(
    deliveryUserId: user,
    coLoaderId: coLoader,
    vendorBranchId: vendor,
    deliveryBranchId: branch,
    runDate: DateTime.parse(date),
    drsNumber: drs ?? drsNumber,
  );
}

final drsRunDetailProvider = FutureProvider.autoDispose.family<({String? drsNumber, List<DrsRow> rows}), DrsRunKey>(
  (ref, k) => ref.watch(drsRepositoryProvider).runDetail(k.run()),
);

/// One DRS in its own order: the next parcel in full, the ones after it as rows that open on a tap, then what is
/// finished.
class DrsRunPage extends ConsumerWidget {
  const DrsRunPage({super.key, required this.runKey});

  final DrsRunKey runKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(drsRunDetailProvider(runKey));
    final modes = ref.watch(paymentModesProvider).value ?? const <Option>[];
    final partner = watchDrsPartner(ref, runKey.run());
    final rider = ref.watch(sessionProvider.select((s) => s?.isDeliveryPerson ?? false));
    Future<void> refresh() => ref.refresh(drsRunDetailProvider(runKey).future);

    final rows = detail.value?.rows ?? const <DrsRow>[];
    final left = rows.where((r) => r.status == 'OUT_FOR_DELIVERY').toList();
    final done = rows.where((r) => r.status == 'DELIVERED').toList();
    final failed = rows.where((r) => r.status != 'OUT_FOR_DELIVERY' && r.status != 'DELIVERED').toList();

    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: TwoLineTitle(
          above: detail.value?.drsNumber ?? 'Delivery run',
          title: rider ? 'My deliveries' : partner.name,
        ),
        actions: [
          IconButton(
            tooltip: 'Print DRS',
            icon: const Icon(Icons.print_outlined),
            onPressed: () => openDocument(
              context,
              title: detail.value?.drsNumber ?? 'DRS',
              fileName: 'drs-${detail.value?.drsNumber ?? runKey.date}.pdf',
              build: () => ref.read(documentServiceProvider).drs(runKey.run(drsNumber: detail.value?.drsNumber)),
            ),
          ),
        ],
      ),
      body: detail.hasValue
          ? HeaderBand(
              child: ResponsiveBody(
                child: RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    children: [
                      _Summary(
                        left: left,
                        done: done.length,
                        failed: failed.length,
                        modes: modes,
                        caption: [Fmt.date(DateTime.parse(runKey.date)), if (!rider) ?partner.phone].join(' · '),
                      ),
                      // A list read earlier is worth more on the road than an error page.
                      if (detail.hasError)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: InfoBanner(
                            icon: Icons.wifi_off_rounded,
                            color: AppColors.danger,
                            text: 'Could not refresh. This list may be out of date. Pull down to retry.',
                          ),
                        ),
                      if (rows.isEmpty) const SizedBox(height: 260, child: EmptyView(message: 'Nothing here.')),
                      if (rows.isNotEmpty && left.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 14),
                          child: InfoBanner(
                            icon: Icons.task_alt,
                            color: AppColors.success,
                            text: 'No parcels left on this run.',
                          ),
                        ),
                      for (final (i, r) in left.indexed) ...[
                        if (i == 0) const GroupHeading('Next parcel'),
                        if (i == 1) const GroupHeading('After that'),
                        _Stop(key: ValueKey(r.shipmentId), row: r, position: i + 1, modes: modes, onChanged: refresh),
                      ],
                      if (failed.isNotEmpty) ...[
                        GroupHeading('Not delivered (${failed.length})'),
                        for (final r in failed) _FinishedRow(row: r),
                      ],
                      if (done.isNotEmpty) ...[
                        GroupHeading('Delivered (${done.length})'),
                        for (final r in done) _FinishedRow(row: r),
                      ],
                    ],
                  ),
                ),
              ),
            )
          : detail.hasError
          ? ErrorView(error: detail.error!, onRetry: refresh)
          : const LoadingView(),
    );
  }
}

/// Whether [row] is paid for at the door; the amount may still be unknown.
bool _collects(DrsRow row, List<Option> modes) =>
    collectLabel(row.paymentModeId, netAmount: row.netAmount, codAmount: row.codAmount, modes: modes) != null;

num? _amount(DrsRow row, List<Option> modes) => collectAmount(
  modes.where((m) => m.id == row.paymentModeId).firstOrNull,
  netAmount: row.netAmount,
  codAmount: row.codAmount,
);

class _Summary extends StatelessWidget {
  const _Summary({
    required this.left,
    required this.done,
    required this.failed,
    required this.modes,
    required this.caption,
  });

  final List<DrsRow> left;
  final int done;
  final int failed;
  final List<Option> modes;
  final String caption;

  @override
  Widget build(BuildContext context) {
    final collect = left.where((r) => _collects(r, modes));
    final total = collect.fold<num>(0, (sum, r) => sum + (_amount(r, modes) ?? 0));
    final unknown = collect.any((r) => _amount(r, modes) == null);
    Widget figure(String value, String label, Color color, {int flex = 2}) => Expanded(
      flex: flex,
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color),
            ),
          ),
          Text(label, textAlign: TextAlign.center),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                figure('${left.length}', 'Left', AppColors.orange),
                figure('$done', 'Done', AppColors.green),
                if (failed > 0) figure('$failed', 'Failed', AppColors.danger),
                // A plus: at least one amount is not known, so the rider will collect more than this.
                figure('${Fmt.money(total)}${unknown ? ' +' : ''}', 'To collect', AppColors.amber, flex: 3),
              ],
            ),
            const SizedBox(height: 8),
            Text(caption, style: const TextStyle(color: AppColors.textSecondary, fontSize: 13)),
          ],
        ),
      ),
    );
  }
}

/// A parcel still to deliver. The first is always open; the others open on a tap, for a rider who takes another order.
class _Stop extends ConsumerStatefulWidget {
  const _Stop({super.key, required this.row, required this.position, required this.modes, required this.onChanged});

  final DrsRow row;
  final int position;
  final List<Option> modes;
  final Future<void> Function() onChanged;

  @override
  ConsumerState<_Stop> createState() => _StopState();
}

class _StopState extends ConsumerState<_Stop> {
  bool _open = false;

  Future<void> _refresh() async {
    try {
      await widget.onChanged();
    } catch (_) {
      // The page says that the list could not be refreshed.
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final first = widget.position == 1;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: first || _open ? _full(context, row, closable: !first) : _short(row),
    );
  }

  Widget _short(DrsRow row) {
    final amount = _amount(row, widget.modes);
    return InkWell(
      onTap: () => setState(() => _open = true),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: AppColors.tint(AppColors.orange),
              child: Text(
                '${widget.position}',
                style: const TextStyle(color: AppColors.orange, fontSize: 15, fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.receiverName ?? row.number,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    row.receiverAddress ?? row.number,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            if (_collects(row, widget.modes)) ...[
              const SizedBox(width: 8),
              TintPill(amount == null ? 'Collect' : Fmt.money(amount), color: AppColors.amber),
            ],
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, color: AppColors.textPrimary),
          ],
        ),
      ),
    );
  }

  Widget _full(BuildContext context, DrsRow row, {required bool closable}) {
    final collect = collectLabel(
      row.paymentModeId,
      netAmount: row.netAmount,
      codAmount: row.codAmount,
      modes: widget.modes,
    );
    final canPod = ref.watch(sessionProvider)?.can(Permissions.deliveryUpload) ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (collect != null) CollectStrip(collect, radius: BorderRadius.zero),
        InkWell(
          onTap: () => context.push('/shipments/${row.shipmentId}'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (row.receiverName != null)
                        Text(row.receiverName!, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                      if (row.receiverAddress != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(row.receiverAddress!, style: const TextStyle(fontSize: 16)),
                        ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 12,
                        children: [
                          Text(row.number, style: const TextStyle(color: AppColors.textSecondary)),
                          if (row.receiverContact != null)
                            Text(row.receiverContact!, style: const TextStyle(color: AppColors.textSecondary)),
                        ],
                      ),
                    ],
                  ),
                ),
                if (closable)
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.expand_less, color: AppColors.textPrimary),
                    onPressed: () => setState(() => _open = false),
                  )
                else
                  const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.chevron_right, color: AppColors.textSecondary),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (row.receiverContact != null || row.receiverAddress != null)
                Row(
                  spacing: 10,
                  children: [
                    if (row.receiverContact != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => callNumber(row.receiverContact!),
                          icon: const Icon(Icons.call_outlined),
                          label: const Text('Call'),
                        ),
                      ),
                    if (row.receiverAddress != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => openInMaps([row.receiverAddress, row.toCity].nonNulls.join(', ')),
                          icon: const Icon(Icons.near_me_outlined),
                          label: const Text('Map'),
                        ),
                      ),
                  ],
                ),
              if (canPod) ...[
                const SizedBox(height: 10),
                JobButton.deliver(
                  label: 'Deliver',
                  icon: Icons.task_alt,
                  onPressed: () async {
                    await context.push('/pod?shipmentId=${row.shipmentId}');
                    if (mounted) await _refresh();
                  },
                ),
              ],
              if (canRecordFailedDelivery(ref))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: TextButton(
                    style: TextButton.styleFrom(foregroundColor: AppColors.danger, minimumSize: const Size(0, 48)),
                    onPressed: () async {
                      final a = await recordFailedDelivery(
                        context,
                        ref,
                        shipmentId: row.shipmentId,
                        shipmentNo: row.number,
                      );
                      if (a != null && mounted) await _refresh();
                    },
                    child: const Text('Could not deliver'),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Delivered, or back at the branch: what it was and how it ended.
class _FinishedRow extends StatelessWidget {
  const _FinishedRow({required this.row});

  final DrsRow row;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => context.push('/shipments/${row.shipmentId}'),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.receiverName ?? row.number,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                  Text(
                    [
                      if (row.receiverName != null) row.number,
                      if (row.deliveredAt != null) Fmt.dateTime(row.deliveredAt),
                    ].join(' · '),
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            StatusBadge(row.status),
          ],
        ),
      ),
    ),
  );
}
