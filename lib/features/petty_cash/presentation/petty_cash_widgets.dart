import 'package:branch_ops/core/i18n/material.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../data/petty_cash_models.dart';

/// Colour and icon of each expense category: the same on the form, the activity list and the approvals.
(Color, IconData) categoryLook(String? code) => switch (code) {
  'PETROL' => (AppColors.orange, Icons.local_gas_station_outlined),
  'REFRESHMENTS' => (AppColors.pink, Icons.local_cafe_outlined),
  'STATIONERY' => (AppColors.indigo, Icons.edit_outlined),
  'LOCAL_CONVEYANCE' => (AppColors.teal, Icons.directions_bus_outlined),
  'REPAIRS' => (AppColors.purple, Icons.build_outlined),
  'UTILITIES' => (AppColors.cyan, Icons.bolt_outlined),
  _ => (AppColors.neutral, Icons.more_horiz),
};

/// Colour and icon of each handover mode.
(Color, IconData) modeLook(String? code) => switch (code) {
  'BANK_DEPOSIT' => (AppColors.indigo, Icons.account_balance_outlined),
  'UPI' => (AppColors.purple, Icons.qr_code_2),
  _ => (AppColors.green, Icons.payments_outlined),
};

/// Status chip of a handover or expense.
Widget statusPill(CashHandover h, {bool incoming = false}) {
  final (text, color) = switch (h.status) {
    'APPROVED' when incoming => ('Received', AppColors.teal),
    'APPROVED' when h.isAuto => ('Approved (auto)', AppColors.green),
    'APPROVED' => ('Approved', AppColors.green),
    'REJECTED' => ('Rejected', AppColors.danger),
    'VOIDED' => ('Voided', AppColors.neutral),
    _ => ('Waiting', AppColors.amber),
  };
  return TintPill(text, color: color);
}

/// Colours a colleague gets, picked from their id so they stay the same everywhere.
const _people = [AppColors.indigo, AppColors.teal, AppColors.pink, AppColors.purple, AppColors.cyan, AppColors.orange];

Color personColor(String id) => _people[id.codeUnits.fold<int>(0, (s, c) => s + c) % _people.length];

String initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
}

/// One line of the activity list: gradient icon square, title, chip or detail, signed amount. Wallet-row style.
class ActivityTile extends StatelessWidget {
  const ActivityTile({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.amount,
    required this.incoming,
    this.subtitle,
    this.chip,
    this.onTap,
    this.muted = false,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final Widget? chip;
  final num amount;
  final bool incoming;
  final bool muted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            IconBadge(icon, color: color, size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
                    ),
                  if (chip != null) ...[const SizedBox(height: 4), chip!],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${incoming ? '+' : '−'}${Fmt.money(amount)}',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: muted ? AppColors.textSecondary : (incoming ? AppColors.success : color),
                decoration: muted ? TextDecoration.lineThrough : null,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Coloured card holding a big amount: red for a handover, orange for an expense.
class AmountCard extends StatelessWidget {
  const AmountCard({super.key, required this.color, required this.field, required this.caption, this.warning});

  final Color color;
  final Widget field;
  final String caption;
  final String? warning;

  @override
  Widget build(BuildContext context) => HeroCard(
    color: color,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('AMOUNT', style: TextStyle(color: Colors.white, fontSize: 11, letterSpacing: 1)),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
          child: field,
        ),
        const SizedBox(height: 8),
        Text(caption, style: const TextStyle(color: Colors.white, fontSize: 12)),
        if (warning != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              warning!,
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
      ],
    ),
  );
}

/// A pickable tile: tinted, filled with the colour's gradient once picked.
class ColourPick extends StatelessWidget {
  const ColourPick({
    super.key,
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
    this.leading,
    this.badge,
    this.vertical = false,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final Widget? leading;
  final String? badge;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Colors.white : AppColors.onTint(color);
    final lead = leading ?? (icon == null ? null : Icon(icon, size: vertical ? 22 : 18, color: fg));
    final text = Text(
      label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: vertical ? TextAlign.center : TextAlign.start,
      style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 13),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? null : AppColors.tint(color),
              gradient: selected ? AppColors.gradient(color) : null,
              borderRadius: BorderRadius.circular(14),
            ),
            child: vertical
                ? Column(mainAxisSize: MainAxisSize.min, children: [?lead, const SizedBox(height: 4), text])
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (lead != null) ...[lead, const SizedBox(width: 8)],
                      // The badge sits under the label, so a long label never breaks mid-word.
                      Flexible(
                        child: badge == null
                            ? text
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  text,
                                  const SizedBox(height: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: selected ? Colors.white : AppColors.tint(AppColors.green),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      badge!,
                                      style: const TextStyle(
                                        color: AppColors.green,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

/// Initials in a coloured circle.
class PersonDot extends StatelessWidget {
  const PersonDot(this.name, {super.key, required this.color, this.size = 22});

  final String name;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(gradient: AppColors.gradient(color), shape: BoxShape.circle),
    child: Text(
      initials(name),
      style: TextStyle(color: Colors.white, fontSize: size * 0.4, fontWeight: FontWeight.w800),
    ),
  );
}
