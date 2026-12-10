import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/ui.dart';
import '../data/my_deliveries.dart';
import '../data/my_work_repository.dart';

/// Make my DRS: the delivery boy scans or types shipment numbers of his branch and puts them on a new DRS in his
/// own name. The server checks every number (green / red with a reason) and again when he confirms.
class MakeMyDrsPage extends ConsumerStatefulWidget {
  const MakeMyDrsPage({super.key, this.initialNumber});

  /// Scanned from the bottom-bar Scan: added on open.
  final String? initialNumber;

  @override
  ConsumerState<MakeMyDrsPage> createState() => _MakeMyDrsPageState();
}

/// One scanned or typed number: [check] is null while the server is asked.
class _Row {
  _Row(this.number);

  final String number;
  SelfDrsCheck? check;
}

class _MakeMyDrsPageState extends ConsumerState<MakeMyDrsPage> {
  final _field = TextEditingController();
  final _rows = <String, _Row>{};
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialNumber case final n?) WidgetsBinding.instance.addPostFrameCallback((_) => mounted && _add(n));
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  static String _norm(String raw) => raw.trim().toUpperCase();

  List<_Row> get _ok => [
    for (final r in _rows.values)
      if (r.check?.ok ?? false) r,
  ];

  void _say(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  /// Adds [raw] and asks the server about it. False when it was already in the list.
  bool _add(String raw) {
    final n = _norm(raw);
    if (n.isEmpty) return true;
    if (_rows.containsKey(n)) {
      _say('Already in the list');
      return false;
    }
    final row = _Row(n);
    setState(() => _rows[n] = row);
    unawaited(_check(row));
    return true;
  }

  Future<void> _check(_Row row) async {
    SelfDrsCheck c;
    try {
      c = await ref.read(myWorkRepositoryProvider).checkSelfDrs(row.number);
    } on ApiException catch (e) {
      c = SelfDrsCheck(ok: false, number: row.number, reason: e.message);
    }
    if (!mounted || _rows[row.number] != row) return;
    // The same shipment by its other number (tracking vs shipment number): keep one row.
    final id = c.shipmentId;
    if (id != null && _rows.values.any((r) => r != row && r.check?.shipmentId == id)) {
      setState(() => _rows.remove(row.number));
      _say('Already in the list');
      return;
    }
    setState(() => row.check = c);
  }

  _Row? _byId(String id) => _rows.values.where((r) => r.check?.shipmentId == id).firstOrNull;

  Future<void> _scan() => ScannerPage.scanMany(
    context,
    title: 'Make my DRS',
    onCode: (code) {
      final n = _norm(code);
      if (_rows.containsKey(n)) return const ScanFeedback('Already in the list');
      _add(n);
      return ScanFeedback('$n added', ok: true);
    },
  );

  Future<void> _take() async {
    final ok = _ok;
    if (ok.isEmpty) {
      _say('Scan a shipment first');
      return;
    }
    final go = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (_) => _ConfirmSheet(rows: ok),
    );
    if (go != true || !mounted) return;
    await _send(ok);
  }

  Future<void> _send(List<_Row> ok) async {
    setState(() => _sending = true);
    final repo = ref.read(myWorkRepositoryProvider);
    try {
      final result = await repo.startSelfDrs([for (final r in ok) r.check!.shipmentId!]);
      if (!mounted) return;
      final failed = result.rows.where((r) => !r.ok).toList();
      if (failed.isEmpty) return await _openRun(result.drsNumber);
      await _showOutcome(result.drsNumber, failed);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.outcomeUnknown || e.kind == ApiErrorKind.network || e.kind == ApiErrorKind.timeout) {
        // The answer was lost: ask again. Numbers now on my own DRS went; never send them twice.
        final again = await Future.wait(ok.map((r) => repo.checkSelfDrs(r.number).catchError((_) => r.check!)));
        if (!mounted) return;
        if (again.every((c) => c.mine)) return await _openRun(null);
        final went = again.where((c) => c.mine).length;
        setState(() {
          for (var i = 0; i < ok.length; i++) {
            if (again[i].mine) {
              _rows.remove(ok[i].number);
            } else {
              ok[i].check = again[i];
            }
          }
        });
        if (went > 0) {
          ref.invalidate(myRunsProvider);
          ref.invalidate(myDeliveriesProvider);
          _say('$went went out on your DRS. ${e.message}');
          return;
        }
      }
      _say(e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _showOutcome(
    String? drsNumber,
    List<({String shipmentId, String number, bool ok, String? reason})> failed,
  ) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(drsNumber == null ? 'Nothing went out' : '$drsNumber made'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('These did not go:'),
            const SizedBox(height: 8),
            for (final f in failed)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(f.number, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(f.reason ?? 'Not taken.', style: const TextStyle(color: AppColors.danger)),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          if (drsNumber != null)
            FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Open my run'))
          else
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('OK')),
        ],
      ),
    );
    if (!mounted) return;
    if (open == true) return _openRun(drsNumber);
    if (drsNumber != null) {
      ref.invalidate(myRunsProvider);
      ref.invalidate(myDeliveriesProvider);
    }
    setState(() {
      // Sent rows that went leave the list; the ones that did not turn red with their reason.
      final failedIds = {for (final f in failed) f.shipmentId};
      _rows.removeWhere((_, r) => (r.check?.ok ?? false) && !failedIds.contains(r.check!.shipmentId));
      for (final f in failed) {
        final row = _byId(f.shipmentId);
        if (row != null) {
          row.check = SelfDrsCheck(ok: false, number: row.check!.number, reason: f.reason ?? 'Not taken.');
        }
      }
    });
  }

  /// Refreshes My Work and opens the new run ([drsNumber] null after a lost answer: back to My Work).
  Future<void> _openRun(String? drsNumber) async {
    ref.invalidate(myRunsProvider);
    ref.invalidate(myDeliveriesProvider);
    final runs = await ref.read(myRunsProvider.future).catchError((_) => const <Never>[]);
    if (!mounted) return;
    final run = drsNumber == null ? null : runs.where((r) => r.drsNumber == drsNumber).firstOrNull;
    if (run == null) {
      context.go('/home');
    } else {
      context.pushReplacement(run.route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows.values.toList().reversed.toList();
    final n = _ok.length;
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Make my DRS')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SectionCard(
            title: 'Scan or type shipment numbers',
            icon: Icons.qr_code_scanner,
            children: [
              JobButton.scan(label: 'Scan with camera', icon: Icons.qr_code_scanner, onPressed: _scan),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('self-drs-number'),
                      controller: _field,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(hintText: 'Type number'),
                      onSubmitted: (v) {
                        if (_add(v)) _field.clear();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 88,
                    child: FilledButton(
                      onPressed: () {
                        if (_add(_field.text)) _field.clear();
                      },
                      child: const Text('Add'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (rows.isNotEmpty) GroupHeading('Scanned (${rows.length})'),
          for (final r in rows)
            Dismissible(
              key: ValueKey(r.number),
              onDismissed: (_) => setState(() => _rows.remove(r.number)),
              child: _RowTile(row: r),
            ),
        ],
      ),
      bottomNavigationBar: BottomAction(
        child: FilledButton(
          onPressed: _sending ? null : _take,
          child: Text(_sending ? 'Sending…' : 'Take $n on my DRS'),
        ),
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.row});

  final _Row row;

  @override
  Widget build(BuildContext context) {
    final c = row.check;
    final good = c != null && (c.ok || c.mine);
    final color = c == null ? AppColors.neutral : (good ? AppColors.green : AppColors.danger);
    final String detail;
    if (c == null) {
      detail = 'Checking…';
    } else if (c.mine) {
      detail = 'Already on your DRS';
    } else if (c.ok) {
      detail = [c.receiverName, c.area].whereType<String>().join(' · ');
    } else {
      detail = c.reason ?? 'Cannot be taken.';
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: Color.alphaBlend(color.withValues(alpha: 0.08), Colors.white),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: color.withValues(alpha: 0.4)),
      ),
      child: ListTile(
        leading: Icon(c == null ? Icons.hourglass_top : (good ? Icons.check_circle : Icons.cancel), color: color),
        title: Text(c?.number ?? row.number, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(detail),
        trailing: c != null && c.ok
            ? TintPill(c.kind == 'IN_SCANNED' ? 'In-scanned here' : 'Booked here', color: AppColors.green)
            : null,
      ),
    );
  }
}

class _ConfirmSheet extends StatelessWidget {
  const _ConfirmSheet({required this.rows});

  final List<_Row> rows;

  @override
  Widget build(BuildContext context) {
    final cod = rows.fold<num>(0, (sum, r) => sum + (r.check?.codAmount ?? 0));
    final n = rows.length;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              n == 1 ? '1 shipment goes out with you' : '$n shipments go out with you',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            const Text('A new DRS is made in your name.', style: TextStyle(color: AppColors.textSecondary)),
            if (cod > 0) ...[const SizedBox(height: 8), Text('COD to collect: ${Fmt.money(cod)}')],
            const SizedBox(height: 16),
            FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Confirm and go')),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Back to scanning')),
          ],
        ),
      ),
    );
  }
}
