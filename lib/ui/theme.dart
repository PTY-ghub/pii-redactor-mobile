import 'package:material_ui/material_ui.dart';

import '../core/preferences/ui_preferences_repository.dart';

export '../core/preferences/ui_preferences_repository.dart' show GlassThemeMode;

/// v1.3 Clear Liquid Glass design tokens (single static token namespace).
/// All 8-digit hex values use Flutter ARGB (`#AARRGGBB`) order.
class AppTokens {
  const AppTokens._();

  // Fixed typography & ink hierarchy (weakest text ink >= #475569)
  static const Color inkPrimary = Color(0xFF0F172A);
  static const Color inkSecondary = Color(0xFF334155);
  static const Color inkMuted = Color(0xFF475569);

  // Strict 4-color semantic palette
  static const Color accentBlue = Color(0xFF0A84FF);
  static const Color accentCyan = Color(0xFF38BDF8);
  static const Color accentBlueTint = Color(0x1A0A84FF);

  static const Color accentEmerald = Color(0xFF0E8A57);
  static const Color accentEmeraldLight = Color(0xFF10B981);
  static const Color safeEmerald = accentEmerald;
  static const Color safeEmeraldTint = Color(0xFFE6F6EF);

  static const Color accentAmber = Color(0xFFD97706);
  static const Color accentAmberText = Color(0xFF9A5700);
  static const Color riskAmber = accentAmberText;
  static const Color riskAmberTint = Color(0xFFFEF3C7);
  static const Color riskAmberBorder = accentAmber;

  static const Color accentRed = Color(0xFFC81E1E);
  static const Color dangerRed = accentRed;
  static const Color dangerRedTint = Color(0xFFFEE2E2);

  // Default (Clear Ice White) fallback surfaces for static references
  static const Color shellBg = Color(0xFFF6FAFF);
  static const Color cardBg = Color(0xF2FFFFFF);
  static const Color recessedBg = Color(0xFFEAF2FC);
  static const Color canvasBg = Color(0xFFE2ECF7);
  static const Color borderSubtle = Color(0x170F172A);
  static const Color cardTopHighlight = Color(0xD9FFFFFF);

  // Radii
  static const double radiusCard = 16.0;
  static const double radiusButton = 14.0;
  static const double radiusCapsule = 10.0;
  static const double radiusRow = 12.0;

  // Touch target minimum (Android 48dp)
  static const double minTouchHeight = 48.0;

  // Motion tokens (respect MediaQuery.disableAnimations)
  static const Duration themeDuration = Duration(milliseconds: 150);
  static const Duration enterDuration = Duration(milliseconds: 220);
  static const Duration exitDuration = Duration(milliseconds: 130);
  static const Duration pressDuration = Duration(milliseconds: 90);
  static const Cubic springCurve = Cubic(0.34, 1.42, 0.64, 1.0);

  static Duration motionDuration(BuildContext context, Duration normal) {
    return MediaQuery.maybeDisableAnimationsOf(context) == true
        ? Duration.zero
        : normal;
  }

  static ThemeData buildTheme([GlassThemeMode mode = GlassThemeMode.clear]) {
    final LiquidGlassTheme glass = LiquidGlassTheme.fromMode(mode);

    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: Colors.transparent,
      extensions: <ThemeExtension<dynamic>>[glass],
      colorScheme: const ColorScheme.light(
        primary: accentBlue,
        onPrimary: Colors.white,
        secondary: accentEmerald,
        onSecondary: Colors.white,
        surface: Color(0xFFFFFFFF),
        onSurface: inkPrimary,
        error: accentRed,
        onError: Colors.white,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        foregroundColor: inkPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: inkPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: glass.cardTop,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
          side: BorderSide(color: glass.cardBorder, width: 1),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith<Color>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.selected)) {
              return inkPrimary;
            }
            return const Color(0x0F0F172A);
          }),
          foregroundColor: WidgetStateProperty.resolveWith<Color>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.selected)) {
              return Colors.white;
            }
            return inkSecondary;
          }),
          iconColor: WidgetStateProperty.resolveWith<Color>((
            Set<WidgetState> states,
          ) {
            if (states.contains(WidgetState.selected)) {
              return Colors.white;
            }
            return inkSecondary;
          }),
          side: WidgetStateProperty.all<BorderSide>(
            BorderSide(color: glass.cardBorder, width: 1),
          ),
          shape: WidgetStateProperty.all<OutlinedBorder>(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          textStyle: WidgetStateProperty.all<TextStyle>(
            const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accentBlue,
          foregroundColor: Colors.white,
          minimumSize: const Size(minTouchHeight, minTouchHeight),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusButton),
          ),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: inkPrimary,
          backgroundColor: const Color(0xB8FFFFFF),
          minimumSize: const Size(minTouchHeight, minTouchHeight),
          side: BorderSide(color: glass.cardBorder),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusButton),
          ),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: glass.surfaceTop,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
          side: BorderSide(color: glass.cardBorder),
        ),
        titleTextStyle: const TextStyle(
          color: inkPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: glass.surfaceTop,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) return accentBlue;
          return null;
        }),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.all<Color>(Colors.white),
        trackColor: WidgetStateProperty.resolveWith<Color?>((
          Set<WidgetState> states,
        ) {
          if (states.contains(WidgetState.selected)) return accentEmerald;
          return const Color(0x330F172A);
        }),
      ),
    );
  }
}

/// Mode-dependent surface extension attached to [ThemeData.extensions].
class LiquidGlassTheme extends ThemeExtension<LiquidGlassTheme> {
  const LiquidGlassTheme({
    required this.mode,
    required this.surfaceTop,
    required this.surfaceBottom,
    required this.cardTop,
    required this.cardBottom,
    required this.canvasBg,
    required this.cardBorder,
    required this.cardTopHighlight,
  });

  final GlassThemeMode mode;
  final Color surfaceTop;
  final Color surfaceBottom;
  final Color cardTop;
  final Color cardBottom;
  final Color canvasBg;
  final Color cardBorder;
  final Color cardTopHighlight;

  static const LiquidGlassTheme clear = LiquidGlassTheme(
    mode: GlassThemeMode.clear,
    surfaceTop: Color(0xFFF6FAFF),
    surfaceBottom: Color(0xFFEDF5FF),
    cardTop: Color(0xF2FFFFFF),
    cardBottom: Color(0xE6F1F8FF),
    canvasBg: Color(0xFFE2ECF7),
    cardBorder: Color(0x170F172A),
    cardTopHighlight: Color(0xD9FFFFFF),
  );

  static const LiquidGlassTheme skyBlue = LiquidGlassTheme(
    mode: GlassThemeMode.skyBlue,
    surfaceTop: Color(0xFFE6F4FF),
    surfaceBottom: Color(0xFFDFF2FF),
    cardTop: Color(0xEBEDF7FF),
    cardBottom: Color(0xDECEE9FF),
    canvasBg: Color(0xFFD4E7FA),
    cardBorder: Color(0x1A0F172A),
    cardTopHighlight: Color(0xD9FFFFFF),
  );

  static LiquidGlassTheme fromMode(GlassThemeMode mode) =>
      mode == GlassThemeMode.skyBlue ? skyBlue : clear;

  static LiquidGlassTheme of(BuildContext context) =>
      Theme.of(context).extension<LiquidGlassTheme>() ?? clear;

  LinearGradient get pageGradient => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[surfaceTop, surfaceBottom],
  );

  LinearGradient get cardGradient => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[cardTop, cardBottom],
  );

  @override
  LiquidGlassTheme copyWith({
    GlassThemeMode? mode,
    Color? surfaceTop,
    Color? surfaceBottom,
    Color? cardTop,
    Color? cardBottom,
    Color? canvasBg,
    Color? cardBorder,
    Color? cardTopHighlight,
  }) {
    return LiquidGlassTheme(
      mode: mode ?? this.mode,
      surfaceTop: surfaceTop ?? this.surfaceTop,
      surfaceBottom: surfaceBottom ?? this.surfaceBottom,
      cardTop: cardTop ?? this.cardTop,
      cardBottom: cardBottom ?? this.cardBottom,
      canvasBg: canvasBg ?? this.canvasBg,
      cardBorder: cardBorder ?? this.cardBorder,
      cardTopHighlight: cardTopHighlight ?? this.cardTopHighlight,
    );
  }

  @override
  LiquidGlassTheme lerp(ThemeExtension<LiquidGlassTheme>? other, double t) {
    if (other is! LiquidGlassTheme) return this;
    return LiquidGlassTheme(
      mode: t < 0.5 ? mode : other.mode,
      surfaceTop: Color.lerp(surfaceTop, other.surfaceTop, t) ?? surfaceTop,
      surfaceBottom:
          Color.lerp(surfaceBottom, other.surfaceBottom, t) ?? surfaceBottom,
      cardTop: Color.lerp(cardTop, other.cardTop, t) ?? cardTop,
      cardBottom: Color.lerp(cardBottom, other.cardBottom, t) ?? cardBottom,
      canvasBg: Color.lerp(canvasBg, other.canvasBg, t) ?? canvasBg,
      cardBorder: Color.lerp(cardBorder, other.cardBorder, t) ?? cardBorder,
      cardTopHighlight:
          Color.lerp(cardTopHighlight, other.cardTopHighlight, t) ??
          cardTopHighlight,
    );
  }
}
