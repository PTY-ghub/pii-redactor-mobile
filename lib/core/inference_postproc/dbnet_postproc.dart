import 'dart:math' as math;
import 'dart:typed_data';

class Point2D {
  const Point2D(this.x, this.y);
  final double x;
  final double y;
}

class DetBox {
  const DetBox({required this.quad, required this.score});

  /// 4 points ordered clockwise starting from top-left, in source image px.
  final List<Point2D> quad;
  final double score;
}

/// Pure-Dart DBNet post-processing without OpenCV/Clipper:
/// 1. Binarize quantized probMap (0..255) with thresh=0.3
/// 2. 8-connected components extraction
/// 3. Andrew's monotone chain convex hull
/// 4. Rotating calipers minimum-area OBB
/// 5. Orthogonal dual-axis analytical unclip: d = area * unclipRatio / perimeter
/// 6. Mean prob score filter (>= boxThresh) & short-edge filter (>= minSize)
/// 7. Scale back to source image coordinates and order clockwise from top-left
class DbNetPostProcessor {
  const DbNetPostProcessor({
    this.thresh = 0.3,
    this.boxThresh = 0.5,
    this.unclipRatio = 1.5,
    this.minSize = 3.0,
    this.maxCandidates = 1000,
  });

  final double thresh;
  final double boxThresh;
  final double unclipRatio;
  final double minSize;
  final int maxCandidates;

  List<DetBox> decode({
    required Uint8List probMap,
    required int mapWidth,
    required int mapHeight,
    required int resizedWidth,
    required int resizedHeight,
    required int srcWidth,
    required int srcHeight,
  }) {
    if (probMap.length < mapWidth * mapHeight ||
        mapWidth <= 0 ||
        mapHeight <= 0 ||
        resizedWidth <= 0 ||
        resizedHeight <= 0) {
      return const [];
    }

    final int threshByte = (thresh * 255.0).round().clamp(1, 255);
    final int total = mapWidth * mapHeight;
    final Uint8List visited = Uint8List(total);
    final Int32List queue = Int32List(total);

    final double scaleX = srcWidth / resizedWidth;
    final double scaleY = srcHeight / resizedHeight;

    final List<DetBox> results = <DetBox>[];

    const List<int> dx8 = <int>[-1, 0, 1, -1, 1, -1, 0, 1];
    const List<int> dy8 = <int>[-1, -1, -1, 0, 0, 1, 1, 1];

    for (int y = 0; y < mapHeight; y++) {
      final int rowOff = y * mapWidth;
      for (int x = 0; x < mapWidth; x++) {
        final int idx = rowOff + x;
        if (visited[idx] != 0 || probMap[idx] < threshByte) {
          continue;
        }

        // BFS 8-connected component; collect boundary pixels & bounding box.
        int qHead = 0;
        int qTail = 0;
        queue[qTail++] = idx;
        visited[idx] = 1;

        int minX = x;
        int maxX = x;
        int minY = y;
        int maxY = y;
        int count = 0;
        final List<Point2D> boundary = <Point2D>[];

        while (qHead < qTail) {
          final int cur = queue[qHead++];
          final int cx = cur % mapWidth;
          final int cy = cur ~/ mapWidth;
          count++;

          if (cx < minX) minX = cx;
          if (cx > maxX) maxX = cx;
          if (cy < minY) minY = cy;
          if (cy > maxY) maxY = cy;

          bool isBoundary =
              cx == 0 || cy == 0 || cx == mapWidth - 1 || cy == mapHeight - 1;

          for (int k = 0; k < 8; k++) {
            final int nx = cx + dx8[k];
            final int ny = cy + dy8[k];
            if (nx < 0 || ny < 0 || nx >= mapWidth || ny >= mapHeight) {
              continue;
            }
            final int nIdx = ny * mapWidth + nx;
            if (probMap[nIdx] < threshByte) {
              if (k == 1 || k == 3 || k == 4 || k == 6) {
                isBoundary = true;
              }
            } else if (visited[nIdx] == 0) {
              visited[nIdx] = 1;
              queue[qTail++] = nIdx;
            }
          }

          if (isBoundary) {
            boundary.add(Point2D(cx.toDouble(), cy.toDouble()));
          }
        }

        if (count < 4) continue;
        final int bw = maxX - minX + 1;
        final int bh = maxY - minY + 1;
        if (math.min(bw, bh) < minSize) continue;

        final List<Point2D> hull = _convexHull(boundary);
        if (hull.length < 3) continue;

        final _Obb obb = _minAreaObb(hull);
        final double shortSide = math.min(obb.width, obb.height);
        if (shortSide < minSize) continue;

        final double score = _boxScoreFast(
          probMap: probMap,
          mapWidth: mapWidth,
          mapHeight: mapHeight,
          quad: obb.corners,
          minX: minX,
          maxX: maxX,
          minY: minY,
          maxY: maxY,
        );
        if (score < boxThresh) continue;

        // Analytical orthogonal dual-axis unclip: d = area * unclipRatio / perimeter.
        // Determine which OBB axis is horizontal vs vertical in image space so horizontal
        // unclip keeps leading/trailing letters intact while vertical unclip stays tight.
        final double area = obb.width * obb.height;
        final double perimeter = 2.0 * (obb.width + obb.height);
        if (perimeter <= 1e-6) continue;
        final double rawD = area * unclipRatio / perimeter;
        final bool uIsHorizontal = obb.axisUx.abs() >= obb.axisUy.abs();
        final double vExtent = uIsHorizontal ? obb.height : obb.width;
        final double horizD = rawD;
        // Standard text lines need full DBNet unclip (calibrated to shrink_ratio=0.4)
        // so ascenders/descenders are 100% covered; only cap oversized display logos.
        final double vertD = vExtent > 28.0
            ? math.min(rawD, vExtent * 0.34)
            : rawD;

        final double newHalfW =
            obb.width * 0.5 + (uIsHorizontal ? horizD : vertD);
        final double newHalfH =
            obb.height * 0.5 + (uIsHorizontal ? vertD : horizD);
        final double expandedShort = 2.0 * math.min(newHalfW, newHalfH);
        if (expandedShort < minSize + 2.0) continue;

        final double ux = obb.axisUx;
        final double uy = obb.axisUy;
        final double vx = -uy;
        final double vy = ux;

        final List<Point2D> expanded = <Point2D>[
          Point2D(
            obb.centerX - ux * newHalfW - vx * newHalfH,
            obb.centerY - uy * newHalfW - vy * newHalfH,
          ),
          Point2D(
            obb.centerX + ux * newHalfW - vx * newHalfH,
            obb.centerY + uy * newHalfW - vy * newHalfH,
          ),
          Point2D(
            obb.centerX + ux * newHalfW + vx * newHalfH,
            obb.centerY + uy * newHalfW + vy * newHalfH,
          ),
          Point2D(
            obb.centerX - ux * newHalfW + vx * newHalfH,
            obb.centerY - uy * newHalfW + vy * newHalfH,
          ),
        ];

        final List<Point2D> scaled = expanded
            .map(
              (p) => Point2D(
                (p.x * scaleX).clamp(0.0, srcWidth.toDouble()),
                (p.y * scaleY).clamp(0.0, srcHeight.toDouble()),
              ),
            )
            .toList(growable: false);

        results.add(DetBox(quad: _orderClockwise(scaled), score: score));
        if (results.length >= maxCandidates) {
          break;
        }
      }
      if (results.length >= maxCandidates) {
        break;
      }
    }

    // Sort top-to-bottom, left-to-right for deterministic downstream ordering.
    results.sort((a, b) {
      final double dy = a.quad[0].y - b.quad[0].y;
      if (dy.abs() > 10.0) return dy < 0 ? -1 : 1;
      return a.quad[0].x.compareTo(b.quad[0].x);
    });

    return results;
  }

  /// Andrew's monotone chain convex hull in O(N log N).
  static List<Point2D> _convexHull(List<Point2D> points) {
    if (points.length <= 1) return points;
    final List<Point2D> pts = List<Point2D>.from(points)
      ..sort((a, b) {
        final int cmpX = a.x.compareTo(b.x);
        return cmpX != 0 ? cmpX : a.y.compareTo(b.y);
      });

    double cross(Point2D o, Point2D a, Point2D b) {
      return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
    }

    final List<Point2D> lower = <Point2D>[];
    for (final Point2D p in pts) {
      while (lower.length >= 2 &&
          cross(lower[lower.length - 2], lower.last, p) <= 0) {
        lower.removeLast();
      }
      lower.add(p);
    }

    final List<Point2D> upper = <Point2D>[];
    for (int i = pts.length - 1; i >= 0; i--) {
      final Point2D p = pts[i];
      while (upper.length >= 2 &&
          cross(upper[upper.length - 2], upper.last, p) <= 0) {
        upper.removeLast();
      }
      upper.add(p);
    }

    lower.removeLast();
    upper.removeLast();
    lower.addAll(upper);
    return lower;
  }

  /// Minimum-area oriented bounding box over convex hull edges.
  static _Obb _minAreaObb(List<Point2D> hull) {
    final int n = hull.length;
    double bestArea = double.infinity;
    double bestCx = 0;
    double bestCy = 0;
    double bestW = 0;
    double bestH = 0;
    double bestUx = 1;
    double bestUy = 0;

    for (int i = 0; i < n; i++) {
      final Point2D p1 = hull[i];
      final Point2D p2 = hull[(i + 1) % n];
      final double ex = p2.x - p1.x;
      final double ey = p2.y - p1.y;
      final double len = math.sqrt(ex * ex + ey * ey);
      if (len <= 1e-6) continue;

      final double ux = ex / len;
      final double uy = ey / len;
      final double vx = -uy;
      final double vy = ux;

      double minU = double.infinity;
      double maxU = -double.infinity;
      double minV = double.infinity;
      double maxV = -double.infinity;

      for (int j = 0; j < n; j++) {
        final Point2D q = hull[j];
        final double projU = q.x * ux + q.y * uy;
        final double projV = q.x * vx + q.y * vy;
        if (projU < minU) minU = projU;
        if (projU > maxU) maxU = projU;
        if (projV < minV) minV = projV;
        if (projV > maxV) maxV = projV;
      }

      final double w = maxU - minU;
      final double h = maxV - minV;
      final double area = w * h;
      if (area < bestArea) {
        bestArea = area;
        final double midU = (minU + maxU) * 0.5;
        final double midV = (minV + maxV) * 0.5;
        bestCx = ux * midU + vx * midV;
        bestCy = uy * midU + vy * midV;
        bestW = w;
        bestH = h;
        bestUx = ux;
        bestUy = uy;
      }
    }

    final double hw = bestW * 0.5;
    final double hh = bestH * 0.5;
    final double vx = -bestUy;
    final double vy = bestUx;

    final List<Point2D> corners = <Point2D>[
      Point2D(bestCx - bestUx * hw - vx * hh, bestCy - bestUy * hw - vy * hh),
      Point2D(bestCx + bestUx * hw - vx * hh, bestCy + bestUy * hw - vy * hh),
      Point2D(bestCx + bestUx * hw + vx * hh, bestCy + bestUy * hw + vy * hh),
      Point2D(bestCx - bestUx * hw + vx * hh, bestCy - bestUy * hw + vy * hh),
    ];

    return _Obb(
      centerX: bestCx,
      centerY: bestCy,
      width: bestW,
      height: bestH,
      axisUx: bestUx,
      axisUy: bestUy,
      corners: corners,
    );
  }

  /// Mean probability inside the OBB (aligned with RapidOCR box_score_fast).
  static double _boxScoreFast({
    required Uint8List probMap,
    required int mapWidth,
    required int mapHeight,
    required List<Point2D> quad,
    required int minX,
    required int maxX,
    required int minY,
    required int maxY,
  }) {
    final int x0 = minX.clamp(0, mapWidth - 1);
    final int x1 = maxX.clamp(0, mapWidth - 1);
    final int y0 = minY.clamp(0, mapHeight - 1);
    final int y1 = maxY.clamp(0, mapHeight - 1);

    int sum = 0;
    int count = 0;
    for (int y = y0; y <= y1; y++) {
      final int rowOff = y * mapWidth;
      for (int x = x0; x <= x1; x++) {
        if (_pointInQuad(x.toDouble(), y.toDouble(), quad)) {
          sum += probMap[rowOff + x];
          count++;
        }
      }
    }
    if (count == 0) return 0.0;
    return (sum / count) / 255.0;
  }

  static bool _pointInQuad(double px, double py, List<Point2D> quad) {
    bool hasPos = false;
    bool hasNeg = false;
    for (int i = 0; i < 4; i++) {
      final Point2D a = quad[i];
      final Point2D b = quad[(i + 1) % 4];
      final double cross = (b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x);
      if (cross > 0) hasPos = true;
      if (cross < 0) hasNeg = true;
      if (hasPos && hasNeg) return false;
    }
    return true;
  }

  /// Order 4 points clockwise starting from top-left (x+y minimal).
  static List<Point2D> _orderClockwise(List<Point2D> pts) {
    final List<Point2D> byX = List<Point2D>.from(pts)
      ..sort((a, b) => a.x.compareTo(b.x));
    final List<Point2D> left = byX.sublist(0, 2)
      ..sort((a, b) => a.y.compareTo(b.y));
    final List<Point2D> right = byX.sublist(2, 4)
      ..sort((a, b) => a.y.compareTo(b.y));
    return <Point2D>[left[0], right[0], right[1], left[1]];
  }
}

class _Obb {
  const _Obb({
    required this.centerX,
    required this.centerY,
    required this.width,
    required this.height,
    required this.axisUx,
    required this.axisUy,
    required this.corners,
  });

  final double centerX;
  final double centerY;
  final double width;
  final double height;
  final double axisUx;
  final double axisUy;
  final List<Point2D> corners;
}
