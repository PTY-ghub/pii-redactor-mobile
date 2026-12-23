import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../core/types.dart';
import '../theme.dart';

enum CanvasTool { browse, brush }

/// Anti-misdeletion interactive mask canvas:
/// - Explicit Browse/Zoom vs Blackout Brush mode separation
/// - 100% opaque carbon-black preview masks + short category labels
/// - Amber dashed border for high-risk SuspectRegions
/// - Supports Hold-to-Compare (temporarily hides masks)
class VirtualizedMaskCanvas extends StatefulWidget {
  const VirtualizedMaskCanvas({
    super.key,
    required this.pageWidth,
    required this.pageHeight,
    required this.masks,
    required this.suspects,
    required this.tool,
    required this.selectedMaskId,
    required this.hideMasksForCompare,
    required this.onSelectMask,
    required this.onAddManualMask,
    this.onSelectSuspect,
    this.previewImageBytes,
    this.transformationController,
  });

  final int pageWidth;
  final int pageHeight;
  final List<MaskRegion> masks;
  final List<SuspectRegion> suspects;
  final CanvasTool tool;
  final String? selectedMaskId;
  final bool hideMasksForCompare;
  final ValueChanged<String?> onSelectMask;
  final ValueChanged<NormalizedRect> onAddManualMask;
  final ValueChanged<SuspectRegion?>? onSelectSuspect;
  final Uint8List? previewImageBytes;
  final TransformationController? transformationController;

  @override
  State<VirtualizedMaskCanvas> createState() => _VirtualizedMaskCanvasState();
}

class _VirtualizedMaskCanvasState extends State<VirtualizedMaskCanvas> {
  Offset? _dragStart;
  Offset? _dragCurrent;

  @override
  Widget build(BuildContext context) {
    final LiquidGlassTheme glass = LiquidGlassTheme.of(context);
    final double aspect = (widget.pageWidth > 0 && widget.pageHeight > 0)
        ? widget.pageWidth / widget.pageHeight
        : 0.72;

    return Container(
      color: glass.canvasBg,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double maxW = constraints.maxWidth;
          final double maxH = constraints.maxHeight;
          double drawW = maxW;
          double drawH = drawW / aspect;
          if (drawH > maxH) {
            drawH = maxH;
            drawW = drawH * aspect;
          }
          drawW = math.max(120.0, drawW);
          drawH = math.max(120.0, drawH);

          final Widget board = SizedBox(
            width: drawW,
            height: drawH,
            child: GestureDetector(
              key: const Key('mask_canvas_gesture_layer'),
              behavior: HitTestBehavior.opaque,
              onTapUp: widget.tool == CanvasTool.browse
                  ? (TapUpDetails details) =>
                        _handleTap(details.localPosition, drawW, drawH)
                  : null,
              onPanStart: widget.tool == CanvasTool.brush
                  ? (DragStartDetails d) {
                      setState(() {
                        _dragStart = d.localPosition;
                        _dragCurrent = d.localPosition;
                      });
                    }
                  : null,
              onPanUpdate: widget.tool == CanvasTool.brush
                  ? (DragUpdateDetails d) {
                      setState(() {
                        _dragCurrent = d.localPosition;
                      });
                    }
                  : null,
              onPanEnd: widget.tool == CanvasTool.brush
                  ? (_) => _commitBrushDrag(drawW, drawH)
                  : null,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // Base preview image or clean paper placeholder with crisp edge contrast
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(
                        color: const Color(0x260F172A),
                        width: 1,
                      ),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x1A0F172A),
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child:
                        (widget.previewImageBytes != null &&
                            widget.previewImageBytes!.isNotEmpty)
                        ? Image.memory(
                            widget.previewImageBytes!,
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                          )
                        : const SizedBox.expand(),
                  ),

                  // Masks + Risk Spotlights + Live Brush Preview
                  CustomPaint(
                    painter: _MaskOverlayPainter(
                      masks: widget.hideMasksForCompare
                          ? const <MaskRegion>[]
                          : widget.masks,
                      suspects: widget.suspects,
                      selectedMaskId: widget.selectedMaskId,
                      draftRectPx: _currentDraftRectPx(drawW, drawH),
                    ),
                  ),
                ],
              ),
            ),
          );

          return InteractiveViewer(
            transformationController: widget.transformationController,
            panEnabled: widget.tool == CanvasTool.browse,
            scaleEnabled: widget.tool == CanvasTool.browse,
            minScale: 1.0,
            maxScale: 5.0,
            child: SizedBox(
              width: maxW,
              height: maxH,
              child: Center(child: board),
            ),
          );
        },
      ),
    );
  }

  void _handleTap(Offset pos, double w, double h) {
    final double nx = (pos.dx / w).clamp(0.0, 1.0);
    final double ny = (pos.dy / h).clamp(0.0, 1.0);
    // Search top-most (last) active mask matching tap with slight hit padding.
    for (int i = widget.masks.length - 1; i >= 0; i--) {
      final MaskRegion m = widget.masks[i];
      if (!m.removed && m.containsPoint(nx, ny, pad: 0.012)) {
        widget.onSelectSuspect?.call(null);
        widget.onSelectMask(m.id);
        return;
      }
    }
    // Check unreviewed suspect spotlights (P1-2).
    for (int i = widget.suspects.length - 1; i >= 0; i--) {
      final SuspectRegion s = widget.suspects[i];
      if (!s.reviewed &&
          s.rect != null &&
          s.rect!.containsPoint(nx, ny, pad: 0.012)) {
        widget.onSelectMask(null);
        widget.onSelectSuspect?.call(s);
        return;
      }
    }
    widget.onSelectMask(null);
    widget.onSelectSuspect?.call(null);
  }

  Rect? _currentDraftRectPx(double w, double h) {
    if (_dragStart == null || _dragCurrent == null) return null;
    final double x0 = math.min(_dragStart!.dx, _dragCurrent!.dx).clamp(0.0, w);
    final double y0 = math.min(_dragStart!.dy, _dragCurrent!.dy).clamp(0.0, h);
    final double x1 = math.max(_dragStart!.dx, _dragCurrent!.dx).clamp(0.0, w);
    final double y1 = math.max(_dragStart!.dy, _dragCurrent!.dy).clamp(0.0, h);
    return Rect.fromLTRB(x0, y0, x1, y1);
  }

  void _commitBrushDrag(double w, double h) {
    final Rect? rectPx = _currentDraftRectPx(w, h);
    setState(() {
      _dragStart = null;
      _dragCurrent = null;
    });
    if (rectPx == null || rectPx.width < 6 || rectPx.height < 6) return;
    widget.onAddManualMask(
      NormalizedRect(
        x0: rectPx.left / w,
        y0: rectPx.top / h,
        x1: rectPx.right / w,
        y1: rectPx.bottom / h,
      ),
    );
  }
}

class _MaskOverlayPainter extends CustomPainter {
  _MaskOverlayPainter({
    required this.masks,
    required this.suspects,
    required this.selectedMaskId,
    required this.draftRectPx,
  });

  final List<MaskRegion> masks;
  final List<SuspectRegion> suspects;
  final String? selectedMaskId;
  final Rect? draftRectPx;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    // 1. High-risk amber dashed spotlights
    final Paint riskFill = Paint()
      ..color = AppTokens.riskAmberTint.withValues(alpha: 0.45)
      ..style = PaintingStyle.fill;
    final Paint riskStroke = Paint()
      ..color = AppTokens.accentAmber
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    for (final SuspectRegion s in suspects) {
      if (s.rect == null || s.reviewed) continue;
      final Rect r = Rect.fromLTRB(
        s.rect!.x0 * w,
        s.rect!.y0 * h,
        s.rect!.x1 * w,
        s.rect!.y1 * h,
      );
      canvas.drawRect(r, riskFill);
      _drawDashedRect(canvas, r, riskStroke);
    }

    // 2. 100% opaque carbon-black preview masks + short category pill
    final Paint maskFill = Paint()
      ..color = AppTokens.inkPrimary
      ..style = PaintingStyle.fill;
    final Paint selectedStroke = Paint()
      ..color = AppTokens.accentBlue
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    for (final MaskRegion m in masks) {
      if (m.removed) continue;
      final Rect r = Rect.fromLTRB(
        m.rect.x0 * w,
        m.rect.y0 * h,
        m.rect.x1 * w,
        m.rect.y1 * h,
      );
      final List<NormalizedPoint>? poly = m.polygon;
      if (poly != null && poly.length == 4) {
        final Path path = Path()
          ..moveTo(poly[0].x * w, poly[0].y * h)
          ..lineTo(poly[1].x * w, poly[1].y * h)
          ..lineTo(poly[2].x * w, poly[2].y * h)
          ..lineTo(poly[3].x * w, poly[3].y * h)
          ..close();
        canvas.drawPath(path, maskFill);
        if (m.id == selectedMaskId) {
          canvas.drawPath(path, selectedStroke);
        }
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(3)),
          maskFill,
        );
        if (m.id == selectedMaskId) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(r, const Radius.circular(3)),
            selectedStroke,
          );
        }
      }

      if (r.width >= 30 && r.height >= 14) {
        final TextPainter tp = TextPainter(
          text: TextSpan(
            text: m.source.labelZh,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: r.width - 4);
        tp.paint(
          canvas,
          Offset(r.left + 3, r.top + math.max(1.0, (r.height - tp.height) / 2)),
        );
      }
    }

    // 3. Active brush draft box
    if (draftRectPx != null) {
      final Paint draftFill = Paint()
        ..color = AppTokens.accentBlue.withValues(alpha: 0.28)
        ..style = PaintingStyle.fill;
      canvas.drawRect(draftRectPx!, draftFill);
      canvas.drawRect(draftRectPx!, selectedStroke);
    }
  }

  static void _drawDashedRect(Canvas canvas, Rect rect, Paint paint) {
    const double dash = 6.0;
    const double gap = 4.0;
    _drawDashedLine(canvas, rect.topLeft, rect.topRight, dash, gap, paint);
    _drawDashedLine(canvas, rect.topRight, rect.bottomRight, dash, gap, paint);
    _drawDashedLine(
      canvas,
      rect.bottomRight,
      rect.bottomLeft,
      dash,
      gap,
      paint,
    );
    _drawDashedLine(canvas, rect.bottomLeft, rect.topLeft, dash, gap, paint);
  }

  static void _drawDashedLine(
    Canvas canvas,
    Offset start,
    Offset end,
    double dash,
    double gap,
    Paint paint,
  ) {
    final double total = (end - start).distance;
    if (total <= 0) return;
    final Offset dir = (end - start) / total;
    double dist = 0.0;
    while (dist < total) {
      final double next = math.min(dist + dash, total);
      canvas.drawLine(start + dir * dist, start + dir * next, paint);
      dist += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _MaskOverlayPainter oldDelegate) =>
      oldDelegate.masks != masks ||
      oldDelegate.suspects != suspects ||
      oldDelegate.selectedMaskId != selectedMaskId ||
      oldDelegate.draftRectPx != draftRectPx;
}
