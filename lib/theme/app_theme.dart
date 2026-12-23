import 'package:material_ui/material_ui.dart';

/// The desktop's tokens (dental-desktop/src/index.css, as drawn in the approved phone mockup), converted
/// from oklch to sRGB.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.background,
    required this.foreground,
    required this.card,
    required this.primary,
    required this.muted,
    required this.mutedForeground,
    required this.destructive,
    required this.border,
    required this.paid,
    required this.warnForeground,
    required this.warnBackground,
    required this.errorForeground,
    required this.fieldBorder,
    required this.userBubble,
  });

  static const brandStart = Color(0xFF009689);
  static const brandEnd = Color(0xFF0069A8);
  static const onBrand = Color(0xFFFAFAFA);

  /// The button that cancels an appointment, under [onBrand] text in both themes.
  static const danger = Color(0xFFC10007);
  static const ring = Color(0xFF08A2AF);
  static const amber = Color(0xFFFE9A00);
  static const emerald = Color(0xFF00BC7D);

  /// The scanner is a camera view: dark in both themes, with a fixed light warning pair (F-1).
  static const scannerBackground = Color(0xFF0D0D0D);
  static const scannerText = Color(0xFFFAFAFA);
  static const scannerOk = Color(0xFF00885E);
  static const scannerWarnBackground = Color(0xFFFFFBEB);
  static const scannerWarnForeground = Color(0xFF973C00);

  static const light = AppColors(
    background: Color(0xFFFFFFFF),
    foreground: Color(0xFF0A0A0A),
    card: Color(0xFFFFFFFF),
    primary: Color(0xFF00829D),
    muted: Color(0xFFF5F5F5),
    mutedForeground: Color(0xFF737373),
    destructive: Color(0xFFE7000B),
    border: Color(0xFFE5E5E5),
    paid: Color(0xFF007A55),
    warnForeground: Color(0xFF973C00),
    warnBackground: Color(0xFFFFFBEB),
    errorForeground: Color(0xFFC10007),
    fieldBorder: Color(0xFF7A7A7A),
    userBubble: Color(0xFFF5F5F5),
  );

  static const dark = AppColors(
    background: Color(0xFF0A0A0A),
    foreground: Color(0xFFFAFAFA),
    card: Color(0xFF171717),
    primary: Color(0xFF0092A8),
    muted: Color(0xFF262626),
    mutedForeground: Color(0xFFA1A1A1),
    destructive: Color(0xFFFF6467),
    border: Color(0x1AFFFFFF),
    paid: Color(0xFF00D492),
    warnForeground: Color(0xFFFFD230),
    warnBackground: Color(0x59461901),
    errorForeground: Color(0xFFFFA2A2),
    fieldBorder: Color(0xFF747474),
    userBubble: Color(0xFF2E2E2E),
  );

  final Color background;
  final Color foreground;
  final Color card;
  final Color primary;
  final Color muted;
  final Color mutedForeground;
  final Color destructive;
  final Color border;
  final Color paid;
  final Color warnForeground;
  final Color warnBackground;
  final Color errorForeground;
  final Color fieldBorder;
  final Color userBubble;

  static AppColors of(BuildContext context) => Theme.of(context).extension<AppColors>()!;

  @override
  AppColors copyWith() => this;

  @override
  AppColors lerp(AppColors? other, double t) => t < 0.5 || other == null ? this : other;
}

const appFont = 'Vazirmatn';

/// Hostnames and usernames are Latin, with Latin digits; Vazirmatn FD would draw Persian digits.
const latinFont = 'Roboto';

const radius = 12.0;
const touchTarget = 44.0;

ThemeData buildTheme(Brightness brightness) {
  final colors = brightness == Brightness.dark ? AppColors.dark : AppColors.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.brandEnd,
    brightness: brightness,
    primary: AppColors.brandEnd,
    onPrimary: AppColors.onBrand,
    error: colors.destructive,
    surface: colors.background,
    onSurface: colors.foreground,
  );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
  // A button's text style replaces the theme's, so it names the font itself.
  const textStyle = TextStyle(fontFamily: appFont, fontSize: 15, fontWeight: FontWeight.w500);
  return ThemeData(
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: appFont,
    scaffoldBackgroundColor: colors.background,
    extensions: [colors],
    textTheme: Typography.material2021(platform: TargetPlatform.android).black
        .apply(fontFamily: appFont, bodyColor: colors.foreground, displayColor: colors.foreground),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.brandEnd,
        foregroundColor: AppColors.onBrand,
        minimumSize: const Size(touchTarget, touchTarget),
        shape: shape,
        textStyle: textStyle,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.foreground,
        minimumSize: const Size(touchTarget, touchTarget),
        side: BorderSide(color: colors.foreground.withValues(alpha: 0.24)),
        shape: shape,
        textStyle: textStyle,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: colors.foreground,
        minimumSize: const Size(touchTarget, touchTarget),
        shape: shape,
        textStyle: textStyle,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: colors.fieldBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: const BorderSide(color: AppColors.ring, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: colors.destructive),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: colors.destructive, width: 2),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: colors.fieldBorder.withValues(alpha: 0.5)),
      ),
    ),
  );
}
