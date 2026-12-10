import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/widgets/state_views.dart';
import '../../auth/application/auth_controller.dart';
import '../data/my_deliveries.dart';
import '../data/my_work_repository.dart';
import 'drs_widgets.dart';

const _pendingColor = Color(0xFFB43D05);
const _deliveredColor = Color(0xFF0D7030);
const _podColor = Color(0xFF6D28D9);
const _rejectedColor = Color(0xFFC62828);
const _callColor = Color(0xFF1849C6);
const _mapColor = Color(0xFF0A6D67);
const _ink = Color(0xFF1E2140);
const _muted = Color(0xFF5D6285);

enum _Tab { pending, delivered, pod }

/// My Deliveries on My Work (Design A): three big colour tabs with counts, and the chosen tab's cards below.
class MyDeliveriesTabs extends ConsumerStatefulWidget {
  const MyDeliveriesTabs({super.key});

  @override
  ConsumerState<MyDeliveriesTabs> createState() => _MyDeliveriesTabsState();
}

class _MyDeliveriesTabsState extends ConsumerState<MyDeliveriesTabs> {
  _Tab _tab = _Tab.pending;

  /// Opens [location] and refreshes the counts and runs when he comes back.
  Future<void> _open(String location) async {
    await context.push(location);
    if (!mounted) return;
    ref.invalidate(myDeliveriesProvider);
    ref.invalidate(myRunsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(myDeliveriesProvider);
    final d = async.value ?? const MyDeliveries();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _TabButton(
              key: const Key('tab-pending'),
              label: 'Pending',
              icon: Icons.local_shipping_outlined,
              count: d.pendingCount,
              color: _pendingColor,
              selected: _tab == _Tab.pending,
              onTap: () => setState(() => _tab = _Tab.pending),
            ),
            const SizedBox(width: 8),
            _TabButton(
              key: const Key('tab-delivered'),
              label: 'Delivered',
              icon: Icons.check_circle_outline,
              count: d.deliveredCount,
              color: _deliveredColor,
              selected: _tab == _Tab.delivered,
              onTap: () => setState(() => _tab = _Tab.delivered),
            ),
            const SizedBox(width: 8),
            _TabButton(
              key: const Key('tab-pod'),
              label: 'POD',
              icon: Icons.photo_camera_outlined,
              count: d.podPendingCount,
              color: _podColor,
              selected: _tab == _Tab.pod,
              onTap: () => setState(() => _tab = _Tab.pod),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ...switch (async) {
          AsyncError(:final error) when async.value == null => [
            ErrorView(error: error, onRetry: () => ref.invalidate(myDeliveriesProvider)),
          ],
          AsyncLoading() when async.value == null => [const Padding(padding: EdgeInsets.all(24), child: LoadingView())],
          _ => switch (_tab) {
            _Tab.pending => _pending(d.pending),
            _Tab.delivered => _delivered(d.delivered),
            _Tab.pod => _pod(d.podPending),
          },
        },
      ],
    );
  }

  List<Widget> _pending(List<DeliveryItem> items) {
    if (items.isEmpty) return const [_Empty(icon: Icons.celebration_outlined, text: 'Nothing pending — well done')];
    final today = DateUtils.dateOnly(DateTime.now());
    return [
      for (final i in items)
        _Card(
          color: _pendingColor,
          title: i.receiverName ?? i.trackingNumber,
          chip: (i.codAmount ?? 0) > 0
              ? _Chip('COD ${Fmt.money(i.codAmount!)}', _pendingColor, const Color(0xFFFFF4E5))
              : const _Chip('Prepaid', _deliveredColor, Color(0xFFE7F5EC)),
          lines: [
            [i.trackingNumber, i.drsNumber].nonNulls.join(' · '),
            if (i.assignedAt != null && DateUtils.dateOnly(i.assignedAt!.toLocal()).isBefore(today))
              'Out since ${Fmt.date(i.assignedAt!.toLocal())}',
          ],
          address: i.receiverAddress,
          actions: [
            if (i.receiverContact != null && i.receiverContact!.isNotEmpty)
              _Action('Call', Icons.phone_outlined, _callColor, () => callNumber(i.receiverContact!), soft: true),
            if (i.receiverAddress != null && i.receiverAddress!.isNotEmpty)
              _Action('Map', Icons.map_outlined, _mapColor, () => openInMaps(i.receiverAddress!), soft: true),
            _Action('Deliver', Icons.task_alt, _pendingColor, () => _open('/pod?shipmentId=${i.shipmentId}')),
          ],
        ),
    ];
  }

  List<Widget> _delivered(List<DeliveryItem> items) {
    if (items.isEmpty) return const [_Empty(icon: Icons.inbox_outlined, text: 'No deliveries in the last 7 days')];
    final out = <Widget>[];
    final groups = <DateTime, List<DeliveryItem>>{};
    for (final i in items) {
      final day = DateUtils.dateOnly((i.deliveredAt ?? DateTime.now()).toLocal());
      groups.putIfAbsent(day, () => []).add(i);
    }
    for (final e in groups.entries) {
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
          child: Text(
            '${_dayLabel(e.key)} · ${e.value.length}',
            style: const TextStyle(color: _muted, fontWeight: FontWeight.w600),
          ),
        ),
      );
      for (final i in e.value) {
        out.add(
          _Card(
            color: _deliveredColor,
            title: i.receiverName ?? i.trackingNumber,
            chip: _podChip(i.podState),
            lines: [
              [
                i.trackingNumber,
                if (i.deliveredAt != null) TimeOfDay.fromDateTime(i.deliveredAt!.toLocal()).format(context),
              ].join(' · '),
              if (i.podState == PodState.rejected && i.podReason != null) 'Rejected: ${i.podReason}',
            ],
          ),
        );
      }
    }
    return out;
  }

  List<Widget> _pod(List<DeliveryItem> items) {
    if (items.isEmpty) return const [_Empty(icon: Icons.verified_outlined, text: 'All photos uploaded')];
    final canUpload = ref.read(sessionProvider)?.canUploadPod ?? true;
    List<String> askOffice(List<String> lines) => canUpload ? lines : [...lines, 'Ask the office to upload'];
    return [
      for (final i in items)
        if (i.podState == PodState.rejected)
          _Card(
            color: _rejectedColor,
            title: i.receiverName ?? i.trackingNumber,
            lines: askOffice([
              [i.trackingNumber, if (i.deliveredAt != null) Fmt.date(i.deliveredAt!.toLocal())].join(' · '),
              'Rejected: ${i.podReason ?? 'photo not accepted'}',
            ]),
            actions: [
              if (canUpload)
                _Action(
                  'Upload again',
                  Icons.photo_camera,
                  _rejectedColor,
                  () => _open('/pod?shipmentId=${i.shipmentId}&after=1'),
                ),
            ],
          )
        else
          _Card(
            color: _podColor,
            title: i.receiverName ?? i.trackingNumber,
            lines: askOffice([
              [i.trackingNumber, if (i.deliveredAt != null) Fmt.date(i.deliveredAt!.toLocal())].join(' · '),
              'No photo yet',
            ]),
            actions: [
              if (canUpload)
                _Action(
                  'Upload POD',
                  Icons.photo_camera,
                  _podColor,
                  () => _open('/pod?shipmentId=${i.shipmentId}&after=1'),
                ),
            ],
          ),
    ];
  }

  static String _dayLabel(DateTime day) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (day == today) return 'Today';
    if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
    return Fmt.date(day);
  }

  static _Chip _podChip(PodState? s) => switch (s) {
    PodState.approved => const _Chip('POD approved', _deliveredColor, Color(0xFFE7F5EC)),
    PodState.checking => const _Chip('Checking', _callColor, Color(0xFFE8F0FF)),
    PodState.rejected => const _Chip('Rejected', _rejectedColor, Color(0xFFFDECEC)),
    PodState.notNeeded => const _Chip('Not needed', _muted, Color(0xFFEDEEF4)),
    _ => const _Chip('No photo', _podColor, Color(0xFFF1EAFE)),
  };
}

class _TabButton extends StatelessWidget {
  const _TabButton({
    super.key,
    required this.label,
    required this.icon,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Material(
      color: color,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: selected ? Border.all(color: _ink, width: 3) : null,
          ),
          child: Column(
            children: [
              Icon(icon, color: Colors.white, size: 24),
              const SizedBox(height: 4),
              Text(
                '$count',
                style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
              ),
              Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Chip {
  const _Chip(this.text, this.fg, this.bg);
  final String text;
  final Color fg;
  final Color bg;
}

class _Action {
  const _Action(this.label, this.icon, this.color, this.onPressed, {this.soft = false});
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;
  final bool soft;
}

class _Card extends StatelessWidget {
  const _Card({
    required this.color,
    required this.title,
    this.chip,
    this.lines = const [],
    this.address,
    this.actions = const [],
  });

  final Color color;
  final String title;
  final _Chip? chip;
  final List<String> lines;
  final String? address;
  final List<_Action> actions;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border(left: BorderSide(color: color, width: 5)),
      boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2))],
    ),
    padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: _ink),
              ),
            ),
            if (chip != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: chip!.bg, borderRadius: BorderRadius.circular(20)),
                child: Text(
                  chip!.text,
                  style: TextStyle(color: chip!.fg, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
          ],
        ),
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(l, style: TextStyle(color: l.startsWith('Rejected:') ? _rejectedColor : _muted, fontSize: 13)),
          ),
        if (address != null && address!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.place_outlined, size: 16, color: _muted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(address!, style: const TextStyle(color: _muted, fontSize: 13)),
                ),
              ],
            ),
          ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              for (final (n, a) in actions.indexed) ...[
                if (n > 0) const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: a.soft ? a.color.withValues(alpha: 0.1) : a.color,
                        foregroundColor: a.soft ? a.color : Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: a.onPressed,
                      icon: Icon(a.icon, size: 18),
                      label: Text(a.label),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28),
    child: Column(
      children: [
        Icon(icon, size: 40, color: _muted),
        const SizedBox(height: 8),
        Text(text, style: const TextStyle(color: _muted, fontSize: 15)),
      ],
    ),
  );
}
