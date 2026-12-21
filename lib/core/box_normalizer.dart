import 'dart:math' as math;

import 'policy_constants.dart';
import 'types.dart';

/// Projects pixel-space raw detections and normalized face/barcode boxes into
/// unified [0.0, 1.0] [MaskRegion] entries with adaptive text padding.
class BoxNormalizer {
  const BoxNormalizer({
    this.padPx = PolicyConstants.maskPadPx,
    this.minTextPadXPx = PolicyConstants.maskMinPadXPx,
    this.minTextPadYPx = PolicyConstants.maskMinPadYPx,
    this.textPadXRatio = PolicyConstants.maskTextPadXRatio,
    this.textPadYRatio = PolicyConstants.maskTextPadYRatio,
  });

  final double padPx;
  final double minTextPadXPx;
  final double minTextPadYPx;
  final double textPadXRatio;
  final double textPadYRatio;

  List<MaskRegion> normalize({
    required List<RawDetectionBox> rawBoxes,
    required List<NormalizedRect> faceBoxes,
    required List<NormalizedRect> barcodeBoxes,
    required double imageWidth,
    required double imageHeight,
    Set<String> removedAutoKeys = const <String>{},
  }) {
    if (imageWidth <= 0 || imageHeight <= 0) return const <MaskRegion>[];

    final double padX = padPx / imageWidth;
    final double padY = padPx / imageHeight;
    final List<MaskRegion> out = <MaskRegion>[];

    int seq = 0;
    for (final RawDetectionBox raw in rawBoxes) {
      final double boxH = math.max(1.0, raw.y1 - raw.y0);
      final double dynPadX = raw.source.isTextBased
          ? math.max(minTextPadXPx, boxH * textPadXRatio)
          : padPx;
      final double dynPadY = raw.source.isTextBased
          ? math.max(minTextPadYPx, boxH * textPadYRatio)
          : padPx;
      final NormalizedRect rect = NormalizedRect(
        x0: (raw.x0 - dynPadX) / imageWidth,
        y0: (raw.y0 - dynPadY) / imageHeight,
        x1: (raw.x1 + dynPadX) / imageWidth,
        y1: (raw.y1 + dynPadY) / imageHeight,
      ).clampUnit();
      if (rect.width <= 0 || rect.height <= 0) continue;

      final String key = stableKey(raw.source, rect);
      final List<NormalizedPoint>? obbPoly = _normalizeTiltedQuad(
        raw.quadPx,
        padX: dynPadX,
        padY: dynPadY,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      );
      out.add(
        MaskRegion(
          id: 'auto_${seq++}_${raw.source.name}',
          rect: rect,
          source: raw.source,
          category: raw.category,
          matchedText: raw.matchedText,
          removed: removedAutoKeys.contains(key),
          polygon: obbPoly,
        ),
      );
    }

    for (final NormalizedRect face in faceBoxes) {
      final NormalizedRect rect = NormalizedRect(
        x0: face.x0 - padX,
        y0: face.y0 - padY,
        x1: face.x1 + padX,
        y1: face.y1 + padY,
      ).clampUnit();
      final String key = stableKey(MaskSource.face, rect);
      out.add(
        MaskRegion(
          id: 'auto_${seq++}_face',
          rect: rect,
          source: MaskSource.face,
          category: 'face',
          removed: removedAutoKeys.contains(key),
        ),
      );
    }

    for (final NormalizedRect bc in barcodeBoxes) {
      final NormalizedRect rect = NormalizedRect(
        x0: bc.x0 - padX,
        y0: bc.y0 - padY,
        x1: bc.x1 + padX,
        y1: bc.y1 + padY,
      ).clampUnit();
      final String key = stableKey(MaskSource.barcode, rect);
      out.add(
        MaskRegion(
          id: 'auto_${seq++}_barcode',
          rect: rect,
          source: MaskSource.barcode,
          category: 'barcode',
          removed: removedAutoKeys.contains(key),
        ),
      );
    }

    return out;
  }

  /// Expands and normalizes a 4-vertex pixel quad if its tilt angle exceeds 5 deg.
  static List<NormalizedPoint>? _normalizeTiltedQuad(
    List<NormalizedPoint>? quadPx, {
    required double padX,
    required double padY,
    required double imageWidth,
    required double imageHeight,
  }) {
    if (quadPx == null || quadPx.length != 4) return null;
    final double dx = quadPx[1].x - quadPx[0].x;
    final double dy = quadPx[1].y - quadPx[0].y;
    final double len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-3) return null;
    final double angleDeg = math.atan2(dy, dx).abs() * 180.0 / math.pi;
    final double devFromAxis = math.min(
      angleDeg,
      math.min((90.0 - angleDeg).abs(), (180.0 - angleDeg).abs()),
    );
    if (devFromAxis <= 5.0) return null;

    final double ux = dx / len;
    final double uy = dy / len;
    final double nx = -uy;
    final double ny = ux;

    NormalizedPoint expand(NormalizedPoint p, double sx, double sy) {
      final double ex = (p.x + ux * sx * padX + nx * sy * padY) / imageWidth;
      final double ey = (p.y + uy * sx * padX + ny * sy * padY) / imageHeight;
      return NormalizedPoint(ex.clamp(0.0, 1.0), ey.clamp(0.0, 1.0));
    }

    return <NormalizedPoint>[
      expand(quadPx[0], -1, -1),
      expand(quadPx[1], 1, -1),
      expand(quadPx[2], 1, 1),
      expand(quadPx[3], -1, 1),
    ];
  }

  /// Quantized key so user-removed auto masks remain removed across mode switches.
  static String stableKey(MaskSource source, NormalizedRect rect) {
    final int qx0 = (rect.x0 * 200).round();
    final int qy0 = (rect.y0 * 200).round();
    final int qx1 = (rect.x1 * 200).round();
    final int qy1 = (rect.y1 * 200).round();
    return '${source.name}:$qx0,$qy0,$qx1,$qy1';
  }
}
