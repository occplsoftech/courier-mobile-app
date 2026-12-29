import 'package:branch_ops/core/i18n/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';

/// Shown before location is asked for: what is shared, with whom and when. For a delivery person
/// before Start duty; for other staff ([staff]) before their first In on this phone.
/// Pops `true` on Continue, `false` on Not now.
class DutyDisclosurePage extends StatelessWidget {
  const DutyDisclosurePage({super.key, this.staff = false});

  final bool staff;

  static Future<bool> show(BuildContext context, {bool staff = false}) async =>
      await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => DutyDisclosurePage(staff: staff))) ??
      false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(staff ? 'Mark In' : 'Start duty')),
    body: ResponsiveBody(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: staff
            ? const [
                Icon(Icons.my_location, size: 48, color: AppColors.primary),
                SizedBox(height: 16),
                Text('Location sharing while In', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                SizedBox(height: 16),
                _Point(
                  Icons.store_outlined,
                  'From In to Out your location is shared with your branch and company managers, so they can '
                  'see where staff are working. Never after Out.',
                ),
                _Point(
                  Icons.notifications_active_outlined,
                  'While you are In a notification shows that your location is being shared, even when the app '
                  'is in the background.',
                ),
                _Point(Icons.stop_circle_outlined, 'Mark Out stops location sharing at once.'),
                _Point(
                  Icons.lock_outline,
                  'The next screens ask for location "While using the app" and to show notifications. '
                  'Not now marks you In without sharing.',
                ),
              ]
            : const [
                Icon(Icons.my_location, size: 48, color: AppColors.primary),
                SizedBox(height: 16),
                Text('Location sharing on duty', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                SizedBox(height: 16),
                _Point(
                  Icons.store_outlined,
                  'Your location is shared with your branch only while you are on duty, so they can see where '
                  'deliveries are.',
                ),
                _Point(
                  Icons.notifications_active_outlined,
                  'While you are on duty a notification shows that your location is being shared, even when the app '
                  'is in the background.',
                ),
                _Point(Icons.stop_circle_outlined, 'End duty stops location sharing at once.'),
                _Point(
                  Icons.lock_outline,
                  'The next screens ask for location "While using the app" and to show notifications.',
                ),
              ],
      ),
    ),
    bottomNavigationBar: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Not now')),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Continue')),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Point extends StatelessWidget {
  const _Point(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.textSecondary),
        const SizedBox(width: 12),
        Expanded(child: Text(text, style: const TextStyle(height: 1.35))),
      ],
    ),
  );
}
