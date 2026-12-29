import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../application/duty_controller.dart';
import 'duty_disclosure_page.dart';

String _hm(DateTime t) => DateFormat('HH:mm').format(t.toLocal());

/// Start / End duty on the delivery-person home, above the runs.
class DutyCard extends ConsumerWidget {
  const DutyCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final duty = ref.watch(dutyControllerProvider);

    Future<void> start() async {
      if (!await DutyDisclosurePage.show(context)) return;
      await ref.read(dutyControllerProvider.notifier).start();
    }

    Future<void> end() async {
      final sure = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('End duty?'),
          content: const Text('Location sharing stops and your runs close until you start duty again.'),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('End duty')),
          ],
        ),
      );
      if (sure != true) return;
      final ended = await ref.read(dutyControllerProvider.notifier).end();
      if (!ended && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(pendingEndMessage)));
      }
    }

    final (color, icon, title, lines, warning, button) = switch (duty) {
      OnDuty(:final duty, :final lastFix, :final queued, :final warning) => (
        AppColors.success,
        Icons.my_location,
        'On duty since ${_hm(duty.startedAt)}',
        [
          lastFix == null
              ? 'Waiting for location…'
              : [
                  '${lastFix.lat.toStringAsFixed(6)}, ${lastFix.lng.toStringAsFixed(6)}',
                  if (lastFix.accuracyM case final a?) ' ±$a m',
                  ' · ${_hm(lastFix.at)}',
                ].join(),
          if (queued > 0) '$queued queued',
        ],
        warning,
        OutlinedButton.icon(
          onPressed: end,
          icon: const Icon(Icons.stop_circle_outlined),
          label: const Text('End duty'),
        ),
      ),
      Starting() => (
        AppColors.neutral,
        Icons.location_searching,
        'Starting duty…',
        const <String>[],
        null,
        const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
      ),
      DutyError(:final message) => (
        AppColors.danger,
        Icons.location_disabled,
        'Off duty',
        [message],
        null,
        JobButton.deliver(onPressed: start, icon: Icons.play_arrow, label: 'Start duty'),
      ),
      OffDuty(:final pendingEnd) => (
        AppColors.neutral,
        Icons.location_off_outlined,
        'Off duty',
        [
          pendingEnd
              ? pendingEndMessage
              : 'Start duty to open your runs. Your location is shared with your branch only while on duty.',
        ],
        null,
        JobButton.deliver(onPressed: start, icon: Icons.play_arrow, label: 'Start duty'),
      ),
    };

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconBadge(icon, color: color, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                ),
              ],
            ),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  line,
                  style: TextStyle(color: duty is DutyError ? AppColors.danger : AppColors.textSecondary, fontSize: 14),
                ),
              ),
            if (warning != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  warning,
                  style: const TextStyle(color: AppColors.danger, fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 12),
            if (duty is Starting) Center(child: button) else SizedBox(width: double.infinity, child: button),
          ],
        ),
      ),
    );
  }
}
