import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pii_redactor_mobile/core/inference_postproc/ctc_decoder.dart';
import 'package:pii_redactor_mobile/core/inference_postproc/dbnet_postproc.dart';
import 'package:pii_redactor_mobile/core/inference_postproc/yunet_postproc.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('Usage: dart run tool/phase0_postproc_cli.dart <request.json>');
    exit(2);
  }
  final Map<String, dynamic> req =
      jsonDecode(File(args[0]).readAsStringSync()) as Map<String, dynamic>;
  final String mode = req['mode'] as String;

  if (mode == 'dbnet') {
    final Uint8List probMap = File(req['probMapPath'] as String).readAsBytesSync();
    final DbNetPostProcessor proc = DbNetPostProcessor(
      thresh: (req['thresh'] as num?)?.toDouble() ?? 0.3,
      boxThresh: (req['boxThresh'] as num?)?.toDouble() ?? 0.6,
      unclipRatio: (req['unclipRatio'] as num?)?.toDouble() ?? 1.5,
    );
    final Stopwatch sw = Stopwatch()..start();
    final List<DetBox> boxes = proc.decode(
      probMap: probMap,
      mapWidth: req['mapWidth'] as int,
      mapHeight: req['mapHeight'] as int,
      resizedWidth: req['resizedWidth'] as int,
      resizedHeight: req['resizedHeight'] as int,
      srcWidth: req['srcWidth'] as int,
      srcHeight: req['srcHeight'] as int,
    );
    sw.stop();
    stdout.writeln(
      jsonEncode({
        'elapsedMs': sw.elapsedMicroseconds / 1000.0,
        'boxes': boxes
            .map(
              (b) => {
                'score': b.score,
                'quad': b.quad.map((p) => [p.x, p.y]).toList(),
              },
            )
            .toList(),
      }),
    );
    return;
  }

  if (mode == 'ctc') {
    final String keysContent = File(req['keysPath'] as String).readAsStringSync();
    final CtcDecoder decoder = CtcDecoder.fromKeysFileContent(keysContent);
    final List<dynamic> items = req['items'] as List<dynamic>;
    final Stopwatch sw = Stopwatch()..start();
    final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];
    for (final dynamic raw in items) {
      final Map<String, dynamic> m = raw as Map<String, dynamic>;
      final Int32List tokenIds = Int32List.fromList(
        (m['tokenIds'] as List<dynamic>).map((e) => (e as num).toInt()).toList(),
      );
      final Float32List maxProbs = Float32List.fromList(
        (m['maxProbs'] as List<dynamic>).map((e) => (e as num).toDouble()).toList(),
      );
      final List<Point2D> quad = (m['quad'] as List<dynamic>)
          .map(
            (pt) => Point2D(
              ((pt as List<dynamic>)[0] as num).toDouble(),
              (pt[1] as num).toDouble(),
            ),
          )
          .toList();
      final OcrRecResult res = decoder.decode(
        tokenIds: tokenIds,
        maxProbs: maxProbs,
        quad: quad,
      );
      out.add({
        'text': res.text,
        'confidence': res.confidence,
        'charCount': res.charBoxesPx.length,
      });
    }
    sw.stop();
    stdout.writeln(
      jsonEncode({
        'elapsedMs': sw.elapsedMicroseconds / 1000.0,
        'results': out,
      }),
    );
    return;
  }

  if (mode == 'yunet') {
    final List<String> paths = (req['tensorPaths'] as List<dynamic>).cast<String>();
    final List<Float32List> tensors = paths.map((p) {
      final Uint8List bytes = File(p).readAsBytesSync();
      return bytes.buffer.asFloat32List(bytes.offsetInBytes, bytes.lengthInBytes ~/ 4);
    }).toList();
    const YunetPostProcessor proc = YunetPostProcessor();
    final Stopwatch sw = Stopwatch()..start();
    final List<FaceBoxNormalized> faces = proc.decode(
      tensors: tensors,
      inputWidth: req['inputWidth'] as int,
      inputHeight: req['inputHeight'] as int,
    );
    sw.stop();
    stdout.writeln(
      jsonEncode({
        'elapsedMs': sw.elapsedMicroseconds / 1000.0,
        'faces': faces
            .map(
              (f) => {
                'x0': f.x0,
                'y0': f.y0,
                'x1': f.x1,
                'y1': f.y1,
                'score': f.score,
              },
            )
            .toList(),
      }),
    );
    return;
  }

  stderr.writeln('Unknown mode: $mode');
  exit(2);
}
