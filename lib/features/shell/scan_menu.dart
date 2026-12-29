import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/auth/permissions.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/scanner_page.dart';
import '../../core/widgets/ui.dart';
import '../auth/application/auth_controller.dart';
import '../quick_scan/data/quick_scan_repository.dart';
import '../scan/scan_and_act.dart';

enum ScanChoice {
  find('Scan a shipment', 'See it and what you can do', Icons.qr_code_scanner, AppColors.indigo),
  inScan('Quick In-scan', 'Parcels that arrived', Icons.move_to_inbox_outlined, AppColors.teal),
  outScan('Quick Out Scan', 'Parcels that leave', Icons.outbox_outlined, AppColors.orange);

  const ScanChoice(this.title, this.subtitle, this.icon, this.color);

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
}

/// What the signed-in person may scan for.
final scanChoicesProvider = Provider<List<ScanChoice>>((ref) {
  // A delivery person's Scan is for his own shipments only.
  if (ref.watch(sessionProvider)?.isDeliveryPerson ?? false) return const [ScanChoice.find];
  final access = ref.watch(quickScanAccessProvider);
  return [
    if (ref.watch(sessionProvider)?.can(Permissions.shipmentRead) ?? false) ScanChoice.find,
    if (access.inScan) ScanChoice.inScan,
    if (access.outScan) ScanChoice.outScan,
  ];
});

/// Opens tracking for a typed or scanned number.
void openTracking(BuildContext context, String number) =>
    context.push(Uri(path: '/track', queryParameters: {'awb': number}).toString());

Future<void> scanToFind(BuildContext context) async {
  final code = await ScannerPage.scan(context);
  if (code != null && context.mounted) openTracking(context, code);
}

/// The Scan button: asks what the scan is for, unless there is only one answer.
Future<void> openScan(BuildContext context, WidgetRef ref) async {
  final choices = ref.read(scanChoicesProvider);
  final choice = choices.length == 1
      ? choices.single
      : await showModalBottomSheet<ScanChoice>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (context) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(bottom: 14),
                    child: Text(
                      'What do you want to scan?',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                  for (final c in choices)
                    NextStepCard(
                      title: c.title,
                      subtitle: c.subtitle,
                      icon: c.icon,
                      color: c.color,
                      onTap: () => Navigator.pop(context, c),
                    ),
                ],
              ),
            ),
          ),
        );
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case ScanChoice.find:
      await scanAndAct(context, ref);
    case ScanChoice.inScan:
      await context.push('/quick-scan/in');
    case ScanChoice.outScan:
      await context.push('/quick-scan/out');
  }
}

/// "Find a shipment" box at the top of Home.
class FindShipmentBox extends StatefulWidget {
  const FindShipmentBox({super.key});

  @override
  State<FindShipmentBox> createState() => _FindShipmentBoxState();
}

class _FindShipmentBoxState extends State<FindShipmentBox> {
  final _number = TextEditingController();

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Card(
    child: TextField(
      controller: _number,
      textInputAction: TextInputAction.search,
      textCapitalization: TextCapitalization.characters,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      onSubmitted: (v) {
        if (v.trim().isEmpty) return;
        _number.clear();
        openTracking(context, v.trim());
      },
      decoration: InputDecoration(
        hintText: 'Find a shipment',
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(vertical: 18),
        border: FieldBorder(borderRadius: BorderRadius.circular(20)),
        enabledBorder: FieldBorder(borderRadius: BorderRadius.circular(20)),
        prefixIcon: const Icon(Icons.search, color: AppColors.indigo),
        suffixIcon: IconButton(
          tooltip: 'Scan to find',
          color: AppColors.indigo,
          icon: const Icon(Icons.qr_code_scanner),
          onPressed: () => scanToFind(context),
        ),
      ),
    ),
  );
}
