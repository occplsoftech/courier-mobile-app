import 'dart:async';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/permissions.dart';
import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../duty/application/duty_controller.dart';
import '../../duty/presentation/duty_card.dart';
import '../data/drs_repository.dart';
import '../data/my_deliveries.dart';
import '../data/my_work_repository.dart';
import 'my_deliveries_tabs.dart';

/// Home for a delivery person: their own runs (today and yesterday, as the server
/// returns them) and the THCs they are driving.
///
/// Refreshes by itself every [autoRefreshEvery] while it is on screen and when the
/// app comes back to the front, and says when a new DRS has been assigned.
class MyWorkHome extends ConsumerStatefulWidget {
  const MyWorkHome({super.key});

  static const autoRefreshEvery = Duration(seconds: 60);

  @override
  ConsumerState<MyWorkHome> createState() => _MyWorkHomeState();
}

class _MyWorkHomeState extends ConsumerState<MyWorkHome> {
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;
  bool _refreshing = false;

  /// Runs seen so far; null until the first list has loaded (nothing is announced on first open).
  Set<String>? _knownRuns;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _startTimer();
        _autoRefresh();
      },
      onHide: _stopTimer,
    );
    ref.listenManual<AsyncValue<List<DrsRun>>>(myRunsProvider, (_, next) {
      if (next case AsyncData(:final value)) _noteRuns(value);
    }, fireImmediately: true);
    _startTimer();
  }

  @override
  void dispose() {
    _stopTimer();
    _lifecycle.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(MyWorkHome.autoRefreshEvery, (_) => _autoRefresh());
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  static String _key(DrsRun r) => r.route;

  void _noteRuns(List<DrsRun> runs) {
    final known = _knownRuns;
    _knownRuns = {...?known, for (final r in runs) _key(r)};
    if (known == null || !mounted) return;
    // A DRS he made himself (Make my DRS) is no news to him.
    final added = [
      for (final r in runs)
        if (!known.contains(_key(r)) && !r.selfMade) r,
    ];
    if (added.isEmpty) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('New DRS assigned: ${added.map((r) => r.drsNumber ?? 'DRS').join(', ')}')));
  }

  Future<void> _refresh() {
    ref.invalidate(myThcsProvider);
    ref.invalidate(myDeliveriesProvider);
    return ref.refresh(myRunsProvider.future);
  }

  /// A quiet refresh: skipped while one is still loading, or while another screen covers this one.
  Future<void> _autoRefresh() async {
    if (!mounted || _refreshing || ref.read(myRunsProvider).isLoading) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (!TickerMode.valuesOf(context).enabled) return;
    _refreshing = true;
    try {
      await _refresh();
    } catch (_) {
      // The list shows its own error; try again on the next tick.
    } finally {
      _refreshing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final runs = ref.watch(myRunsProvider);
    final thcs = ref.watch(myThcsProvider);
    final refresh = _refresh;

    return Scaffold(
      body: HeaderBand(
        child: ResponsiveBody(
          child: RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                const DutyCard(),
                const SizedBox(height: 12),
                // On top: the assigned shipments list below can be long, and this is his main job of the day.
                JobButton(
                  label: 'Make my DRS',
                  icon: Icons.qr_code_scanner,
                  colors: const [AppColors.primary, AppColors.primaryDark],
                  onPressed: () => context.push('/drs/self'),
                ),
                // Only for a delivery boy the admin has given the booking permission to.
                if (ref.watch(sessionProvider.select((x) => x?.can(Permissions.shipmentCreate) ?? false))) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: JobButton(
                          label: 'Cash booking',
                          icon: Icons.payments_outlined,
                          colors: const [AppColors.teal, AppColors.teal],
                          onPressed: () => context.push('/bookings/new'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: JobButton(
                          label: 'Credit booking',
                          icon: Icons.bolt,
                          colors: const [AppColors.amber, AppColors.amber],
                          onPressed: () => context.push('/bookings/quick'),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 4),
                const MyDeliveriesTabs(),
                const GroupHeading("Today's runs"),
                ...switch (runs) {
                  AsyncData(:final value) when value.isEmpty => [
                    const SizedBox(height: 160, child: EmptyView(message: 'No runs assigned today')),
                  ],
                  AsyncData(:final value) => [for (final r in value) _RunCard(run: r)],
                  AsyncError(:final error) => [ErrorView(error: error, onRetry: refresh)],
                  _ => [const Padding(padding: EdgeInsets.all(32), child: LoadingView())],
                },
                const GroupHeading('My THCs'),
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
      ),
    );
  }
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
          : context.push(run.route),
      children: [
        Text(Fmt.date(run.runDate), style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            TintPill('${run.shipmentCount} total', color: AppColors.indigo),
            TintPill('${run.deliveredCount} delivered', color: AppColors.success),
            TintPill('${run.pendingCount} pending', color: AppColors.orange),
            if (run.failedCount > 0) TintPill('${run.failedCount} failed', color: AppColors.danger),
            if (run.selfMade) const TintPill('Self DRS', color: Color(0xFF6D28D9)),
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
          const IconBadge(Icons.local_shipping_outlined, color: AppColors.indigo, size: 44),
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
                  style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
                ),
              ],
            ),
          ),
          TintPill(statusStyle(thc.status).label, color: AppColors.indigo),
        ],
      ),
    ),
  );
}
