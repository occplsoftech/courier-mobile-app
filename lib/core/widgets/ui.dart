import 'package:branch_ops/core/i18n/material.dart';

import '../theme/app_theme.dart';

/// Rounded square in the job's bright colour holding an icon: the app's section and row marker.
class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {super.key, this.color = AppColors.primary, this.size = 36});

  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(gradient: AppColors.gradient(color), borderRadius: BorderRadius.circular(size * 0.32)),
    child: Icon(icon, color: AppColors.onGradient(color), size: size * 0.55),
  );
}

/// Section heading used above groups of fields: coloured icon badge plus title.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.title, {super.key, this.icon, this.color = AppColors.primary, this.trailing});

  final String title;
  final IconData? icon;
  final Color color;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (icon != null) ...[IconBadge(icon!, color: color, size: 32), const SizedBox(width: 10)],
      Expanded(
        child: Text(
          title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textPrimary),
        ),
      ),
      ?trailing,
    ],
  );
}

/// A white card with a [SectionTitle] header.
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.children,
    this.title,
    this.icon,
    this.color = AppColors.primary,
    this.trailing,
    this.padding = const EdgeInsets.all(16),
  });

  final String? title;
  final IconData? icon;
  final Color color;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Card(
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null) ...[
              SectionTitle(title!, icon: icon, color: color, trailing: trailing),
              const SizedBox(height: 18),
            ],
            ...children,
          ],
        ),
      ),
    ),
  );
}

/// Label on the left, value on the right. Hidden when there is no value.
class InfoRow extends StatelessWidget {
  const InfoRow(this.label, this.value, {super.key, this.bold = false});

  final String label;
  final String? value;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final v = value;
    if (v == null || v.isEmpty || v == '–') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(label, style: const TextStyle(color: AppColors.textSecondary)),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 6,
            child: Text(
              v,
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: bold ? FontWeight.w700 : FontWeight.w600, fontSize: bold ? 16 : 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// Origin to destination with a dotted connector.
class RouteStrip extends StatelessWidget {
  const RouteStrip({super.key, required this.from, required this.to, this.fromSub, this.toSub, this.onDark = false});

  final String from;
  final String to;
  final String? fromSub;
  final String? toSub;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark ? Colors.white : AppColors.textPrimary;
    final sub = onDark ? Colors.white : AppColors.textSecondary;
    Widget end(String title, String? subtitle, CrossAxisAlignment align) => Expanded(
      child: Column(
        crossAxisAlignment: align,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: align == CrossAxisAlignment.end ? TextAlign.right : TextAlign.left,
            style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 15),
          ),
          if (subtitle != null && subtitle.isNotEmpty)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: sub, fontSize: 12),
            ),
        ],
      ),
    );
    return Row(
      children: [
        end(from, fromSub, CrossAxisAlignment.start),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Icon(Icons.trip_origin, size: 14, color: sub),
              for (var i = 0; i < 5; i++)
                Container(width: 4, height: 2, margin: const EdgeInsets.symmetric(horizontal: 2), color: sub),
              Icon(Icons.location_on, size: 18, color: onDark ? Colors.white : AppColors.danger),
            ],
          ),
        ),
        end(to, toSub, CrossAxisAlignment.end),
      ],
    );
  }
}

/// Small figure with a caption, laid out in a row of equal tiles.
class MetricTile extends StatelessWidget {
  const MetricTile({super.key, required this.value, required this.label, this.icon, this.color = AppColors.primary});

  final String value;
  final String label;
  final IconData? icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
    decoration: BoxDecoration(color: AppColors.tint(color), borderRadius: BorderRadius.circular(16)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon != null) ...[Icon(icon, size: 18, color: AppColors.onTint(color)), const SizedBox(height: 6)],
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.onTint(color)),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    ),
  );
}

/// Coloured card at the top of detail screens, in the record's own colour so it stands out from the crimson header.
class HeroCard extends StatelessWidget {
  const HeroCard({super.key, required this.child, this.color = AppColors.indigo});

  final Widget child;

  /// One of the named [AppColors]: all are dark enough for white text.
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color.lerp(color, Colors.white, 0.12)!, color],
      ),
      borderRadius: BorderRadius.circular(20),
      boxShadow: const [BoxShadow(color: AppColors.shadow, blurRadius: 14, offset: Offset(0, 5))],
    ),
    child: child,
  );
}

/// The crimson of every header. It runs left to right only, so the app bar, the section bar and [HeaderBand]
/// under them join without a seam.
const brandGradient = LinearGradient(colors: [Color(0xFFE8274F), AppColors.primaryDark]);

/// Paints [brandGradient] behind an AppBar (`flexibleSpace`).
class AppBarGradient extends StatelessWidget {
  const AppBarGradient({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox.expand(
    child: DecoratedBox(decoration: BoxDecoration(gradient: brandGradient)),
  );
}

/// Carries the header's crimson a little way under the app bar, so the first card of [child] overlaps it. The
/// band scrolls away with the list.
class HeaderBand extends StatefulWidget {
  const HeaderBand({super.key, required this.child, this.height = 44, this.fixed = false});

  final Widget child;
  final double height;

  /// For a page whose first card stays in place while a list scrolls under it.
  final bool fixed;

  @override
  State<HeaderBand> createState() => _HeaderBandState();
}

class _HeaderBandState extends State<HeaderBand> {
  final _offset = ValueNotifier<double>(0);

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  bool _moved(ScrollMetrics m, int depth) {
    if (!widget.fixed && depth == 0 && m.axis == Axis.vertical) _offset.value = m.pixels.clamp(0, widget.height);
    return false;
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: widget.height,
        child: ClipRect(
          child: ValueListenableBuilder<double>(
            valueListenable: _offset,
            builder: (_, y, band) => Transform.translate(offset: Offset(0, -y), child: band),
            child: const AppBarGradient(),
          ),
        ),
      ),
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (n) => _moved(n.metrics, n.depth),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) => _moved(n.metrics, n.depth),
          child: widget.child,
        ),
      ),
    ],
  );
}

/// App bar title in two lines: the record number above what the screen is about.
class TwoLineTitle extends StatelessWidget {
  const TwoLineTitle({super.key, required this.title, this.above});

  final String title;
  final String? above;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      if (above != null)
        Text(
          above!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.2, fontWeight: FontWeight.w500),
        ),
      Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 20, height: 1.2, fontWeight: FontWeight.w800),
      ),
    ],
  );
}

/// Small rounded label in a job's pale colour.
class TintPill extends StatelessWidget {
  const TintPill(this.text, {super.key, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: AppColors.tint(color), borderRadius: BorderRadius.circular(20)),
    child: Text(
      text,
      style: TextStyle(color: AppColors.onTint(color), fontSize: 12, fontWeight: FontWeight.w700),
    ),
  );
}

/// Large button for a screen's main job, in the job's colour. The gradients are the dark ones: white text on the
/// bright icon gradients would be hard to read.
class JobButton extends StatelessWidget {
  const JobButton({super.key, required this.label, required this.icon, required this.onPressed, required this.colors});

  const JobButton.deliver({super.key, required this.label, required this.icon, required this.onPressed})
    : colors = const [Color(0xFF15803D), Color(0xFF0D7030)];

  const JobButton.scan({super.key, required this.label, required this.icon, required this.onPressed})
    : colors = const [Color(0xFF0B7D75), Color(0xFF0A6D67)];

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: onPressed == null ? null : LinearGradient(colors: colors),
      borderRadius: BorderRadius.circular(16),
    ),
    child: FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Colors.transparent,
        shadowColor: Colors.transparent,
        foregroundColor: Colors.white,
      ),
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(label),
    ),
  );
}

/// Amber strip for money the rider must take: the one thing on a delivery that must not be missed.
class CollectStrip extends StatelessWidget {
  const CollectStrip(this.label, {super.key, this.radius = const BorderRadius.all(Radius.circular(20))});

  /// As made by `collectLabel`.
  final String label;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(gradient: AppColors.gradient(AppColors.amber), borderRadius: radius),
    child: Row(
      children: [
        const Icon(Icons.payments_outlined, color: AppColors.textPrimary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w800),
          ),
        ),
      ],
    ),
  );
}

/// List card with a bright icon tile: used for sheets, runs and other records so each list has its own colour.
class AccentCard extends StatelessWidget {
  const AccentCard({
    super.key,
    required this.color,
    required this.icon,
    required this.title,
    required this.children,
    this.trailing,
    this.onTap,
  });

  final Color color;
  final IconData icon;
  final String title;
  final Widget? trailing;
  final List<Widget> children;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconBadge(icon, color: color, size: 44),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                      ),
                      ?trailing,
                    ],
                  ),
                  const SizedBox(height: 4),
                  ...children,
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Decoration for the "scan or type AWB" box: tinted, with a gradient camera button.
InputDecoration scanDecoration(String hint, {required VoidCallback? onScan, bool busy = false}) => InputDecoration(
  hintText: hint,
  filled: true,
  fillColor: AppColors.surface,
  prefixIcon: const Icon(Icons.qr_code_scanner, color: AppColors.teal),
  enabledBorder: FieldBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide(color: AppColors.teal.withValues(alpha: 0.45), width: 1.2),
  ),
  suffixIcon: Padding(
    padding: const EdgeInsets.all(6),
    child: busy
        ? const Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator(strokeWidth: 2))
        : DecoratedBox(
            decoration: BoxDecoration(
              gradient: AppColors.gradient(AppColors.teal),
              borderRadius: BorderRadius.circular(12),
            ),
            child: IconButton(
              tooltip: 'Scan',
              icon: const Icon(Icons.camera_alt_outlined, color: Colors.white),
              onPressed: onScan,
            ),
          ),
  ),
);

/// Selectable record row (loading, receiving, DRS): tints and shows a check when picked.
class PickTile extends StatelessWidget {
  const PickTile({
    super.key,
    required this.selected,
    required this.onChanged,
    required this.title,
    this.badge,
    this.lines = const [],
    this.color = AppColors.success,
    this.icon,
    this.iconColor,
  });

  final bool selected;
  final ValueChanged<bool> onChanged;
  final String title;
  final Widget? badge;
  final List<Widget> lines;
  final Color color;

  /// Shown on the left, with the check circle on the right.
  final IconData? icon;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final circle = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? color : Colors.transparent,
        border: Border.all(color: selected ? color : const Color(0xFF8489A8), width: 2),
      ),
      child: selected ? const Icon(Icons.check, size: 16, color: Colors.white) : null,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: selected ? AppColors.tint(color) : AppColors.surface,
        elevation: selected ? 0 : 2,
        shadowColor: AppColors.shadow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: selected ? color : Colors.transparent, width: 1.5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onChanged(!selected),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                if (icon == null) circle else IconBadge(icon!, color: iconColor ?? color, size: 42),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                          ),
                          ?badge,
                        ],
                      ),
                      if (lines.isNotEmpty) const SizedBox(height: 4),
                      ...lines,
                    ],
                  ),
                ),
                if (icon != null) ...[const SizedBox(width: 12), circle],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Coloured figure for sticky totals bars.
class TotalChip extends StatelessWidget {
  const TotalChip({super.key, required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(color: AppColors.tint(color), borderRadius: BorderRadius.circular(16)),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.onTint(color)),
          ),
          Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
        ],
      ),
    ),
  );
}

/// Tinted one-line notice with an icon.
class InfoBanner extends StatelessWidget {
  const InfoBanner({super.key, required this.icon, required this.text, this.color = AppColors.info});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: AppColors.tint(color), borderRadius: BorderRadius.circular(16)),
    child: Row(
      children: [
        Icon(icon, color: AppColors.onTint(color), size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: AppColors.onTint(color), fontWeight: FontWeight.w600, fontSize: 14),
          ),
        ),
      ],
    ),
  );
}

/// One job in a [JobGrid]: a large bright icon with a dark label.
class QuickActionTile extends StatelessWidget {
  const QuickActionTile({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.color = AppColors.primary,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(18),
    onTap: onTap,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconBadge(icon, color: color, size: 60),
        const SizedBox(height: 8),
        Flexible(
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}

/// White card holding the jobs a person may do, three across on a phone.
class JobGrid extends StatelessWidget {
  const JobGrid({super.key, required this.children});

  final List<QuickActionTile> children;

  @override
  Widget build(BuildContext context) {
    final text = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        child: LayoutBuilder(
          builder: (context, c) => GridView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: gridColumns(c.maxWidth, count: children.length, minTileWidth: 130, min: 3),
              mainAxisExtent: 76 + 34 * text,
            ),
            children: children,
          ),
        ),
      ),
    );
  }
}

/// A count in a pale circle with its label below; five fit across a phone. A null [value] shows a dash (the figure
/// could not be loaded).
class CountCircle extends StatelessWidget {
  const CountCircle({super.key, required this.value, required this.label, required this.color, this.onTap});

  final int? value;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          children: [
            Container(
              width: 46,
              height: 46,
              padding: const EdgeInsets.all(6),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: AppColors.tint(color), shape: BoxShape.circle),
              child: FittedBox(
                child: Text(
                  value?.toString() ?? '–',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.onTint(color)),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label, maxLines: 1, style: const TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Pale card for work that is waiting: what there is and what to do about it.
class NextStepCard extends StatelessWidget {
  const NextStepCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: Color.lerp(AppColors.tint(color), AppColors.surface, 0.3),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              IconBadge(icon, color: color, size: 46),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                    Text(subtitle, style: const TextStyle(color: AppColors.textSecondary)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.textPrimary),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Heading between groups of cards.
class GroupHeading extends StatelessWidget {
  const GroupHeading(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Widest a page's content grows on a tablet or landscape screen; wider screens centre it.
const contentMaxWidth = 900.0;

/// Page body that keeps phone layouts as they are and, on wider screens, centres the
/// content at [contentMaxWidth] so forms and lists do not stretch edge to edge.
class ResponsiveBody extends StatelessWidget {
  const ResponsiveBody({super.key, required this.child, this.maxWidth = contentMaxWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      if (!c.hasBoundedWidth || c.maxWidth <= maxWidth) return child;
      return Align(
        alignment: Alignment.topCenter,
        child: SizedBox(width: maxWidth, height: c.hasBoundedHeight ? c.maxHeight : null, child: child),
      );
    },
  );
}

/// Lifts a tab's own button clear of the round Scan button in the middle of the bottom bar.
class AboveScanButton extends StatelessWidget {
  const AboveScanButton({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 26), child: child);
}

/// Holds a screen's main button at the bottom (`bottomNavigationBar`), within the content width.
class BottomAction extends StatelessWidget {
  const BottomAction({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: contentMaxWidth),
        child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: child),
      ),
    ),
  );
}

/// Spinner that replaces a button's icon while its work runs.
class ButtonSpinner extends StatelessWidget {
  const ButtonSpinner({super.key});

  @override
  Widget build(BuildContext context) =>
      const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white));
}

/// Width available to a page's content: the screen, capped at [contentMaxWidth], less
/// the usual 16 px page padding each side.
double pageContentWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width < contentMaxWidth ? MediaQuery.sizeOf(context).width : contentMaxWidth) - 32;

/// Columns for a grid of tiles: as many [minTileWidth]-wide tiles as fit, between
/// [min] and [max], and never more than there are tiles so a short row fills the width.
int gridColumns(double width, {required int count, double minTileWidth = 150, int min = 2, int max = 6}) {
  final fit = (width / minTileWidth).floor().clamp(min, max);
  return count > 0 && count < fit ? (count < min ? min : count) : fit;
}
