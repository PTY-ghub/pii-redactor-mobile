import 'package:material_ui/material_ui.dart';

/// Scheme A (Warm Mineral x Swiss Minimalism) design tokens.
class AppTokens {
  const AppTokens._();

  // Palette
  static const Color shellBg = Color(0xFFF4F3EE);
  static const Color cardBg = Color(0xFFFFFFFF);
  static const Color recessedBg = Color(0xFFECEAE2);
  static const Color canvasBg = Color(0xFFE6E4DC);
  static const Color borderSubtle = Color(0xFFDDDBD2);

  static const Color inkPrimary = Color(0xFF161816);
  static const Color inkSecondary = Color(0xFF3D423D);
  static const Color inkMuted = Color(0xFF6A706A);

  static const Color terracotta = Color(0xFFD94E18);
  static const Color terracottaPressed = Color(0xFFB83E10);
  static const Color safeEmerald = Color(0xFF127E51);
  static const Color safeEmeraldTint = Color(0xFFE5F3EC);
  static const Color riskAmber = Color(0xFF8C5000);
  static const Color riskAmberTint = Color(0xFFFBF0DC);
  static const Color riskAmberBorder = Color(0xFFE5BD7B);
  static const Color dangerRed = Color(0xFFB42318);
  static const Color dangerRedTint = Color(0xFFFDECEB);

  // Radii
  static const double radiusCard = 14.0;
  static const double radiusButton = 12.0;
  static const double radiusCapsule = 10.0;

  // Touch target minimum (Android 48dp)
  static const double minTouchHeight = 48.0;

  // Motion tokens (respect MediaQuery.disableAnimations)
  static const Duration enterDuration = Duration(milliseconds: 240);
  static const Duration exitDuration = Duration(milliseconds: 130);
  static const Duration pressDuration = Duration(milliseconds: 90);
  static const Cubic springCurve = Cubic(0.34, 1.42, 0.64, 1.0);

  static Duration motionDuration(BuildContext context, Duration normal) {
    return MediaQuery.maybeDisableAnimationsOf(context) == true
        ? Duration.zero
        : normal;
  }

  static ThemeData buildTheme() {
    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: shellBg,
      colorScheme: const ColorScheme.light(
        primary: terracotta,
        onPrimary: Colors.white,
        secondary: safeEmerald,
        onSecondary: Colors.white,
        surface: cardBg,
        onSurface: inkPrimary,
        error: dangerRed,
        onError: Colors.white,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: shellBg,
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
        color: cardBg,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
          side: const BorderSide(color: borderSubtle, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: terracotta,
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
          minimumSize: const Size(minTouchHeight, minTouchHeight),
          side: const BorderSide(color: borderSubtle),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusButton),
          ),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

/// Brand Logo C ("黑匣隐私快门") unified with desktop v1.2 app_icon_c.png.
class BrandShutterLogo extends StatelessWidget {
  const BrandShutterLogo({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.asset(
        'assets/icon/app_icon.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => SizedBox(
          width: size,
          height: size,
          child: CustomPaint(painter: _ShutterLogoPainter()),
        ),
      ),
    );
  }
}

class _ShutterLogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    final Paint bgPaint = Paint()..color = AppTokens.inkPrimary;
    final RRect frame = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, w, h),
      Radius.circular(w * 0.24),
    );
    canvas.drawRRect(frame, bgPaint);

    // Three Swiss-grid redaction bars inside the dark shutter box.
    final Paint lightBar = Paint()..color = AppTokens.shellBg;
    final Paint accentBar = Paint()..color = AppTokens.terracotta;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.20, h * 0.24, w * 0.60, h * 0.13),
        Radius.circular(w * 0.04),
      ),
      lightBar,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.20, h * 0.44, w * 0.44, h * 0.13),
        Radius.circular(w * 0.04),
      ),
      accentBar,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.20, h * 0.64, w * 0.52, h * 0.13),
        Radius.circular(w * 0.04),
      ),
      lightBar,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
