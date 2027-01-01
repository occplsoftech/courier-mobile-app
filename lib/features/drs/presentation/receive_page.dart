import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../auth/application/auth_controller.dart';
import '../../loading_sheet/data/loading_sheet_repository.dart';
import '../../loading_sheet/presentation/loading_sheet_detail_page.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../../quick_scan/data/package_tally.dart';
import '../data/drs_repository.dart';
import '../data/pickup_receipt.dart';
import '../../../core/scan_code.dart';
import '../../../core/widgets/ui.dart';

/// Receive an incoming THC: scan or tick what arrived; the rest is reported missing.
class ReceivePage extends ConsumerStatefulWidget {
  const ReceivePage({super.key, required this.manifestId});

  final String manifestId;

  @override
  ConsumerState<ReceivePage> createState() => _ReceivePageState();
}

/// A parcel of the manifest may have been received before, by Quick In-scan or an earlier part receipt. Only those
/// still on the way can be received or missing.
extension on SheetWithShipments {
  List<ShipmentSummary> get onTheWay => shipments.where((s) => s.status == 'DISPATCHED').toList();
}

class _ReceivePageState extends ConsumerState<ReceivePage> {
  final _received = <String>{};

  /// Package scans of a "Pickup to my hub" sheet, which is received by scan only: see [_pickupOf].
  PickupReceipt? _pickup;
  final _scan = TextEditingController();
  final _remarks = TextEditingController();
  bool _submitting = false;
  BulkResult? _result;

  /// What was sent when the answer got lost. The server may have saved it, and sending it again would raise a second
  /// shortage ticket, so the next try looks first.
  ///
  /// [unverifiable]: a lost pickup receipt that had no complete parcel. The server receives none of them, so no
  /// status shows whether it was saved; kept from what was actually sent, whatever is scanned after.
  ({Set<String> received, bool missing, bool unverifiable})? _maybeSent;

  /// True when [_result] was read back from the shipments, so a shortage ticket has no number here.
  bool _ticketUnknown = false;

  /// Shows the result when the lost receipt was saved after all: its shipments have left the status they had.
  Future<bool> _showIfSaved(SheetWithShipments data) async {
    final sent = _maybeSent;
    if (sent == null) return false;
    final now = {
      for (final s in await ref.read(loadingSheetRepositoryProvider).shipmentsOf(widget.manifestId))
        s.trackingNumber: s.status,
    };
    final before = data.shipments.where((s) => sent.received.contains(s.trackingNumber));
    if (!before.any((s) => now[s.trackingNumber] != null && now[s.trackingNumber] != s.status)) return false;
    // A pickup parcel still short of packages is listed as short in the result, not twice.
    final short = _shortNow(_pickupOf(data));
    final notSaved = before
        .where((s) => now[s.trackingNumber] == 'DISPATCHED' && !short.contains(s.trackingNumber))
        .toList();
    final savedCount = before.where((s) => now[s.trackingNumber] != 'DISPATCHED').length;
    if (mounted) {
      setState(() {
        _ticketUnknown = sent.missing;
        _result = BulkResult(
          results: [
            for (final s in notSaved)
              MovementOutcome(reference: s.number, success: false, message: 'Not received. Scan it again.'),
          ],
          successCount: savedCount,
          failureCount: notSaved.length,
        );
      });
    }
    return true;
  }

  @override
  void dispose() {
    _scan.dispose();
    _remarks.dispose();
    super.dispose();
  }

  /// The package tally of a pickup sheet; null for any other sheet.
  PickupReceipt? _pickupOf(SheetWithShipments data) =>
      data.sheet.pickupToHub ? _pickup ??= PickupReceipt(data.onTheWay) : null;

  /// A pickup receipt with no parcel complete: the server receives none of them, so a lost answer cannot be checked
  /// from the parcels' status.
  bool _nothingToCheck(PickupReceipt? pickup) => pickup != null && pickup.complete == 0;

  /// Pickup parcels with some but not all packages scanned.
  Set<String> _shortNow(PickupReceipt? pickup) => {
    for (final t in pickup?.tallies.values ?? const <PackageTally>[])
      if (t.scanned.isNotEmpty && !t.complete) t.trackingNumber,
  };

  /// What was received, as sent to the server.
  Set<String> _receivedOf(SheetWithShipments data) => _pickupOf(data)?.received.toSet() ?? _received;

  void _mark(String raw, SheetWithShipments data) {
    final awb = raw.trim();
    _scan.clear();
    // While a receipt is being sent, what it holds must not change under it.
    if (awb.isEmpty || _submitting) return;
    if (_pickupOf(data) case final pickup?) {
      final (:ack, :tally) = pickup.scan(awb);
      if (ack == ScanAck.added) {
        setState(() {});
        showSuccess(context, '${tally!.number}: ${tally.scanned.length} of ${tally.quantity} packages scanned.');
        return;
      }
      if (ack != ScanAck.wrongShipment) {
        final message = switch (ack) {
          ScanAck.duplicate => 'This package is already scanned.',
          ScanAck.needsPackage => 'That is the shipment code. Scan the label on each package.',
          _ => '${tally!.number} has only ${tally.quantity} package(s).',
        };
        showFailure(context, ApiException(ApiErrorKind.validation, message));
        return;
      }
    }
    final s = data.shipments
        .where((x) => matchesScan(trackingNumber: x.trackingNumber, shipmentNumber: x.shipmentNumber, raw: awb))
        .firstOrNull;
    if (s == null) {
      showFailure(context, ApiException(ApiErrorKind.validation, '$awb is not on manifest ${data.sheet.number}.'));
      return;
    }
    if (!data.onTheWay.contains(s)) {
      showFailure(
        context,
        ApiException(ApiErrorKind.validation, '${s.number} needs no receipt: it is ${statusStyle(s.status).label}.'),
      );
      return;
    }
    if (data.sheet.pickupToHub) {
      showFailure(context, ApiException(ApiErrorKind.validation, '$awb is not a package label of ${s.number}.'));
      return;
    }
    setState(() => _received.add(s.trackingNumber));
    showSuccess(context, '${s.number} received.');
  }

  Future<void> _confirm(SheetWithShipments data) async {
    final pickup = _pickupOf(data);
    final received = _receivedOf(data);
    if (received.isEmpty || _submitting) return;
    final missing = data.onTheWay.map((s) => s.trackingNumber).where((t) => !received.contains(t)).toList();
    final short = pickup == null ? 0 : received.length - pickup.complete;
    final ok = await confirmAction(
      context,
      title: 'Confirm receipt?',
      message: [
        if (pickup == null)
          '${received.length} of ${data.onTheWay.length} shipments received.'
        else
          '${pickup.scannedCount} of ${pickup.totalPackages} packages scanned.',
        if (short > 0) '$short shipment(s) short of packages stay on the manifest and go on the shortage ticket.',
        if (missing.isNotEmpty) '${missing.length} will be reported missing and a shortage ticket raised.',
      ].join('\n\n'),
      confirmLabel: 'Confirm',
    );
    if (!ok || !mounted) return;
    setState(() => _submitting = true);
    // Set just before the request goes; null when it never went.
    bool? sentNoneComplete;
    try {
      if (await _showIfSaved(data) || !mounted) return;
      if (_maybeSent?.unverifiable ?? false) {
        // Short parcels stay DISPATCHED whether the lost receipt was saved or not: nothing shows it was.
        setState(() => _submitting = false);
        final again = await confirmAction(
          context,
          title: 'Send again?',
          message:
              'The last answer was lost and none of these parcels could be checked. The receipt and its shortage '
              'ticket may already be recorded. Check the shortage tickets on the web first: sending again may raise a '
              'second ticket.',
          confirmLabel: 'Send again',
        );
        if (!again || !mounted) return;
        setState(() => _submitting = true);
      }
      // What this request holds, fixed before it goes: a later scan must not change how a lost answer is judged.
      final noneComplete = _nothingToCheck(pickup);
      sentNoneComplete = noneComplete;
      final result = await ref
          .read(drsRepositoryProvider)
          .inScan(
            branchId: ref.read(sessionProvider)!.operatingBranchId!,
            received: received.toList(),
            manifestNumber: data.sheet.number,
            missing: missing,
            remarks: _remarks.text,
            scannedPackages: pickup?.scannedPackages,
          );
      if (mounted) setState(() => _result = result);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.outcomeUnknown) {
        _maybeSent = (
          received: {...received},
          missing: missing.isNotEmpty,
          // Once a lost request could not be checked, no later one makes it checkable.
          unverifiable: (_maybeSent?.unverifiable ?? false) || (sentNoneComplete ?? _nothingToCheck(pickup)),
        );
      }
      if (_maybeSent != null) {
        try {
          if (await _showIfSaved(data)) return;
        } on ApiException {
          // Still no signal: say so below.
        }
        if (!mounted) return;
        showSubmitFailure(
          context,
          ApiException(
            ApiErrorKind.network,
            _maybeSent!.unverifiable
                ? 'The connection dropped. The receipt and its shortage ticket may already be recorded, and the app '
                      'cannot check it. Check the shortage tickets on the web before you confirm again.'
                : 'The connection dropped. The receipt may already be saved. '
                      'When you have signal, press Confirm again: the app checks before it sends anything.',
          ),
          title: 'Receipt not confirmed',
          scene: ResultScene.inScan,
        );
        return;
      }
      showSubmitFailure(context, e, title: 'Receipt not saved', scene: ResultScene.inScan);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(loadingSheetDetailProvider(widget.manifestId));
    final branches = ref.watch(branchNamesProvider).value ?? const <String, Branch>{};
    final pending = data.value?.onTheWay ?? const <ShipmentSummary>[];
    final pickup = data.value == null ? null : _pickupOf(data.value!);
    final received = data.value == null ? _received : _receivedOf(data.value!);
    final toArrive = pending.where((s) => !received.contains(s.trackingNumber)).toList();
    final arrived = pending.where((s) => received.contains(s.trackingNumber)).toList();
    final from = data.value?.sheet.fromLabel(branches);
    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: TwoLineTitle(above: data.value?.sheet.number, title: from == null ? 'Receive parcels' : 'From $from'),
      ),
      bottomNavigationBar: pending.isEmpty || _result != null
          ? null
          : BottomAction(
              child: FilledButton(
                onPressed: received.isEmpty || _submitting ? null : () => _confirm(data.requireValue),
                child: _submitting
                    ? const ButtonSpinner()
                    : Text(switch (pickup) {
                        null when received.isEmpty => 'Scan a parcel to start',
                        null => 'Confirm ${Fmt.count(received.length, 'parcel')}',
                        _ when received.isEmpty => 'Scan a package to start',
                        final p => 'Confirm ${Fmt.count(p.scannedCount, 'package')}',
                      }),
              ),
            ),
      body: switch (data) {
        AsyncData() when _result != null => ResponsiveBody(
          child: _ResultView(
            result: _result!,
            ticketUnknown: _ticketUnknown,
            short: [
              for (final t in pickup?.tallies.values ?? const <PackageTally>[])
                if (t.scanned.isNotEmpty && !t.complete)
                  '${t.number}: ${t.scanned.length} of ${t.quantity} packages scanned. '
                      'Not received: it stays on the manifest.',
            ],
          ),
        ),
        AsyncData(:final value) => HeaderBand(
          child: ResponsiveBody(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                if (pending.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Row(
                        children: [
                          IconBadge(Icons.check, color: AppColors.green, size: 46),
                          SizedBox(width: 14),
                          Expanded(
                            child: Text(
                              'Nothing is left to receive on this manifest.',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else ...[
                  if (pickup != null)
                    _Progress(done: pickup.scannedCount, total: pickup.totalPackages, unit: 'package')
                  else
                    _Progress(done: arrived.length, total: pending.length),
                  const SizedBox(height: 14),
                  JobButton.scan(
                    label: pickup == null ? 'Scan parcel' : 'Scan packages',
                    icon: Icons.qr_code_scanner,
                    onPressed: () async {
                      if (_submitting) return;
                      if (pickup != null) {
                        await ScannerPage.scanMany(
                          context,
                          title: 'Scan packages',
                          onCode: (v) {
                            final ack = pickup.scan(v).ack;
                            if (mounted) setState(() {});
                            return ScanFeedback(
                              switch (ack) {
                                ScanAck.added => '${pickup.scannedCount} of ${pickup.totalPackages} packages scanned',
                                ScanAck.duplicate => 'This package is already scanned',
                                ScanAck.needsPackage => 'That is the shipment code. Scan the label on each package.',
                                ScanAck.outOfRange => 'No such package on this shipment',
                                ScanAck.wrongShipment => 'Not a package on this manifest',
                              },
                              ok: ack == ScanAck.added,
                              finished: pickup.scannedCount == pickup.totalPackages,
                            );
                          },
                        );
                        return;
                      }
                      final v = await ScannerPage.scan(context);
                      if (v != null && mounted) _mark(v, value);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _scan,
                    textCapitalization: TextCapitalization.characters,
                    onSubmitted: (v) => _mark(v, value),
                    decoration: InputDecoration(
                      hintText: pickup == null ? 'Or type the shipment no.' : 'Or type the package no.',
                      fillColor: AppColors.surface,
                      prefixIcon: Icon(Icons.keyboard_outlined),
                    ),
                  ),
                  if (pickup != null) ...[
                    const GroupHeading('Scan every package label'),
                    for (final s in pending) _packageTile(s, pickup.tallies[s.trackingNumber]!),
                  ] else if (toArrive.isNotEmpty) ...[
                    GroupHeading(
                      'Still to arrive',
                      trailing: TextButton(
                        onPressed: () => setState(() => _received.addAll(pending.map((s) => s.trackingNumber))),
                        child: const Text('All arrived'),
                      ),
                    ),
                    for (final s in toArrive) _tile(s, received: false),
                  ],
                  if (pickup == null && arrived.isNotEmpty) ...[
                    GroupHeading(
                      'Arrived',
                      trailing: TextButton(onPressed: () => setState(_received.clear), child: const Text('Clear all')),
                    ),
                    for (final s in arrived) _tile(s, received: true),
                  ],
                  const SizedBox(height: 8),
                  TextField(
                    controller: _remarks,
                    decoration: const InputDecoration(labelText: 'Remarks (optional)', fillColor: AppColors.surface),
                  ),
                ],
                if (value.shipments.length > pending.length) ...[
                  const GroupHeading('Not waiting for receipt'),
                  for (final s in value.shipments.where((s) => !pending.contains(s)))
                    ListTile(title: Text(s.number), trailing: StatusBadge(s.status)),
                ],
              ],
            ),
          ),
        ),
        AsyncError(:final error) => ErrorView(
          error: error,
          onRetry: () => ref.invalidate(loadingSheetDetailProvider(widget.manifestId)),
        ),
        _ => const LoadingView(),
      },
    );
  }

  /// A pickup parcel: how many of its packages are scanned. Never ticked by hand.
  Widget _packageTile(ShipmentSummary s, PackageTally t) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    child: ListTile(
      leading: Icon(
        t.complete ? Icons.check_circle : Icons.inventory_2_outlined,
        color: t.complete ? AppColors.success : AppColors.orange,
      ),
      title: Text(s.number),
      subtitle: Text([s.receiverName, s.toCity].nonNulls.join(' · ')),
      trailing: Text(
        '${t.scanned.length}/${t.quantity}',
        style: TextStyle(fontWeight: FontWeight.w800, color: t.complete ? AppColors.success : AppColors.textSecondary),
      ),
    ),
  );

  Widget _tile(ShipmentSummary s, {required bool received}) => PickTile(
    selected: received,
    onChanged: (v) => setState(() => v ? _received.add(s.trackingNumber) : _received.remove(s.trackingNumber)),
    title: s.number,
    color: AppColors.teal,
    icon: Icons.inventory_2_outlined,
    iconColor: AppColors.orange,
    lines: [
      Text([s.receiverName, s.toCity].nonNulls.join(' · '), style: const TextStyle(color: AppColors.textSecondary)),
    ],
  );
}

/// Ring with how many have arrived, and how many are left in words.
class _Progress extends StatelessWidget {
  const _Progress({required this.done, required this.total, this.unit = 'parcel'});

  final int done;
  final int total;

  /// What is counted: parcel, or package on a pickup sheet.
  final String unit;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 84,
            child: Stack(
              fit: StackFit.expand,
              children: [
                CircularProgressIndicator(
                  value: done / total,
                  strokeWidth: 11,
                  backgroundColor: AppColors.border,
                  color: const Color(0xFF12B5A6),
                ),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('$done/$total', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  done == total ? 'All arrived' : '${Fmt.count(total - done, unit)} left',
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  done == total
                      ? 'Confirm to finish'
                      : unit == 'package'
                      ? 'Scan the label on each package'
                      : 'Scan each one as it arrives',
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _ResultView extends StatelessWidget {
  const _ResultView({required this.result, required this.ticketUnknown, this.short = const []});

  final BulkResult result;
  final bool ticketUnknown;

  /// Pickup parcels sent with only some packages scanned: the server leaves them on the manifest.
  final List<String> short;

  ResultKind get _kind {
    final kind = ResultKind.ofCounts(ok: result.successCount, failed: result.failureCount);
    return short.isNotEmpty && kind == ResultKind.success ? ResultKind.warning : kind;
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      const SizedBox(height: 18),
      ResultSceneView(ResultScene.inScan, _kind),
      const SizedBox(height: 26),
      Text(
        '${result.successCount} received${result.failureCount > 0 ? ', ${result.failureCount} failed' : ''}',
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      if (result.shortageTicket != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Shortage ticket ${result.shortageTicket} raised for the missing shipments.',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.danger),
          ),
        ),
      if (ticketUnknown)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            'The connection dropped before the shortage ticket number arrived. Find the ticket on the web.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.danger),
          ),
        ),
      const SizedBox(height: 12),
      for (final o in result.results.where((o) => !o.success))
        ListTile(
          leading: const Icon(Icons.error_outline, color: AppColors.danger),
          title: Text(o.reference),
          subtitle: Text(o.message ?? 'Failed'),
        ),
      for (final line in short)
        ListTile(
          leading: const Icon(Icons.report_problem_outlined, color: AppColors.warning),
          title: Text(line),
        ),
      const SizedBox(height: 12),
      FilledButton(onPressed: () => context.pop(), child: const Text('Done')),
    ],
  );
}
