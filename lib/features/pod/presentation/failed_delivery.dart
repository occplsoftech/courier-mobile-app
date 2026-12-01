import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/permissions.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../auth/application/auth_controller.dart';
import '../../shipments/data/shipment_models.dart';
import '../../shipments/data/shipment_repository.dart';
import '../data/pod_repository.dart';

/// Same writers as POD.
bool canRecordFailedDelivery(WidgetRef ref) {
  final s = ref.watch(sessionProvider);
  return s != null && (s.can(Permissions.deliveryDeliver) || s.can(Permissions.deliveryUpload));
}

/// Asks why the delivery failed, confirms, then records it on the server.
/// Returns the recorded attempt, or null when cancelled, refused or not confirmed.
Future<DeliveryAttempt?> recordFailedDelivery(
  BuildContext context,
  WidgetRef ref, {
  required String shipmentId,
  required String trackingNumber,
}) async {
  final input = await showDialog<({FailureReason reason, String note})>(
    context: context,
    builder: (_) => const _FailedDeliveryForm(),
  );
  if (input == null || !context.mounted) return null;
  final ok = await confirmAction(
    context,
    title: 'Record failed delivery?',
    message:
        '$trackingNumber: ${input.reason.label}.\n'
        'The shipment goes back to the branch and the attempt is counted. '
        'After ${DeliveryAttempt.returnDueAfter} failed attempts it is flagged for return.',
    confirmLabel: 'Record',
  );
  if (!ok || !context.mounted) return null;

  final shipments = ref.read(shipmentRepositoryProvider);
  // Attempts already counted, to tell a lost answer that landed from one that did not.
  final before = await shipments
      .byId(shipmentId)
      .then<int?>((s) => DeliveryAttempt.ofShipment(s)?.attempts ?? 0, onError: (_) => null);
  try {
    final attempt = await ref
        .read(podRepositoryProvider)
        .deliveryFailed(shipmentId: shipmentId, reason: input.reason, note: input.note);
    if (context.mounted) await _showResult(context, trackingNumber, attempt);
    return attempt;
  } on ApiException catch (e) {
    if (!context.mounted) return null;
    if (e.outcomeUnknown) {
      // The attempt may have been recorded. Look before offering another try:
      // recorded means the shipment left OUT_FOR_DELIVERY with one more attempt.
      final s = await shipments.byId(shipmentId).then<ShipmentDetail?>((s) => s, onError: (_) => null);
      if (!context.mounted) return null;
      final now = s == null ? null : DeliveryAttempt.ofShipment(s);
      if (s != null && s.status != 'OUT_FOR_DELIVERY' && now != null && (before == null || now.attempts > before)) {
        await _showResult(context, trackingNumber, now);
        return now;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Not confirmed'),
          content: const Text(
            'The server did not answer in time. The failed attempt may or may not have been recorded.\n\n'
            'Open the shipment and check its delivery attempts before trying again, '
            'so the same attempt is not counted twice.',
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        ),
      );
      return null;
    }
    showSubmitFailure(context, e, title: 'Attempt not recorded', scene: ResultScene.delivery);
    return null;
  }
}

Future<void> _showResult(BuildContext context, String trackingNumber, DeliveryAttempt a) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: Icon(
      a.returnDue ? Icons.keyboard_return : Icons.event_repeat,
      color: a.returnDue ? AppColors.danger : AppColors.warning,
      size: 40,
    ),
    title: Text('Attempt ${a.attempts} recorded'),
    content: Text(
      a.returnDue
          ? '$trackingNumber has failed ${a.attempts} delivery attempts (${a.reasonLabel}). '
                'It is back at the branch and due for return.'
          : '$trackingNumber is back at the branch for the next DRS (${a.reasonLabel}).',
    ),
    actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
  ),
);

class _FailedDeliveryForm extends StatefulWidget {
  const _FailedDeliveryForm();

  @override
  State<_FailedDeliveryForm> createState() => _FailedDeliveryFormState();
}

class _FailedDeliveryFormState extends State<_FailedDeliveryForm> {
  FailureReason? _reason;
  final _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reason;
    if (reason == null) {
      setState(() => _error = 'Choose why the delivery failed.');
      return;
    }
    if (reason == FailureReason.other && _note.text.trim().isEmpty) {
      setState(() => _error = 'Add a note for "Other".');
      return;
    }
    Navigator.pop(context, (reason: reason, note: _note.text.trim()));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Could not deliver?'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        RadioGroup<FailureReason>(
          groupValue: _reason,
          onChanged: (v) => setState(() {
            _reason = v;
            _error = null;
          }),
          child: Column(
            children: [
              for (final r in FailureReason.values)
                RadioListTile<FailureReason>(
                  value: r,
                  title: Text(r.label),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                ),
            ],
          ),
        ),
        TextField(
          controller: _note,
          maxLength: FailureReason.maxNoteLength,
          maxLines: 2,
          onChanged: (_) => _error == null ? null : setState(() => _error = null),
          decoration: InputDecoration(
            labelText: _reason == FailureReason.other ? 'Note (required)' : 'Note (optional)',
          ),
        ),
        if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.danger)),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _submit, child: const Text('Continue')),
    ],
  );
}
