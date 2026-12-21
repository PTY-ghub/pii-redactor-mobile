import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/core/inference_postproc/ctc_decoder.dart';
import 'package:pii_redactor_mobile/core/inference_postproc/dbnet_postproc.dart';
import 'package:pii_redactor_mobile/core/inference_postproc/yunet_postproc.dart';

void main() {
  test('DbNetPostProcessor extracts and unclips rectangular text block', () {
    const int w = 64;
    const int h = 64;
    final Uint8List prob = Uint8List(w * h);
    for (int y = 20; y < 32; y++) {
      for (int x = 10; x < 50; x++) {
        prob[y * w + x] = 240;
      }
    }
    const DbNetPostProcessor proc = DbNetPostProcessor();
    final List<DetBox> boxes = proc.decode(
      probMap: prob,
      mapWidth: w,
      mapHeight: h,
      resizedWidth: w,
      resizedHeight: h,
      srcWidth: 128,
      srcHeight: 128,
    );
    expect(boxes.length, 1);
    expect(boxes.first.score, greaterThan(0.8));
    expect(boxes.first.quad.length, 4);
  });

  test('CtcDecoder deduplicates tokens and maps space char', () {
    final CtcDecoder dec = CtcDecoder(<String>['A', 'B', '1', '2']);
    final OcrRecResult res = dec.decode(
      tokenIds: Int32List.fromList(<int>[0, 1, 1, 0, 5, 3, 4, 4, 0]),
      maxProbs: Float32List.fromList(<double>[
        0.9,
        0.95,
        0.92,
        0.9,
        0.88,
        0.99,
        0.97,
        0.96,
        0.9,
      ]),
      quad: const <Point2D>[
        Point2D(0, 0),
        Point2D(100, 0),
        Point2D(100, 20),
        Point2D(0, 20),
      ],
    );
    expect(res.text, 'A 12');
    expect(res.charBoxesPx.length, 4);
    expect(res.confidence, greaterThan(0.9));
  });

  test(
    'YunetPostProcessor decodes multi-scale face candidate and applies NMS',
    () {
      const int inW = 64;
      const int inH = 64;
      // Stride 8 -> 8x8=64 cells, stride 16 -> 4x4=16 cells, stride 32 -> 2x2=4 cells.
      final Float32List cls8 = Float32List(64);
      final Float32List obj8 = Float32List(64);
      final Float32List bbox8 = Float32List(64 * 4);
      // Place one strong face at (r=4, c=4) -> idx = 36
      cls8[36] = 0.95;
      obj8[36] = 0.90;
      bbox8[36 * 4 + 0] = 0.0;
      bbox8[36 * 4 + 1] = 0.0;
      bbox8[36 * 4 + 2] = 0.7; // exp(0.7)*8 ~= 16 px
      bbox8[36 * 4 + 3] = 0.7;

      final List<Float32List> tensors = <Float32List>[
        cls8,
        Float32List(16),
        Float32List(4),
        obj8,
        Float32List(16),
        Float32List(4),
        bbox8,
        Float32List(16 * 4),
        Float32List(4 * 4),
      ];

      const YunetPostProcessor proc = YunetPostProcessor();
      final List<FaceBoxNormalized> faces = proc.decode(
        tensors: tensors,
        inputWidth: inW,
        inputHeight: inH,
      );
      expect(faces.length, 1);
      expect(faces.first.score, greaterThan(0.75));
      expect(faces.first.x0, greaterThan(0.2));
      expect(faces.first.x1, lessThan(0.8));
    },
  );
}
