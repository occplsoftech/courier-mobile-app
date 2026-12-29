import 'dart:async';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/permissions.dart';
import '../../core/network/api_exception.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/scanner_page.dart';
import '../../core/widgets/ui.dart';
import '../auth/application/auth_controller.dart';
import '../drs/data/my_work_repository.dart';
import '../duty/application/duty_controller.dart';
import '../pod/presentation/failed_delivery.dart';
import '../quick_scan/data/quick_scan_repository.dart';
import '../shell/scan_menu.dart';
import '../shipments/data/shipment_models.dart';
import '../shipments/data/shipment_repository.dart';
import 'scan_actions.dart';

/// Opens the camera (with "Type no.") and gives back the scanned or typed number; null when closed.
final shipmentScannerProvider = Provider<Future<String?> Function(BuildContext context)>(
  (ref) =>
      (context) => ScannerPage.scan(context, typing: true),
);

/// The bottom-bar Scan: scan a shipment, see it, and do what this person may do with it.
Future<void> scanAndAct(BuildContext context, WidgetRef ref) async {
  while (context.mounted) {
    final code = (await ref.read(shipmentScannerProvider)(context))?.trim();
    if (code == null || code.isEmpty || !context.mounted) return;
    final picked = await showModalBottomSheet<_Picked>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ScanResultSheet(code: code),
    );
    if (picked == null || !context.mounted) return;
    if (picked.action case final action?) return _run(context, ref, action, picked.shipment!);
  }
}

Future<void> _run(BuildContext context, WidgetRef ref, ScanAction action, ShipmentDetail s) async {
  // The AWB finds the shipment on the next screen; people are shown the shipment no.
  final no = s.trackingNumber.isNotEmpty ? s.trackingNumber : s.number;
  String at(String path, String key) => Uri(path: path, queryParameters: {key: no}).toString();
  switch (action) {
    case ScanAction.deliver:
      await context.push(Uri(path: '/pod', queryParameters: {'shipmentId': s.id}).toString());
    case ScanAction.notDelivered:
      await recordFailedDelivery(context, ref, shipmentId: s.id, shipmentNo: s.number);
    case ScanAction.takeOnMyDrs:
      await context.push(at('/drs/self', 'add'));
    case ScanAction.addToDrs:
      await context.push(at('/drs/new', 'awb'));
    case ScanAction.inScan:
      await context.push(at('/quick-scan/in', 'code'));
    case ScanAction.viewPod || ScanAction.openShipment:
      await context.push('/shipments/${s.id}');
    case ScanAction.track:
      openTracking(context, no);
  }
}

/// What the sheet closed with: an action on the shipment, or "scan again" (no action).
typedef _Picked = ({ScanAction? action, ShipmentDetail? shipment});

typedef _Found = ({ShipmentDetail shipment, List<ScanAction> actions, String? reason});

class _ScanResultSheet extends ConsumerStatefulWidget {
  const _ScanResultSheet({required this.code});

  final String code;

  @override
  ConsumerState<_ScanResultSheet> createState() => _ScanResultSheetState();
}

class _ScanResultSheetState extends ConsumerState<_ScanResultSheet> {
  late final Future<_Found> _found = _look();

  Future<_Found> _look() async {
    final session = ref.read(sessionProvider);
    final rider = session?.isDeliveryPerson ?? false;
    try {
      SelfDrsCheck? check;
      ShipmentDetail s;
      try {
        s = await ref.read(shipmentRepositoryProvider).byAwb(widget.code);
      } on ApiException catch (e) {
        if (!rider || e.kind != ApiErrorKind.notFound) rethrow;
        // A customer's own booking may still be only a pickup request: the check issues its shipment, or says why not.
        check = await ref.read(myWorkRepositoryProvider).checkSelfDrs(widget.code);
        final id = check.shipmentId;
        if (id == null) throw ApiException(ApiErrorKind.validation, check.reason ?? e.message);
        s = await ref.read(shipmentRepositoryProvider).byId(id);
      }
      String? checkError;
      if (rider && check == null) {
        try {
          check = await ref
              .read(myWorkRepositoryProvider)
              .checkSelfDrs(s.trackingNumber.isNotEmpty ? s.trackingNumber : widget.code);
        } on ApiException catch (e) {
          checkError = e.message;
        }
      }
      final decided = decideScanActions(
        rider: rider,
        onDuty: ref.read(dutyControllerProvider) is OnDuty,
        status: s.status,
        atMyBranch: s.currentLocationId != null && s.currentLocationId == session?.operatingBranchId,
        check: check,
        canInScan: ref.read(quickScanAccessProvider).inScan,
        canMakeDrs: session?.can(Permissions.deliveryAssign) ?? false,
      );
      unawaited(decided.actions.first.looksOnly ? HapticFeedback.vibrate() : HapticFeedback.mediumImpact());
      return (shipment: s, actions: decided.actions, reason: decided.reason ?? checkError);
    } catch (_) {
      unawaited(HapticFeedback.vibrate());
      rethrow;
    }
  }

  void _again() => Navigator.pop<_Picked>(context, (action: null, shipment: null));

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: FutureBuilder<_Found>(
        future: _found,
        builder: (context, snap) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ...switch (snap) {
              AsyncSnapshot(hasError: true, :final error) => [_Trouble(_message(error!))],
              AsyncSnapshot(hasData: true, :final data) => _shown(data!),
              _ => [
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(child: CircularProgressIndicator()),
                ),
                // The barcode carries the AWB; the shipment no. shows once it is found.
                const Text('Looking up the shipment…', textAlign: TextAlign.center),
              ],
            },
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: _again,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan again'),
            ),
          ],
        ),
      ),
    ),
  );

  static String _message(Object e) => e is ApiException && e.kind == ApiErrorKind.notFound
      ? 'No shipment with this number'
      : e is ApiException
      ? e.message
      : 'Something went wrong. Try again.';

  List<Widget> _shown(_Found f) {
    final s = f.shipment;
    final receiver = s.s('receiverName');
    return [
      Row(
        children: [
          Expanded(
            child: Text(s.number, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
          ),
          TintPill(_statusText(s.status), color: AppColors.indigo),
        ],
      ),
      if (receiver != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(receiver)),
      if (f.reason case final reason?) _Trouble(reason),
      const SizedBox(height: 14),
      for (final (i, a) in f.actions.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: i == 0
              ? FilledButton(onPressed: () => _pick(a, s), child: Text(a.label))
              : OutlinedButton(onPressed: () => _pick(a, s), child: Text(a.label)),
        ),
    ];
  }

  void _pick(ScanAction a, ShipmentDetail s) => Navigator.pop<_Picked>(context, (action: a, shipment: s));

  static String _statusText(String status) {
    final t = status.replaceAll('_', ' ').toLowerCase();
    return t.isEmpty ? '—' : '${t[0].toUpperCase()}${t.substring(1)}';
  }
}

class _Trouble extends StatelessWidget {
  const _Trouble(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Text(
      text,
      style: const TextStyle(color: AppColors.danger, fontWeight: FontWeight.w700),
    ),
  );
}
