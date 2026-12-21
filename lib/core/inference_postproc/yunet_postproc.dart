import 'dart:math' as math;
import 'dart:typed_data';

class FaceBoxNormalized {
  const FaceBoxNormalized({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.score,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final double score;
}

/// Pure-Dart YuNet (face_detection_yunet_2023mar.onnx) 12-output decoder.
/// Matches desktop v1.2 baseline: score >= 0.75, nms <= 0.3.
class YunetPostProcessor {
  const YunetPostProcessor({
    this.scoreThreshold = 0.75,
    this.nmsThreshold = 0.3,
    this.topK = 5000,
  });

  final double scoreThreshold;
  final double nmsThreshold;
  final int topK;

  static const List<int> _strides = <int>[8, 16, 32];

  /// [tensors] must contain 12 Float32Lists in YuNet output order:
  ///   0..2: cls_8, cls_16, cls_32
  ///   3..5: obj_8, obj_16, obj_32
  ///   6..8: bbox_8, bbox_16, bbox_32
  ///   9..11: kps_8, kps_16, kps_32
  List<FaceBoxNormalized> decode({
    required List<Float32List> tensors,
    required int inputWidth,
    required int inputHeight,
    int? paddedWidth,
    int? paddedHeight,
  }) {
    if (tensors.length < 9 || inputWidth <= 0 || inputHeight <= 0) {
      return const [];
    }

    int padW = paddedWidth ?? ((inputWidth + 31) ~/ 32) * 32;
    int padH = paddedHeight ?? ((inputHeight + 31) ~/ 32) * 32;
    // Detect static 640x640 YuNet ONNX outputs (cls_8=6400, cls_16=1600, cls_32=400).
    if (paddedWidth == null &&
        paddedHeight == null &&
        tensors[0].length == 6400 &&
        tensors[1].length == 1600 &&
        tensors[2].length == 400) {
      padW = 640;
      padH = 640;
    }

    final List<FaceBoxNormalized> candidates = <FaceBoxNormalized>[];

    for (int sIdx = 0; sIdx < _strides.length; sIdx++) {
      final int stride = _strides[sIdx];
      final int cols = padW ~/ stride;
      final int rows = padH ~/ stride;

      final Float32List cls = tensors[sIdx];
      final Float32List obj = tensors[sIdx + 3];
      final Float32List bbox = tensors[sIdx + 6];

      final int numCells = rows * cols;
      if (cls.length < numCells ||
          obj.length < numCells ||
          bbox.length < numCells * 4) {
        continue;
      }

      for (int r = 0; r < rows; r++) {
        for (int c = 0; c < cols; c++) {
          final int idx = r * cols + c;
          final double cScore = cls[idx].clamp(0.0, 1.0);
          final double oScore = obj[idx].clamp(0.0, 1.0);
          final double score = math.sqrt(cScore * oScore);
          if (score < scoreThreshold) continue;

          final int bOff = idx * 4;
          final double cx = (c + bbox[bOff]) * stride;
          final double cy = (r + bbox[bOff + 1]) * stride;
          final double bw = math.exp(bbox[bOff + 2]) * stride;
          final double bh = math.exp(bbox[bOff + 3]) * stride;

          final double x0 = ((cx - bw * 0.5) / inputWidth).clamp(0.0, 1.0);
          final double y0 = ((cy - bh * 0.5) / inputHeight).clamp(0.0, 1.0);
          final double x1 = ((cx + bw * 0.5) / inputWidth).clamp(0.0, 1.0);
          final double y1 = ((cy + bh * 0.5) / inputHeight).clamp(0.0, 1.0);

          if (x1 > x0 && y1 > y0) {
            candidates.add(
              FaceBoxNormalized(x0: x0, y0: y0, x1: x1, y1: y1, score: score),
            );
          }
        }
      }
    }

    if (candidates.isEmpty) return const [];

    candidates.sort((a, b) => b.score.compareTo(a.score));
    final List<FaceBoxNormalized> limited = candidates.length > topK
        ? candidates.sublist(0, topK)
        : candidates;

    return _nms(limited, nmsThreshold);
  }

  static List<FaceBoxNormalized> _nms(
    List<FaceBoxNormalized> boxes,
    double iouThresh,
  ) {
    final List<FaceBoxNormalized> kept = <FaceBoxNormalized>[];
    final List<bool> suppressed = List<bool>.filled(boxes.length, false);

    for (int i = 0; i < boxes.length; i++) {
      if (suppressed[i]) continue;
      final FaceBoxNormalized a = boxes[i];
      kept.add(a);
      for (int j = i + 1; j < boxes.length; j++) {
        if (suppressed[j]) continue;
        if (_iou(a, boxes[j]) > iouThresh) {
          suppressed[j] = true;
        }
      }
    }
    return kept;
  }

  static double _iou(FaceBoxNormalized a, FaceBoxNormalized b) {
    final double ix0 = math.max(a.x0, b.x0);
    final double iy0 = math.max(a.y0, b.y0);
    final double ix1 = math.min(a.x1, b.x1);
    final double iy1 = math.min(a.y1, b.y1);
    final double iw = math.max(0.0, ix1 - ix0);
    final double ih = math.max(0.0, iy1 - iy0);
    final double inter = iw * ih;
    if (inter <= 0.0) return 0.0;
    final double areaA = (a.x1 - a.x0) * (a.y1 - a.y0);
    final double areaB = (b.x1 - b.x0) * (b.y1 - b.y0);
    final double union = areaA + areaB - inter;
    return union <= 0.0 ? 0.0 : inter / union;
  }
}
