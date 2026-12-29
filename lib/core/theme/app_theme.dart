import 'package:branch_ops/core/i18n/material.dart';

/// Crimson brand with one bright colour per job. The named colours are dark enough for text on white and on
/// their own [tint]; the bright version of each is its [gradient], used behind icons and large buttons.
class AppColors {
  const AppColors._();

  static const primary = Color(0xFFD61F45);
  static const primaryDark = Color(0xFFB3123A);
  static const primaryLight = Color(0xFFFFF1F4);
  static const surface = Colors.white;
  static const background = Color(0xFFF6F6FC);
  static const textPrimary = Color(0xFF1E2140);
  static const textSecondary = Color(0xFF5D6285);
  static const border = Color(0xFFE2E4F0);

  /// Input and inset fill, so fields read as wells.
  static const field = Color(0xFFF1F2F8);
  static const shadow = Color(0x1A1E2140);

  static const success = green;
  static const warning = orange;

  /// Problems only. Never a normal button or a job colour.
  static const danger = Color(0xFFB91C1C);
  static const info = indigo;
  static const neutral = Color(0xFF5D6285);

  // One colour per job: booking [primary], receiving [teal], manifests [purple], dispatch [indigo],
  // delivery runs [orange], proof of delivery [green], money to collect [amber].
  static const indigo = Color(0xFF1849C6);
  static const purple = Color(0xFF6D28D9);
  static const teal = Color(0xFF0A6D67);
  static const orange = Color(0xFFB43D05);
  static const amber = Color(0xFF704300);
  static const cyan = Color(0xFF075985);
  static const pink = Color(0xFFBE185D);
  static const green = Color(0xFF0D7030);

  static final _bright = <Color, (Color, Color)>{
    primary: (const Color(0xFFF0335E), const Color(0xFFC2123F)),
    primaryDark: (const Color(0xFFF0335E), const Color(0xFFC2123F)),
    indigo: (const Color(0xFF38A8FF), const Color(0xFF1D5BF0)),
    purple: (const Color(0xFFB06BFF), const Color(0xFF6D28D9)),
    teal: (const Color(0xFF1FD6C1), const Color(0xFF0A8F86)),
    orange: (const Color(0xFFFFA63D), const Color(0xFFF0560B)),
    amber: (const Color(0xFFFFCF33), const Color(0xFFF59E0B)),
    cyan: (const Color(0xFF3CCBF4), const Color(0xFF0284C7)),
    pink: (const Color(0xFFFF7AC3), const Color(0xFFDB2777)),
    green: (const Color(0xFF45D96B), const Color(0xFF12913F)),
  };

  static final _tints = <Color, Color>{
    primary: const Color(0xFFFFE3EA),
    primaryDark: const Color(0xFFFFE3EA),
    indigo: const Color(0xFFE0EEFF),
    purple: const Color(0xFFF0E5FF),
    teal: const Color(0xFFD5F7F2),
    orange: const Color(0xFFFFEBD6),
    amber: const Color(0xFFFFF1C9),
    cyan: const Color(0xFFDDF4FE),
    pink: const Color(0xFFFFE4F3),
    green: const Color(0xFFDDF8E4),
    danger: const Color(0xFFFEE4E2),
    neutral: const Color(0xFFE9EAF3),
  };

  /// The bright gradient of a named colour, for icon tiles.
  static LinearGradient gradient(Color color) {
    final (from, to) = _bright[color] ?? (Color.lerp(color, Colors.white, 0.25)!, color);
    return LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [from, to]);
  }

  /// Icon colour that shows on [gradient]: white, except on amber.
  static Color onGradient(Color color) => color == amber ? textPrimary : Colors.white;

  /// The pale version of a named colour; the colour itself is readable on it.
  static Color tint(Color color) => _tints[color] ?? Color.alphaBlend(color.withValues(alpha: 0.12), surface);

  /// Text on a [tint]. The brand crimson needs its darker shade there.
  static Color onTint(Color color) => color == primary ? primaryDark : color;

  static const focusRing = indigo;
  static const scrim = Color(0x73141428); // rgb(20 20 40 / 45%)
}

/// Rounded box around a field, with the floating label inside it. A plain [OutlineInputBorder] puts the label on the
/// top edge, where it runs into whatever is above the field.
class FieldBorder extends OutlineInputBorder {
  const FieldBorder({
    super.borderSide = BorderSide.none,
    super.borderRadius = const BorderRadius.all(Radius.circular(16)),
  });

  @override
  bool get isOutline => false;

  @override
  FieldBorder copyWith({BorderSide? borderSide, BorderRadius? borderRadius, double? gapPadding}) =>
      FieldBorder(borderSide: borderSide ?? this.borderSide, borderRadius: borderRadius ?? this.borderRadius);

  @override
  FieldBorder scale(double t) => FieldBorder(borderSide: borderSide.scale(t), borderRadius: borderRadius * t);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is FieldBorder ? _between(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is FieldBorder ? _between(this, b, t) : super.lerpTo(b, t);

  static FieldBorder _between(FieldBorder a, FieldBorder b, double t) => FieldBorder(
    borderSide: BorderSide.lerp(a.borderSide, b.borderSide, t),
    borderRadius: BorderRadius.lerp(a.borderRadius, b.borderRadius, t)!,
  );

  /// The label is inside the box, so the line has no gap for it.
  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) => super.paint(canvas, rect, textDirection: textDirection);
}

class AppTheme {
  const AppTheme._();

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      primary: AppColors.primary,
      secondary: AppColors.info,
      surface: AppColors.surface,
      error: AppColors.danger,
    );
    final base = ThemeData(useMaterial3: true, colorScheme: scheme);
    return base.copyWith(
      scaffoldBackgroundColor: AppColors.background,
      textTheme: base.textTheme.apply(bodyColor: AppColors.textPrimary, displayColor: AppColors.textPrimary),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: base.textTheme.titleLarge?.copyWith(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.w800,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 3,
        shadowColor: AppColors.shadow,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.field,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        labelStyle: const TextStyle(color: AppColors.textSecondary),
        floatingLabelStyle: const TextStyle(color: AppColors.indigo, fontWeight: FontWeight.w600),
        prefixIconColor: AppColors.indigo,
        border: const FieldBorder(),
        enabledBorder: const FieldBorder(),
        focusedBorder: const FieldBorder(borderSide: BorderSide(color: AppColors.indigo, width: 1.6)),
        errorBorder: const FieldBorder(borderSide: BorderSide(color: AppColors.danger)),
        focusedErrorBorder: const FieldBorder(borderSide: BorderSide(color: AppColors.danger, width: 1.6)),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titleTextStyle: base.textTheme.titleLarge?.copyWith(
          color: AppColors.textPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w800,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? AppColors.green : const Color(0xFF7C8099),
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.border, space: 1, thickness: 1),
      chipTheme: base.chipTheme.copyWith(
        side: BorderSide.none,
        backgroundColor: AppColors.surface,
        selectedColor: const Color(0xFFFFE3EA),
        checkmarkColor: AppColors.primaryDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: AppColors.field,
          selectedBackgroundColor: AppColors.primary,
          selectedForegroundColor: Colors.white,
          side: BorderSide.none,
          minimumSize: const Size.fromHeight(46),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          // Secondary buttons are soft blue, so the crimson one is the main step.
          backgroundColor: const Color(0xFFE0EEFF),
          foregroundColor: AppColors.indigo,
          side: BorderSide.none,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: base.textTheme.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: AppColors.indigo)),
      tabBarTheme: const TabBarThemeData(
        labelColor: Colors.white,
        unselectedLabelColor: Color(0xE6FFFFFF),
        indicatorColor: Colors.white,
        dividerColor: Colors.transparent,
        labelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      listTileTheme: const ListTileThemeData(iconColor: AppColors.textSecondary),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          // A disabled button often says what is missing, so it stays readable.
          disabledBackgroundColor: const Color(0xFFDDE0EA),
          disabledForegroundColor: const Color(0xFF4A4F70),
          minimumSize: const Size.fromHeight(54),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          // From the theme's text style so the button keeps the app font family.
          textStyle: base.textTheme.labelLarge?.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surface,
        indicatorColor: AppColors.primary.withValues(alpha: 0.14),
        elevation: 8,
        shadowColor: AppColors.shadow,
        surfaceTintColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(color: s.contains(WidgetState.selected) ? AppColors.primary : AppColors.textSecondary),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(
            fontSize: 12,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? AppColors.primary : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }
}
