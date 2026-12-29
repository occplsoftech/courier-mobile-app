import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/i18n/i18n.dart';
import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../application/petty_cash_state.dart';
import '../data/petty_cash_models.dart';
import '../data/petty_cash_repository.dart';
import 'petty_cash_widgets.dart';

const rejectReasons = ['Amount wrong', 'Photo unclear', 'Not received'];

/// Handovers and expenses waiting for this user's decision (web: Petty Cash › Cash handovers › Waiting for approval).
/// Pops `true` when something was decided.
class PettyApprovalsPage extends ConsumerStatefulWidget {
  const PettyApprovalsPage({super.key});

  @override
  ConsumerState<PettyApprovalsPage> createState() => _PettyApprovalsPageState();
}

class _PettyApprovalsPageState extends ConsumerState<PettyApprovalsPage> {
  String? _deciding;
  bool _changed = false;

  Color _look(CashHandover h) => h.isExpense ? categoryLook(h.category).$1 : modeLook(h.mode).$1;
  IconData _icon(CashHandover h) => h.isExpense ? categoryLook(h.category).$2 : modeLook(h.mode).$2;

  Future<void> _approve(CashHandover h) async {
    final ok = await confirmAction(
      context,
      title: h.isExpense ? 'Approve expense' : 'Approve handover',
      confirmLabel: h.isExpense ? 'Approve' : 'Received ✓',
      message: h.isExpense
          ? 'Approve the ${Fmt.money(h.amount)} ${h.kindText} of ${h.userName ?? 'this user'}? It comes off the cash they hold.'
          : 'Approve ${Fmt.money(h.amount)} from ${h.userName ?? 'this user'}? Confirm you have checked the proof and '
                'received the money.',
    );
    if (!ok || !mounted) return;
    await _decide(
      h,
      () => ref.read(pettyCashRepositoryProvider).approve(h.id),
      h.isExpense ? 'Expense approved.' : 'Handover approved.',
    );
  }

  Future<void> _reject(CashHandover h) async {
    final reason = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RejectSheet(h: h),
    );
    if (reason == null || !mounted) return;
    await _decide(
      h,
      () => ref.read(pettyCashRepositoryProvider).reject(h.id, reason),
      h.isExpense ? 'Expense rejected.' : 'Handover rejected.',
    );
  }

  Future<void> _decide(CashHandover h, Future<CashHandover> Function() call, String done) async {
    setState(() => _deciding = h.id);
    try {
      await call();
      _changed = true;
      if (mounted) showSuccess(context, done);
    } on ApiException catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      refreshPettyCash(ref);
      if (mounted) setState(() => _deciding = null);
    }
  }

  void _zoom(CashHandover h) => showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: InteractiveViewer(
        child: Image.network(
          h.proofImageUrl!,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Padding(padding: EdgeInsets.all(32), child: Text('The photo could not be loaded.')),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(pettyCashProvider);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        appBar: AppBar(
          flexibleSpace: const AppBarGradient(),
          title: const Text('Waiting for Approval'),
          actions: [
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => refreshPettyCash(ref)),
          ],
        ),
        body: ResponsiveBody(
          child: switch (view) {
            AsyncData(:final value) when value.pending.isEmpty => const EmptyView(
              message: 'Nothing is waiting for you.',
              icon: Icons.task_alt,
            ),
            AsyncData(:final value) => ListView(
              padding: const EdgeInsets.all(16),
              children: [
                HeroCard(
                  color: AppColors.amber,
                  child: Row(
                    children: [
                      const IconBadge(Icons.fact_check_outlined, color: AppColors.amber, size: 44),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${value.pending.length} waiting · '
                              '${Fmt.money(value.pending.fold<num>(0, (s, h) => s + h.amount))}',
                              style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
                            ),
                            Text(
                              value.report.canApproveHandover
                                  ? 'Check the proof and that the money reached you, then approve.'
                                  : 'Cash handed to you: approve it once you have the money.',
                              style: const TextStyle(color: Colors.white, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                for (final h in value.pending) _card(h),
              ],
            ),
            AsyncError(:final error) => ErrorView(error: error, onRetry: () => refreshPettyCash(ref)),
            _ => const LoadingView(message: 'Loading…'),
          },
        ),
      ),
    );
  }

  Widget _card(CashHandover h) {
    final color = _look(h);
    final busy = _deciding == h.id;
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 12),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: color, width: 4)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (h.proofImageUrl != null)
              InkWell(
                onTap: () => _zoom(h),
                child: Image.network(
                  h.proofImageUrl!,
                  height: 160,
                  fit: BoxFit.cover,
                  semanticLabel: tr('Proof photo'),
                  errorBuilder: (_, _, _) => Container(
                    height: 80,
                    color: AppColors.tint(color),
                    alignment: Alignment.center,
                    child: Text('Proof photo · tap to open', style: TextStyle(color: AppColors.onTint(color))),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IconBadge(_icon(h), color: color, size: 40),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${h.userName ?? 'Someone'}${h.toUserName == null ? '' : ' → ${h.toUserName}'}',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                            ),
                            Text(
                              [
                                h.kindText,
                                Fmt.date(h.handoverDate),
                                if (h.reference != null && !h.isExpense) 'Ref ${h.reference}',
                                if (h.proofImageUrl == null && h.isExpense) 'no bill',
                              ].join(' · '),
                              style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        Fmt.money(h.amount),
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: color),
                      ),
                    ],
                  ),
                  if (h.remarks != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('"${h.remarks}"', style: const TextStyle(color: AppColors.textSecondary)),
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: JobButton(
                          label: 'Reject',
                          icon: Icons.close,
                          colors: const [Color(0xFFE8274F), AppColors.primaryDark],
                          onPressed: _deciding != null ? null : () => _reject(h),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: JobButton.deliver(
                          label: busy ? 'Saving…' : (h.isExpense ? 'Approve' : 'Received ✓'),
                          icon: Icons.check,
                          onPressed: _deciding != null ? null : () => _approve(h),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks why: a quick reason or typed text. Pops the reason.
class _RejectSheet extends StatefulWidget {
  const _RejectSheet({required this.h});

  final CashHandover h;

  @override
  State<_RejectSheet> createState() => _RejectSheetState();
}

class _RejectSheetState extends State<_RejectSheet> {
  final _reason = TextEditingController();
  bool _missing = false;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.h.isExpense ? 'Reject expense' : 'Reject handover',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        Text(
          'Reject ${Fmt.money(widget.h.amount)} from ${widget.h.userName ?? 'this user'}? '
          'They will see your reason and can send it again.',
          style: const TextStyle(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in rejectReasons)
              ActionChip(
                label: Text(r),
                backgroundColor: AppColors.tint(AppColors.primary),
                labelStyle: const TextStyle(color: AppColors.primaryDark, fontWeight: FontWeight.w700),
                onPressed: () => setState(() {
                  _reason.text = r;
                  _missing = false;
                }),
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _reason,
          maxLength: 500,
          decoration: InputDecoration(labelText: 'Reason', errorText: _missing ? 'Write a reason.' : null),
        ),
        const SizedBox(height: 8),
        JobButton(
          label: 'Reject',
          icon: Icons.close,
          colors: const [Color(0xFFE8274F), AppColors.primaryDark],
          onPressed: () {
            final r = _reason.text.trim();
            if (r.isEmpty) return setState(() => _missing = true);
            Navigator.of(context).pop(r);
          },
        ),
      ],
    ),
  );
}
