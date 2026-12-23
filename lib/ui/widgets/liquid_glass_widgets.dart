import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Full-bleed Edge-to-Edge Liquid Glass scaffold wrapper.
///
/// Renders the page gradient via a stateless [DecoratedBox] outside [SafeArea]
/// and wraps a transparent [Scaffold] so [AppBar] and [ScaffoldMessenger]
/// ancestors remain intact while [MaterialApp.themeAnimationDuration] drives a
/// single synchronized theme transition.
class GlassPageScaffold extends StatelessWidget {
  const GlassPageScaffold({
    super.key,
    required this.body,
    this.appBar,
    this.bottomNavigationBar,
    this.useSafeArea = true,
    this.safeAreaBottom = true,
    this.extendBodyBehindAppBar = false,
  });

  final Widget body;
  final PreferredSizeWidget? appBar;
  final Widget? bottomNavigationBar;
  final bool useSafeArea;
  final bool safeAreaBottom;
  final bool extendBodyBehindAppBar;

  static const SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.dark,
    statusBarBrightness: Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );

  @override
  Widget build(BuildContext context) {
    final LiquidGlassTheme glass = LiquidGlassTheme.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: glass.pageGradient),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          extendBodyBehindAppBar: extendBodyBehindAppBar,
          appBar: appBar,
          bottomNavigationBar: bottomNavigationBar,
          body: useSafeArea
              ? SafeArea(bottom: safeAreaBottom, child: body)
              : body,
        ),
      ),
    );
  }
}

/// Single-layer Liquid Glass card with directional gradient, hairline border,
/// 1px top specular highlight, and a single soft elevation shadow.
/// Avoids real-time `BackdropFilter` on Android for 60fps list/canvas rendering.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = AppTokens.radiusCard,
    this.highlighted = false,
    this.amberRisk = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool highlighted;
  final bool amberRisk;

  @override
  Widget build(BuildContext context) {
    final LiquidGlassTheme glass = LiquidGlassTheme.of(context);
    final Color borderColor = amberRisk
        ? AppTokens.accentAmber
        : highlighted
        ? AppTokens.accentBlue.withValues(alpha: 0.55)
        : glass.cardBorder;
    final double borderWidth = (amberRisk || highlighted) ? 1.5 : 1.0;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: glass.cardGradient,
        border: Border.all(color: borderColor, width: borderWidth),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x0D0F172A),
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius - borderWidth),
        child: Stack(
          children: <Widget>[
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 1,
              child: ColoredBox(color: glass.cardTopHighlight),
            ),
            Padding(padding: padding, child: child),
          ],
        ),
      ),
    );
  }
}

/// Scheme 4 minimalist redacted-document vector brand mark (64x64 grid).
class BrandLogoV4 extends StatelessWidget {
  const BrandLogoV4({super.key, this.size = 36});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _BrandLogoV4Painter()),
    );
  }
}

class _BrandLogoV4Painter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double sx = size.width / 64.0;
    final double sy = size.height / 64.0;
    canvas.save();
    canvas.scale(sx, sy);

    // Base plate: Rect(4, 4, 56, 56), rx = 16, #FFFFFF -> #DCEEFF, stroke #93C5FD 1.5px
    final RRect base = RRect.fromRectAndRadius(
      const Rect.fromLTWH(4, 4, 56, 56),
      const Radius.circular(16),
    );
    final Paint baseFill = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[Color(0xFFFFFFFF), Color(0xFFDCEEFF)],
      ).createShader(const Rect.fromLTWH(4, 4, 56, 56));
    canvas.drawRRect(base, baseFill);

    final Paint baseStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = const Color(0xFF93C5FD);
    canvas.drawRRect(base, baseStroke);

    // Top document line: Rect(15.5, 17.5, 22, 5.4), rx = 2.7, #94A3B8 @ 62%
    final Paint mutedLine = Paint()
      ..color = const Color(0xFF94A3B8).withValues(alpha: 0.62);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(15.5, 17.5, 22, 5.4),
        const Radius.circular(2.7),
      ),
      mutedLine,
    );

    // Center redaction bar: Rect(15.5, 28.0, 33, 8.6), rx = 4.3, #0A84FF
    final Paint mainBar = Paint()..color = AppTokens.accentBlue;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(15.5, 28.0, 33, 8.6),
        const Radius.circular(4.3),
      ),
      mainBar,
    );

    // Bottom document line: Rect(15.5, 41.8, 18, 5.4), rx = 2.7, #94A3B8 @ 62%
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(15.5, 41.8, 18, 5.4),
        const Radius.circular(2.7),
      ),
      mutedLine,
    );

    // Bottom-right safety emerald dot: Circle(44, 44.5, r=4.8), #10B981
    final Paint safetyDot = Paint()..color = AppTokens.accentEmeraldLight;
    canvas.drawCircle(const Offset(44, 44.5), 4.8, safetyDot);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Applies real-time `BackdropFilter(sigma: 18)` strictly on iOS (`TargetPlatform.iOS`).
/// On Android and other platforms it renders [child] directly with zero blur overhead.
/// NEVER wrap `IosPasteControlView` or scrollable list rows with this widget.
class IosFrostedSurface extends StatelessWidget {
  const IosFrostedSurface({
    super.key,
    required this.child,
    this.sigma = 18.0,
    this.borderRadius = BorderRadius.zero,
  });

  final Widget child;
  final double sigma;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return child;
    }
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: child,
      ),
    );
  }
}

/// Frosted glass `AppBar.flexibleSpace` for iOS (`sigma: 18`) over scrollable bodies.
/// Renders empty on Android to preserve zero-blur performance.
class IosFrostedAppBarBackdrop extends StatelessWidget {
  const IosFrostedAppBarBackdrop({super.key, this.sigma = 18.0});

  final double sigma;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return const SizedBox.shrink();
    }
    final LiquidGlassTheme glass = LiquidGlassTheme.of(context);
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: glass.surfaceTop.withValues(alpha: 0.72),
            border: Border(bottom: BorderSide(color: glass.cardBorder)),
          ),
        ),
      ),
    );
  }
}
