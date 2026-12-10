import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/network/api_exception.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/scanner_page.dart';
import '../drs/data/my_work_repository.dart';
import '../pod/presentation/failed_delivery.dart';

/// Reads one barcode / QR value (null when closed). Overridable in tests (there is no camera there).
final smartScanReaderProvider = Provider<Future<String?> Function(BuildContext context)>(
  (ref) =>
      (context) => ScannerPage.scan(context),
);

/// A delivery boy's Scan button: scans one shipment, asks the server what it is to him and offers only what he
/// can do with it now. On his DRS: deliver it (POD) or record that it could not be delivered. Free at his
/// branch: put it on his DRS. Anything else: the server's reason, nothing to do.
Future<void> openSmartScan(BuildContext context, WidgetRef ref) async {
  final read = ref.read(smartScanReaderProvider);
  while (true) {
    if (!context.mounted) return;
    final code = (await read(context))?.trim().toUpperCase();
    if (code == null || code.isEmpty || !context.mounted) return;
    final again = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ScanResultSheet(number: code),
    );
    if (again != true) return;
  }
}

class _ScanResultSheet extends ConsumerStatefulWidget {
  const _ScanResultSheet({required this.number});

  final String number;

  @override
  ConsumerState<_ScanResultSheet> createState() => _ScanResultSheetState();
}

class _ScanResultSheetState extends ConsumerState<_ScanResultSheet> {
  late final Future<SelfDrsCheck> _check = ref
      .read(myWorkRepositoryProvider)
      .checkSelfDrs(widget.number)
      .catchError(
        (Object e) => SelfDrsCheck(
          ok: false,
          number: widget.number,
          reason: e is ApiException ? e.message : 'Could not check it. Try again.',
        ),
      );

  void _go(String location) {
    final router = GoRouter.of(context);
    Navigator.pop(context);
    router.push(location);
  }

  Future<void> _couldNotDeliver(SelfDrsCheck c) async {
    final attempt = await recordFailedDelivery(context, ref, shipmentId: c.shipmentId!, shipmentNo: c.number);
    if (attempt != null && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: FutureBuilder<SelfDrsCheck>(
        future: _check,
        builder: (context, snap) {
          final c = snap.data;
          if (c == null) {
            return const SizedBox(height: 140, child: Center(child: CircularProgressIndicator()));
          }
          final canDeliver = c.mine && c.shipmentId != null;
          final canTake = c.ok && !c.mine && c.shipmentId != null;
          final (status, color) = canDeliver
              ? ('On your DRS', AppColors.green)
              : canTake
              ? ('Can go on your DRS', AppColors.primary)
              : (c.reason ?? 'Nothing you can do with it now.', AppColors.danger);
          final who = [c.receiverName, c.area].whereType<String>().join(' · ');
          final cod = c.codAmount ?? 0;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(c.number, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              if (who.isNotEmpty) Text(who, style: const TextStyle(color: AppColors.textSecondary)),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: color.withValues(alpha: 0.4)),
                ),
                child: Text(
                  status,
                  style: TextStyle(color: color, fontWeight: FontWeight.w700),
                ),
              ),
              if (cod > 0) ...[const SizedBox(height: 8), Text('COD to collect: ${Fmt.money(cod)}')],
              const SizedBox(height: 16),
              if (canDeliver) ...[
                FilledButton.icon(
                  onPressed: () => _go(Uri(path: '/pod', queryParameters: {'shipmentId': c.shipmentId}).toString()),
                  icon: const Icon(Icons.task_alt),
                  label: const Text('Deliver (POD)'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: AppColors.danger),
                  onPressed: () => _couldNotDeliver(c),
                  child: const Text('Could not deliver'),
                ),
                const SizedBox(height: 8),
              ],
              if (canTake) ...[
                FilledButton.icon(
                  onPressed: () => _go(Uri(path: '/drs/self', queryParameters: {'add': c.number}).toString()),
                  icon: const Icon(Icons.add_task),
                  label: const Text('Add to my DRS'),
                ),
                const SizedBox(height: 8),
              ],
              TextButton.icon(
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Scan another'),
              ),
            ],
          );
        },
      ),
    ),
  );
}
