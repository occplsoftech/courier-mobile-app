import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../booking/presentation/quick_booking_page.dart';
import '../../petty_cash/application/petty_cash_state.dart';
import '../../../core/network/api_client.dart';
import '../../../core/auth/permissions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../drs/presentation/my_work_home.dart';
import '../../pod/data/pod_repository.dart';
import '../data/dashboard_repository.dart';
import '../../shell/branch_header.dart';
import '../../shell/scan_menu.dart';
import '../../vendor/data/vendor_repository.dart';
import '../../vendor/presentation/vendor_dashboard.dart';

class DashboardPage extends ConsumerWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(sessionProvider.select((s) => s?.isDeliveryPerson ?? false))) return const MyWorkHome();
    if (ref.watch(isVendorProvider)) return const VendorDashboardPage();
    return const _BranchHome();
  }
}

class _BranchHome extends ConsumerStatefulWidget {
  const _BranchHome();

  @override
  ConsumerState<_BranchHome> createState() => _BranchHomeState();
}

class _BranchHomeState extends ConsumerState<_BranchHome> {
  late int _seenChanges;
  bool _shown = true;

  @override
  void initState() {
    super.initState();
    _seenChanges = ref.read(apiClientProvider).changes;
  }

  /// Tickers stop while another tab or page covers Home, so this runs when Home
  /// is shown again. The counts are read again only if a change was sent meanwhile.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.valuesOf(context).enabled;
    final back = shown && !_shown;
    _shown = shown;
    if (!back || ref.read(apiClientProvider).changes == _seenChanges) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  Future<void> _refresh() {
    _seenChanges = ref.read(apiClientProvider).changes;
    ref.invalidate(branchWalletProvider);
    ref.invalidate(paidNotDeliveredProvider);
    return ref.refresh(dashboardCountsProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final counts = ref.watch(dashboardCountsProvider);

    return Scaffold(
      body: HeaderBand(
        child: ResponsiveBody(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: switch (counts) {
              AsyncData(:final value) => _Body(counts: value),
              AsyncError(:final error) => ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(
                    height: 420,
                    child: ErrorView(error: error, onRetry: _refresh),
                  ),
                ],
              ),
              _ => const LoadingView(message: 'Loading branch figures…'),
            },
          ),
        ),
      ),
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.counts});

  final DashboardCounts counts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    bool can(String p) => session?.can(p) ?? false;
    // Tabs are switched to; everything else opens over them.
    void tab(String route) => context.go(route);
    void open(String route) => context.push(route);
    final cashActions =
        ref.watch(pettyCashAccessProvider) &&
        (session?.roles.any(const {'BRANCH_MANAGER', 'BRANCH_OPERATOR'}.contains) ?? false);
    QuickActionTile job(String label, IconData icon, Color color, VoidCallback onTap) =>
        QuickActionTile(label: label, icon: icon, color: color, onTap: onTap);

    final jobs = [
      if (can(Permissions.shipmentCreate))
        job('Cash booking', Icons.payments_outlined, AppColors.primary, () => open('/bookings/new')),
      // As on the web branch login: a credit client's parcels, one after another.
      if (canQuickBook(session)) job('Quick booking', Icons.bolt, AppColors.amber, () => open('/bookings/quick')),
      if (can(Permissions.manifestRead))
        job('Receive', Icons.move_to_inbox_outlined, AppColors.teal, () => tab('/delivery')),
      if (can(Permissions.manifestCreate))
        job('Manifest', Icons.playlist_add_check_outlined, AppColors.purple, () => open('/loading-sheets/new')),
      if (can(Permissions.manifestDispatch))
        job('Dispatch', Icons.local_shipping_outlined, AppColors.indigo, () => open('/thc')),
      if (can(Permissions.deliveryAssign))
        job('Delivery run', Icons.delivery_dining_outlined, AppColors.orange, () => open('/drs/new')),
      if (can(Permissions.deliveryUpload))
        job('Upload POD', Icons.photo_camera_outlined, AppColors.green, () => open('/pod')),
      // Branch staff hand over the cash they hold, or record an expense from it (web dashboard, Petty Cash).
      if (cashActions) ...[
        job('Cash handover', Icons.payments_outlined, AppColors.pink, () => open('/petty-cash/handover')),
        job('Add expense', Icons.receipt_long_outlined, AppColors.amber, () => open('/petty-cash/expense')),
      ],
    ];

    final next = <NextStepCard>[];
    void waiting(int? n, bool allowed, String one, String many, String todo, IconData icon, Color c, VoidCallback go) {
      if (n == null || n <= 0 || !allowed) return;
      next.add(NextStepCard(title: '$n ${n == 1 ? one : many}', subtitle: todo, icon: icon, color: c, onTap: go));
    }

    waiting(
      counts.pendingLoading,
      can(Permissions.manifestCreate),
      'parcel to load',
      'parcels to load',
      'Make a manifest',
      Icons.playlist_add_check_outlined,
      AppColors.purple,
      () => open('/loading-sheets/new'),
    );
    waiting(
      counts.pendingDispatch,
      can(Permissions.manifestDispatch),
      'manifest to dispatch',
      'manifests to dispatch',
      'Send the truck',
      Icons.local_shipping_outlined,
      AppColors.indigo,
      () => open('/thc'),
    );
    // Those who cannot dispatch still see how many manifests are open.
    waiting(
      counts.loadingSheetsOpen,
      can(Permissions.manifestRead) && !can(Permissions.manifestDispatch),
      'open manifest',
      'open manifests',
      'See manifests',
      Icons.list_alt_outlined,
      AppColors.indigo,
      () => tab('/loading-sheets'),
    );
    waiting(
      counts.pendingDrs,
      can(Permissions.deliveryAssign),
      'parcel to deliver',
      'parcels to deliver',
      'Give to a rider',
      Icons.delivery_dining_outlined,
      AppColors.orange,
      () => open('/drs/new'),
    );
    waiting(
      counts.pendingPod,
      can(Permissions.deliveryUpload),
      'POD photo to upload',
      'POD photos to upload',
      'Upload POD',
      Icons.photo_camera_outlined,
      AppColors.green,
      () => open('/pod'),
    );

    // Online payments taken for parcels still not delivered: the branch manager's to chase.
    final paid = cashActions ? (ref.watch(paidNotDeliveredProvider).value ?? const []) : const [];
    if (paid.isNotEmpty) {
      next.add(
        NextStepCard(
          title: 'Paid online, not delivered (${paid.length})',
          subtitle: 'Customer paid, parcel still with us',
          icon: Icons.warning_amber_rounded,
          color: AppColors.amber,
          onTap: () => open('/paid-not-delivered'),
        ),
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      // Room at the end for the Scan button.
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
      children: [
        if (can(Permissions.shipmentRead)) ...[const FindShipmentBox(), const SizedBox(height: 14)],
        if (jobs.isNotEmpty) JobGrid(children: jobs),
        if (counts.failures.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: InfoBanner(
              icon: Icons.sync_problem_outlined,
              color: AppColors.danger,
              text: 'Some figures could not be loaded (${counts.failures.first.message}). Pull down to retry.',
            ),
          ),
        const GroupHeading('Today'),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CountCircle(
                  value: counts.todayBookings,
                  label: 'Booked',
                  color: AppColors.primary,
                  onTap: () => tab('/bookings'),
                ),
                CountCircle(
                  value: counts.pendingLoading,
                  label: 'To load',
                  color: AppColors.purple,
                  onTap: () => open('/loading-sheets/new'),
                ),
                CountCircle(
                  value: counts.thcInTransit,
                  label: 'Trucks out',
                  color: AppColors.indigo,
                  onTap: () => tab('/loading-sheets'),
                ),
                CountCircle(
                  value: counts.outForDelivery,
                  label: 'With rider',
                  color: AppColors.orange,
                  onTap: () => tab('/delivery?tab=runs'),
                ),
                CountCircle(
                  value: counts.deliveredToday,
                  label: 'Delivered',
                  color: AppColors.green,
                  onTap: () => tab('/delivery?tab=runs'),
                ),
              ],
            ),
          ),
        ),
        if (next.isNotEmpty) ...[const GroupHeading('Do this next'), ...next],
      ],
    );
  }
}
