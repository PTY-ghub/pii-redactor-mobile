import 'dart:typed_data';

import 'dbnet_postproc.dart';

class CharBox {
  const CharBox({
    required this.char,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final String char;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
}

class OcrRecResult {
  const OcrRecResult({
    required this.text,
    required this.confidence,
    required this.charBoxesPx,
  });

  final String text;
  final double confidence;
  final List<CharBox> charBoxesPx;
}

/// Pure-Dart CTC greedy decoder for PP-OCRv4 recognition.
/// Consumes native in-place argmax outputs (tokenIds + maxProbs):
///   idx == 0        -> CTC blank
///   1..keys.length  -> keys[idx - 1] from ppocr_keys_v1.txt
///   keys.length + 1 -> ' ' (use_space_char = true)
class CtcDecoder {
  CtcDecoder(List<String> keys) : _dict = List<String>.unmodifiable(keys);

  factory CtcDecoder.fromKeysFileContent(String content) {
    final List<String> lines = content
        .split(RegExp(r'\r?\n'))
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    return CtcDecoder(lines);
  }

  final List<String> _dict;

  int get vocabSize => _dict.length;

  OcrRecResult decode({
    required Int32List tokenIds,
    required Float32List maxProbs,
    required List<Point2D> quad,
  }) {
    final int tSteps = tokenIds.length;
    if (tSteps == 0 || maxProbs.length < tSteps) {
      return const OcrRecResult(text: '', confidence: 0.0, charBoxesPx: []);
    }

    final StringBuffer sb = StringBuffer();
    final List<int> keptSteps = <int>[];
    final List<String> keptChars = <String>[];
    double probSum = 0.0;

    final int spaceIdx = _dict.length + 1;
    int prevIdx = -1;

    for (int t = 0; t < tSteps; t++) {
      final int idx = tokenIds[t];
      if (idx == 0 || idx == prevIdx) {
        prevIdx = idx;
        continue;
      }
      prevIdx = idx;

      String? ch;
      if (idx >= 1 && idx <= _dict.length) {
        ch = _dict[idx - 1];
      } else if (idx == spaceIdx) {
        ch = ' ';
      }

      if (ch != null) {
        sb.write(ch);
        keptChars.add(ch);
        keptSteps.add(t);
        probSum += maxProbs[t];
      }
    }

    if (keptChars.isEmpty) {
      return const OcrRecResult(text: '', confidence: 0.0, charBoxesPx: []);
    }

    final double avgConf = probSum / keptChars.length;
    final List<CharBox> charBoxes = _interpolateCharBoxes(
      quad: quad,
      chars: keptChars,
      steps: keptSteps,
      totalSteps: tSteps,
    );

    return OcrRecResult(
      text: sb.toString(),
      confidence: avgConf,
      charBoxesPx: charBoxes,
    );
  }

  static List<CharBox> _interpolateCharBoxes({
    required List<Point2D> quad,
    required List<String> chars,
    required List<int> steps,
    required int totalSteps,
  }) {
    if (quad.length != 4 || totalSteps <= 0) return const [];

    double minX = quad[0].x;
    double maxX = quad[0].x;
    double minY = quad[0].y;
    double maxY = quad[0].y;
    for (int i = 1; i < 4; i++) {
      if (quad[i].x < minX) minX = quad[i].x;
      if (quad[i].x > maxX) maxX = quad[i].x;
      if (quad[i].y < minY) minY = quad[i].y;
      if (quad[i].y > maxY) maxY = quad[i].y;
    }

    final double w = maxX - minX;
    final double h = maxY - minY;
    final bool isVertical = h >= w * 1.5;

    final List<CharBox> out = <CharBox>[];
    final double avgStep = (chars.length >= 2)
        ? (steps.last - steps.first) / (chars.length - 1)
        : (totalSteps / 2.0).clamp(1.0, 4.0);
    final double halfStep = (avgStep * 0.58).clamp(0.5, totalSteps.toDouble());

    for (int i = 0; i < chars.length; i++) {
      // Center each character tightly around its CTC spike using neighbor midpoints
      // and symmetric half-step bounds at ends so DBNet unclip margins are not absorbed.
      final double startStep = (i == 0)
          ? (steps[i] - halfStep).clamp(0.0, totalSteps.toDouble())
          : (steps[i - 1] + steps[i]) * 0.5;
      final double endStep = (i + 1 < chars.length)
          ? (steps[i] + steps[i + 1]) * 0.5
          : (steps[i] + halfStep).clamp(startStep, totalSteps.toDouble());
      final double s0 = (startStep / totalSteps).clamp(0.0, 1.0);
      final double s1 = (endStep / totalSteps).clamp(s0, 1.0);

      if (isVertical) {
        out.add(
          CharBox(
            char: chars[i],
            x0: minX,
            y0: minY + h * s0,
            x1: maxX,
            y1: minY + h * s1,
          ),
        );
      } else {
        out.add(
          CharBox(
            char: chars[i],
            x0: minX + w * s0,
            y0: minY,
            x1: minX + w * s1,
            y1: maxY,
          ),
        );
      }
    }
    return out;
  }
}
