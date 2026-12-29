import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../duty/application/duty_controller.dart';
import '../application/attendance_controller.dart';
import '../data/attendance.dart';

/// Small button in the header: "Mark In", the hours so far, or "Out". It only opens the Attendance page, so nobody
/// marks In or Out by accident. Hidden for anyone without attendance (vendors).
class AttendanceButton extends ConsumerWidget {
  const AttendanceButton({super.key, required this.compact});

  /// Beside the wallet there is room for an icon only.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(attendanceControllerProvider);
    final me = s.me;
    if (me == null) return const SizedBox.shrink();
    // Duty ended on this phone is Out, also before the server knows.
    final offDuty = me.viaDuty && ref.watch(dutyControllerProvider.select((d) => d is OffDuty));
    final (label, color, dot) = s.open != null && !offDuty
        ? ('In · ${hoursText(s.minutes)}', AppColors.green, const Color(0xFF45D96B))
        : s.open != null || s.outAt != null
        ? ('Out', AppColors.neutral, const Color(0xFFD5D8E8))
        : (me.viaDuty ? 'Attendance' : 'Mark In', AppColors.primaryDark, const Color(0xFFFFCF33));
    void openPage() => context.push('/attendance');

    if (compact) {
      return IconButton(
        tooltip: 'Attendance: $label',
        color: Colors.white,
        onPressed: openPage,
        icon: Badge(backgroundColor: dot, smallSize: 10, child: const Icon(Icons.schedule)),
      );
    }
    return Tooltip(
      message: 'Open attendance',
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: openPage,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.schedule, size: 16, color: color),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
