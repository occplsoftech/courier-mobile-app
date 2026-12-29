import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../data/attendance.dart';
import 'attendance_page.dart' show dayColor;

/// Today's staff of the manager's own place: counts, then the people, those not In first.
class StaffToday extends ConsumerStatefulWidget {
  const StaffToday({super.key, required this.date});

  final String date;

  @override
  ConsumerState<StaffToday> createState() => _StaffTodayState();
}

class _StaffTodayState extends ConsumerState<StaffToday> {
  StaffPage? _last;

  /// By user: someone who marks In between two pages would otherwise be listed twice.
  final _rows = <String, StaffRow>{};
  int _next = 0;
  bool _loading = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _more();
  }

  Future<void> _more() async {
    if (_loading) return;
    _loading = true;
    _error = null;
    if (_last != null) setState(() {});
    try {
      final page = await ref.read(attendanceRepositoryProvider).staff(widget.date, _next);
      _last = page;
      _next++;
      for (final r in page.rows) {
        _rows[r.userId] = r;
      }
    } catch (e) {
      _error = e;
    }
    _loading = false;
    if (mounted) setState(() {});
  }

  static (String, Color) _tag(StaffRow r) => switch (r.status) {
    DayStatus.late => ('${hoursText(r.lateMinutes)} late', AppColors.orange),
    DayStatus.present => (r.outAt == null ? 'In' : 'Out', AppColors.green),
    DayStatus.weeklyOff => ('Off', AppColors.neutral),
    DayStatus.absent || DayStatus.none => ('Not In', AppColors.danger),
  };

  static String _line(StaffRow r) => [
    if (r.inAt case final at?) 'In ${istTime(at)}' else r.status == DayStatus.weeklyOff ? 'Weekly off' : 'Not In yet',
    if (r.outAt case final at?) 'Out ${istTime(at)}',
  ].join(' · ');

  @override
  Widget build(BuildContext context) {
    final last = _last;
    if (last == null) {
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: _error == null
              ? const LoadingView(message: 'Loading your staff…')
              : ErrorView(error: _error!, onRetry: () => setState(_more)),
        ),
      );
    }
    return Column(
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                CountCircle(value: last.present, label: 'Present', color: AppColors.green),
                CountCircle(value: last.late, label: 'Late', color: AppColors.orange),
                CountCircle(value: last.notIn, label: 'Not In yet', color: AppColors.danger),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Column(
              children: [
                if (_rows.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No staff at your branch.')),
                for (final (i, r) in _rows.values.indexed) ...[if (i > 0) const Divider(height: 1), _person(r)],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: ErrorView(error: _error!, onRetry: _more),
                  )
                else if (last.hasNext)
                  TextButton(onPressed: _loading ? null : _more, child: Text(_loading ? 'Loading…' : 'Show more')),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _person(StaffRow r) {
    final (tag, color) = _tag(r);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: AppColors.tint(dayColor(r.status) ?? AppColors.danger),
            child: Text(
              r.name.characters.first.toUpperCase(),
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                Text(_line(r), style: const TextStyle(color: AppColors.textSecondary, fontSize: 14)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: TintPill(tag, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
