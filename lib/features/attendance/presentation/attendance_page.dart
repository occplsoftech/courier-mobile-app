import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/i18n/i18n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../duty/application/duty_controller.dart';
import '../../duty/presentation/duty_card.dart';
import '../../duty/presentation/duty_disclosure_page.dart';
import '../application/attendance_controller.dart';
import '../data/attendance.dart';
import 'staff_today.dart';

/// The ring is full after a nine-hour day.
const _fullDayMinutes = 540;

Color? dayColor(DayStatus s) => switch (s) {
  DayStatus.present => AppColors.green,
  DayStatus.late => AppColors.orange,
  DayStatus.absent => AppColors.danger,
  DayStatus.weeklyOff => AppColors.neutral,
  DayStatus.none => null,
};

/// Mark In and Out, the own month, and for managers today's staff.
class AttendancePage extends ConsumerStatefulWidget {
  const AttendancePage({super.key});

  @override
  ConsumerState<AttendancePage> createState() => _AttendancePageState();
}

class _AttendancePageState extends ConsumerState<AttendancePage> {
  bool _staff = false;

  /// Bumped to read the staff list again.
  int _staffVersion = 0;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) ref.read(attendanceControllerProvider.notifier).refresh();
    });
  }

  Future<void> _refresh() async {
    setState(() => _staffVersion++);
    await ref.read(attendanceControllerProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(attendanceControllerProvider);
    final me = s.me;
    final error = s.error;
    final staff = _staff && (me?.canSeeStaff ?? false);
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Attendance')),
      body: me == null
          ? error == null
                ? const LoadingView(message: 'Loading attendance…')
                : error.statusCode == 403
                ? const EmptyView(message: 'Attendance is for company staff.', icon: Icons.lock_outline)
                : ErrorView(error: error, onRetry: _refresh)
          : HeaderBand(
              child: ResponsiveBody(
                child: RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    children: [
                      if (me.canSeeStaff) ...[
                        _Tabs(staff: staff, onChanged: (v) => setState(() => _staff = v)),
                        const SizedBox(height: 12),
                      ],
                      if (staff)
                        StaffToday(key: ValueKey((_staffVersion, istDate(s.now))), date: istDate(s.now))
                      else ...[
                        _Today(s: s, me: me),
                        const SizedBox(height: 12),
                        _Month(current: me, today: istDate(s.now)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

class _Tabs extends StatelessWidget {
  const _Tabs({required this.staff, required this.onChanged});

  final bool staff;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(5),
      child: Row(
        children: [
          for (final (value, label) in const [(false, 'Me'), (true, 'My staff')])
            Expanded(
              child: Semantics(
                selected: staff == value,
                button: true,
                child: Material(
                  color: staff == value ? AppColors.primary : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => onChanged(value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: staff == value ? Colors.white : AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _Today extends ConsumerWidget {
  const _Today({required this.s, required this.me});

  final AttendanceState s;
  final MyAttendance me;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final attendance = ref.read(attendanceControllerProvider.notifier);

    void say(String text) => ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));

    Future<void> markIn() async {
      final duty = ref.read(dutyControllerProvider.notifier);
      if (!await duty.noticeAccepted() && context.mounted) {
        if (await DutyDisclosurePage.show(context, staff: true)) await duty.acceptNotice();
      }
      final problem = await attendance.markIn();
      if (context.mounted) say(problem ?? 'You are In.');
    }

    Future<void> markOut() async {
      final sent = await attendance.markOut();
      if (context.mounted && sent) say('You are Out.');
    }

    if (me.viaDuty) {
      final offDuty = ref.watch(dutyControllerProvider.select((d) => d is OffDuty));
      return Column(
        children: [
          if (s.open case final open? when !offDuty) ...[
            _card([_now(open)]),
            const SizedBox(height: 12),
          ],
          const DutyCard(),
        ],
      );
    }
    const note = Text(
      'Your place is saved only at In and Out.',
      textAlign: TextAlign.center,
      style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
    );
    if (s.open case final open?) {
      return _card([
        _now(open),
        const SizedBox(height: 14),
        _OutButton(saving: s.marking, onPressed: markOut),
        const SizedBox(height: 10),
        note,
      ]);
    }
    final outAt = s.outAt;
    return _card([
      Text(
        outAt == null ? istTime(s.now) : hoursText(s.minutes),
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800),
      ),
      Text(
        outAt == null
            ? '${dayText(istDate(s.now), 'EEE, d MMM')} · Shift ${shiftClock(me.shiftStart)}'
                  '${me.shiftEnd == null ? '' : ' to ${shiftClock(me.shiftEnd!)}'}'
            : 'Out at ${istTime(outAt)}',
        textAlign: TextAlign.center,
        style: const TextStyle(color: AppColors.textSecondary, fontSize: 15),
      ),
      if (s.outWaiting) ...[
        const SizedBox(height: 12),
        const InfoBanner(
          icon: Icons.cloud_off_outlined,
          color: AppColors.orange,
          text: 'No internet. Your Out is saved with its time and will be sent when the internet is back.',
        ),
      ],
      const SizedBox(height: 24),
      Center(
        child: _InButton(label: outAt == null ? 'Mark In' : 'Mark In again', saving: s.marking, onPressed: markIn),
      ),
      const SizedBox(height: 24),
      note,
    ]);
  }

  Widget _card(List<Widget> children) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );

  Widget _now(OpenIn open) {
    final day = me.dayOf(open);
    return Row(
      children: [
        SizedBox.square(
          dimension: 112,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeSemantics(
                child: CircularProgressIndicator(
                  value: (s.minutes / _fullDayMinutes).clamp(0, 1),
                  strokeWidth: 11,
                  strokeAlign: BorderSide.strokeAlignInside,
                  color: const Color(0xFF12913F),
                  backgroundColor: AppColors.border,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(hoursText(s.minutes), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TintPill(me.viaDuty ? 'On duty' : 'You are In', color: AppColors.green),
              const SizedBox(height: 6),
              Text(
                'In ${istTime(day?.inAt ?? open.at)}',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              if (day != null && day.lateMinutes > 0)
                Text(
                  '${hoursText(day.lateMinutes)} late',
                  style: const TextStyle(color: AppColors.orange, fontSize: 15, fontWeight: FontWeight.w600),
                ),
              if (open.place case final place?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    place,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.textSecondary, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InButton extends StatelessWidget {
  const _InButton({required this.label, required this.saving, required this.onPressed});

  final String label;
  final bool saving;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    child: Container(
      width: 164,
      height: 164,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: AppColors.tint(AppColors.green), shape: BoxShape.circle),
      child: Material(
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(gradient: LinearGradient(colors: [Color(0xFF15803D), Color(0xFF0D7030)])),
          child: InkWell(
            onTap: saving ? null : onPressed,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (saving)
                    const SizedBox.square(dimension: 36, child: CircularProgressIndicator(color: Colors.white))
                  else
                    const Icon(Icons.touch_app, size: 46, color: Colors.white),
                  const SizedBox(height: 6),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      saving ? 'Saving…' : label,
                      style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Orange with dark text: white would be hard to read on it.
class _OutButton extends StatelessWidget {
  const _OutButton({required this.saving, required this.onPressed});

  final bool saving;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: const LinearGradient(colors: [Color(0xFFFFA63D), Color(0xFFFF7A2E)]),
      borderRadius: BorderRadius.circular(16),
    ),
    child: FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Colors.transparent,
        disabledBackgroundColor: Colors.transparent,
        shadowColor: Colors.transparent,
        foregroundColor: AppColors.textPrimary,
        disabledForegroundColor: AppColors.textPrimary,
        minimumSize: const Size.fromHeight(54),
      ),
      onPressed: saving ? null : onPressed,
      icon: const Icon(Icons.logout),
      label: Text(saving ? 'Saving…' : 'Mark Out'),
    ),
  );
}

class _Month extends ConsumerStatefulWidget {
  const _Month({required this.current, required this.today});

  final MyAttendance current;
  final String today;

  @override
  ConsumerState<_Month> createState() => _MonthState();
}

class _MonthState extends ConsumerState<_Month> {
  /// An earlier month being looked at; null is the current one, which follows In and Out.
  String? _earlier;
  String? _picked;

  void _go(int months) => setState(() {
    final next = addMonths(_earlier ?? widget.current.month, months);
    _earlier = next.compareTo(widget.current.month) >= 0 ? null : next;
    _picked = null;
  });

  static String _label(AttendanceDay d) => switch (d.status) {
    DayStatus.present => 'Present',
    DayStatus.late => 'Present, ${hoursText(d.lateMinutes)} late',
    DayStatus.absent => 'Absent',
    DayStatus.weeklyOff => 'Weekly off',
    DayStatus.none => 'No attendance',
  };

  @override
  Widget build(BuildContext context) {
    final earlier = _earlier;
    final month = earlier == null ? AsyncData(widget.current) : ref.watch(attendanceMonthProvider(earlier));
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                IconButton(tooltip: 'Earlier month', onPressed: () => _go(-1), icon: const Icon(Icons.chevron_left)),
                Expanded(
                  child: Text(
                    dayText(earlier ?? widget.current.month, 'MMMM yyyy'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton(
                  tooltip: 'Later month',
                  onPressed: earlier == null ? null : () => _go(1),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            switch (month) {
              AsyncData(value: final m?) => _days(m),
              AsyncData() => const EmptyView(message: 'No attendance for this month.'),
              AsyncError(:final error) => ErrorView(
                error: error,
                onRetry: () => ref.invalidate(attendanceMonthProvider(earlier!)),
              ),
              _ => const Padding(padding: EdgeInsets.all(48), child: LoadingView()),
            },
          ],
        ),
      ),
    );
  }

  Widget _days(MyAttendance m) {
    final blanks = m.days.isEmpty ? 0 : DateTime.parse(m.days.first.date).weekday - 1;
    final picked = _picked == null ? null : m.day(_picked!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final w in const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'])
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(w, style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        GridView(
          shrinkWrap: true,
          primary: false,
          padding: EdgeInsets.zero,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisExtent: 42,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
          ),
          children: [for (var i = 0; i < blanks; i++) const SizedBox.shrink(), for (final d in m.days) _cell(d)],
        ),
        if (picked != null) _detail(picked),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            TintPill('${m.present} Present', color: AppColors.green),
            TintPill('${m.late} Late', color: AppColors.orange),
            TintPill('${m.absent} Absent', color: AppColors.danger),
            const TintPill('Weekly off', color: AppColors.neutral),
            TintPill('${hoursText(m.workedMinutes)} worked', color: AppColors.indigo),
            if (m.early > 0) TintPill('${m.early} Left early', color: AppColors.orange),
            if (m.overtimeMinutes > 0) TintPill('${hoursText(m.overtimeMinutes)} overtime', color: AppColors.indigo),
          ],
        ),
      ],
    );
  }

  Widget _cell(AttendanceDay d) {
    final color = dayColor(d.status);
    final on = _picked == d.date;
    final border = on
        ? Border.all(color: AppColors.primary, width: 2.5)
        : d.date == widget.today
        ? Border.all(color: color ?? AppColors.textSecondary, width: 1.5)
        : null;
    final number = DateTime.parse(d.date).day;
    return Semantics(
      key: ValueKey('day-$number'),
      label: tr('${dayText(d.date, 'd MMMM')}: ${_label(d)}'),
      button: color != null,
      excludeSemantics: true,
      onTap: color == null ? null : () => setState(() => _picked = on ? null : d.date),
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          decoration: BoxDecoration(
            color: color == null ? null : AppColors.tint(color),
            borderRadius: BorderRadius.circular(12),
            border: border,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: color == null ? null : () => setState(() => _picked = on ? null : d.date),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$number',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: color == null ? AppColors.textSecondary : AppColors.onTint(color),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _detail(AttendanceDay d) => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: AppColors.field, borderRadius: BorderRadius.circular(14)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${dayText(d.date, 'EEE, d MMM')} · ${_label(d)}',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        for (final x in d.marks)
          if (x.inAt case final inAt?) ...[
            const SizedBox(height: 6),
            Text(
              '${istTime(inAt)} – ${x.notMarkedOut
                  ? 'Not marked out'
                  : x.outAt == null
                  ? 'now'
                  : istTime(x.outAt!)}',
              style: const TextStyle(fontSize: 15),
            ),
            if (x.inPlace case final place?)
              Text(place, style: const TextStyle(color: AppColors.textSecondary, fontSize: 13)),
          ],
        if (d.workedMinutes case final w?)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('${hoursText(w)} worked', style: const TextStyle(fontSize: 15)),
          ),
        if (d.earlyMinutes > 0)
          Text(
            'Left ${hoursText(d.earlyMinutes)} early',
            style: const TextStyle(fontSize: 15, color: AppColors.orange),
          ),
        if (d.overtimeMinutes > 0)
          Text('${hoursText(d.overtimeMinutes)} overtime', style: const TextStyle(fontSize: 15)),
      ],
    ),
  );
}
