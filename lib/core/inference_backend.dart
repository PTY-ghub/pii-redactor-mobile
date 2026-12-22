import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../bridge/native_bridge.dart';
import '../bridge/native_bridge.g.dart';
import 'inference_postproc/ctc_decoder.dart';
import 'inference_postproc/dbnet_postproc.dart';
import 'inference_postproc/yunet_postproc.dart';
import 'policy_constants.dart';
import 'types.dart';

/// Unified per-frame inference output returned by any [FrameInferenceBackend].
class FrameInferenceResult {
  const FrameInferenceResult({
    required this.tokens,
    required this.faceBoxes,
    required this.barcodeBoxes,
    this.usedFastFallback = false,
    this.elapsedMs = 0,
  });

  final List<OcrTextToken> tokens;
  final List<NormalizedRect> faceBoxes;
  final List<NormalizedRect> barcodeBoxes;
  final bool usedFastFallback;
  final int elapsedMs;
}

/// Platform-agnostic inference strategy decoupled from [NativeHostBridge].
abstract class FrameInferenceBackend {
  Future<FrameInferenceResult> inferFrame(FrameInfoDto frame);

  /// Resets any per-session circuit-breaker state (e.g., iOS Vision `forceFast`).
  void resetSession();

  /// Engine-calibrated low-confidence thresholds for `TilerMerger.evaluateRisks`.
  double get headerOcrConfMin => PolicyConstants.headerOcrConfMin;
  double get pageLowConfThreshold => PolicyConstants.pageLowConfThreshold;
  double get pageLowConfRatioMax => PolicyConstants.pageLowConfRatioMax;
}

/// Pure-core default no-op backend with zero native or test-double dependencies.
class NoopFrameInferenceBackend implements FrameInferenceBackend {
  const NoopFrameInferenceBackend();

  @override
  Future<FrameInferenceResult> inferFrame(FrameInfoDto frame) async {
    return const FrameInferenceResult(
      tokens: <OcrTextToken>[],
      faceBoxes: <NormalizedRect>[],
      barcodeBoxes: <NormalizedRect>[],
    );
  }

  @override
  void resetSession() {}

  @override
  double get headerOcrConfMin => PolicyConstants.headerOcrConfMin;

  @override
  double get pageLowConfThreshold => PolicyConstants.pageLowConfThreshold;

  @override
  double get pageLowConfRatioMax => PolicyConstants.pageLowConfRatioMax;
}

/// Android ONNX Runtime + zxing-cpp backend holding [OnnxInferenceHostApi].
class OnnxFrameInferenceBackend implements FrameInferenceBackend {
  OnnxFrameInferenceBackend({
    required this.api,
    required this.resolveModelsDir,
    this.dbNet = const DbNetPostProcessor(),
    this.yunet = const YunetPostProcessor(
      scoreThreshold: PolicyConstants.yunetScoreThresh,
      nmsThreshold: PolicyConstants.yunetNmsThresh,
    ),
  });

  final OnnxInferenceHostApi api;
  final Future<String> Function() resolveModelsDir;
  final DbNetPostProcessor dbNet;
  final YunetPostProcessor yunet;

  CtcDecoder? _ctcDecoder;

  Future<CtcDecoder> _loadCtcDecoder() async {
    if (_ctcDecoder != null) return _ctcDecoder!;
    final String modelsDir = await resolveModelsDir();
    final File keysFile = File('$modelsDir/ppocr_keys_v1.txt');
    if (await keysFile.exists()) {
      final String content = await keysFile.readAsString();
      _ctcDecoder = CtcDecoder.fromKeysFileContent(content);
      return _ctcDecoder!;
    }
    _ctcDecoder = CtcDecoder(const <String>[]);
    return _ctcDecoder!;
  }

  Future<T> _guard<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on PlatformException catch (e) {
      throw RedactionException(
        ErrorCode.fromNativeCode(e.code),
        nativeOsStatus: parseNativeOsStatus(e.details),
      );
    }
  }

  @override
  Future<FrameInferenceResult> inferFrame(FrameInfoDto frame) async {
    final Stopwatch sw = Stopwatch()..start();
    final CtcDecoder ctc = await _loadCtcDecoder();

    // 1. OCR Det + Pure-Dart DBNet postproc
    final DetProbMapDto prob = await _guard(
      () => api.runOcrDet(frame.frameHandle),
    );
    final List<DetBox> detBoxes = dbNet.decode(
      probMap: prob.probMap,
      mapWidth: prob.width,
      mapHeight: prob.height,
      resizedWidth: prob.resizedWidth,
      resizedHeight: prob.resizedHeight,
      srcWidth: prob.srcWidth,
      srcHeight: prob.srcHeight,
    );

    // 2. Native poly-to-poly crop + cls + rec in-place argmax + Pure-Dart CTC
    final List<OcrTextToken> tokens = <OcrTextToken>[];
    if (detBoxes.isNotEmpty) {
      final List<QuadDto> quads = detBoxes
          .map(
            (b) => QuadDto(
              points: Float64List.fromList(<double>[
                b.quad[0].x,
                b.quad[0].y,
                b.quad[1].x,
                b.quad[1].y,
                b.quad[2].x,
                b.quad[2].y,
                b.quad[3].x,
                b.quad[3].y,
              ]),
            ),
          )
          .toList(growable: false);
      final List<RecTokenRawDto> recRaws = await _guard(
        () => api.cropAndRunOcrClsRec(frame.frameHandle, quads),
      );

      for (final RecTokenRawDto raw in recRaws) {
        if (raw.quadIndex < 0 || raw.quadIndex >= detBoxes.length) continue;
        final List<Point2D> quad = detBoxes[raw.quadIndex].quad;
        final Float32List probs32 = Float32List.fromList(raw.maxProbs);
        final OcrRecResult decoded = ctc.decode(
          tokenIds: raw.tokenIds,
          maxProbs: probs32,
          quad: quad,
        );
        if (decoded.text.trim().isEmpty) continue;
        double minX = quad[0].x;
        double maxX = quad[0].x;
        double minY = quad[0].y;
        double maxY = quad[0].y;
        for (int i = 1; i < 4; i++) {
          minX = math.min(minX, quad[i].x);
          maxX = math.max(maxX, quad[i].x);
          minY = math.min(minY, quad[i].y);
          maxY = math.max(maxY, quad[i].y);
        }
        tokens.add(
          OcrTextToken(
            text: decoded.text,
            confidence: decoded.confidence,
            x0: minX,
            y0: minY,
            x1: maxX,
            y1: maxY,
            charBoxes: decoded.charBoxesPx
                .map(
                  (c) => CharSpanPx(
                    char: c.char,
                    x0: c.x0,
                    y0: c.y0,
                    x1: c.x1,
                    y1: c.y1,
                  ),
                )
                .toList(growable: false),
          ),
        );
      }
    }

    // 3. YuNet face detection
    final YunetRawOutputDto yunetRaw = await _guard(
      () => api.runYunetFace(frame.frameHandle),
    );
    final List<Float32List> tensors = yunetRaw.tensorsBytes
        .map((Uint8List bytes) {
          // Pigeon StandardMessageCodec slices may have non-4-byte offsetInBytes.
          final Uint8List aligned = (bytes.offsetInBytes & 3) == 0
              ? bytes
              : Uint8List.fromList(bytes);
          return aligned.buffer.asFloat32List(
            aligned.offsetInBytes,
            aligned.lengthInBytes ~/ 4,
          );
        })
        .toList(growable: false);
    final List<FaceBoxNormalized> facesRaw = yunet.decode(
      tensors: tensors,
      inputWidth: yunetRaw.inputWidth,
      inputHeight: yunetRaw.inputHeight,
    );
    final List<NormalizedRect> faces = facesRaw
        .map((f) => NormalizedRect(x0: f.x0, y0: f.y0, x1: f.x1, y1: f.y1))
        .toList(growable: false);

    // 4. zxing-cpp barcode scan
    final List<NormalizedBoxDto> rawBarcodes = await _guard(
      () => api.scanBarcodes(frame.frameHandle),
    );
    final List<NormalizedRect> barcodes = rawBarcodes
        .map((b) => NormalizedRect(x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1))
        .toList(growable: false);

    sw.stop();
    return FrameInferenceResult(
      tokens: tokens,
      faceBoxes: faces,
      barcodeBoxes: barcodes,
      usedFastFallback: false,
      elapsedMs: sw.elapsedMilliseconds,
    );
  }

  @override
  void resetSession() {}

  @override
  double get headerOcrConfMin => PolicyConstants.headerOcrConfMin;

  @override
  double get pageLowConfThreshold => PolicyConstants.pageLowConfThreshold;

  @override
  double get pageLowConfRatioMax => PolicyConstants.pageLowConfRatioMax;
}

/// iOS Apple Vision backend holding [VisionInferenceHostApi] with per-session
/// `.fast` circuit-breaker latching.
class VisionFrameInferenceBackend implements FrameInferenceBackend {
  VisionFrameInferenceBackend({required this.api});

  final VisionInferenceHostApi api;
  bool _forceFast = false;

  bool get forceFast => _forceFast;

  @override
  Future<FrameInferenceResult> inferFrame(FrameInfoDto frame) async {
    final VisionFrameResultDto dto;
    try {
      dto = await api.detectFrameWithVision(frame.frameHandle, _forceFast);
    } on PlatformException catch (e) {
      throw RedactionException(
        ErrorCode.fromNativeCode(e.code),
        nativeOsStatus: parseNativeOsStatus(e.details),
      );
    }

    if (dto.usedFastFallback) {
      _forceFast = true;
    }

    final List<OcrTextToken> tokens = <OcrTextToken>[];
    for (final VisionTextTokenDto t in dto.tokens) {
      final int utf16Len = t.text.length;
      final List<CharSpanPx> charBoxes;
      if (utf16Len > 0 && t.charBoxesFlat.length == 4 * utf16Len) {
        charBoxes = List<CharSpanPx>.generate(utf16Len, (int i) {
          final int base = i * 4;
          return CharSpanPx(
            char: t.text[i],
            x0: t.charBoxesFlat[base],
            y0: t.charBoxesFlat[base + 1],
            x1: t.charBoxesFlat[base + 2],
            y1: t.charBoxesFlat[base + 3],
          );
        }, growable: false);
      } else {
        charBoxes = const <CharSpanPx>[];
      }
      tokens.add(
        OcrTextToken(
          text: t.text,
          confidence: t.confidence,
          x0: t.x0,
          y0: t.y0,
          x1: t.x1,
          y1: t.y1,
          charBoxes: charBoxes,
        ),
      );
    }

    final List<NormalizedRect> faces = dto.faceBoxes
        .map((b) => NormalizedRect(x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1))
        .toList(growable: false);
    final List<NormalizedRect> barcodes = dto.barcodeBoxes
        .map((b) => NormalizedRect(x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1))
        .toList(growable: false);

    return FrameInferenceResult(
      tokens: tokens,
      faceBoxes: faces,
      barcodeBoxes: barcodes,
      usedFastFallback: dto.usedFastFallback,
      elapsedMs: dto.elapsedMs,
    );
  }

  @override
  void resetSession() {
    _forceFast = false;
  }

  @override
  double get headerOcrConfMin => PolicyConstants.visionHeaderOcrConfMin;

  @override
  double get pageLowConfThreshold => PolicyConstants.visionPageLowConfThreshold;

  @override
  double get pageLowConfRatioMax => PolicyConstants.visionPageLowConfRatioMax;
}

/// Deterministic test double for offline unit tests (supports delay gates & custom outputs).
class FakeFrameInferenceBackend implements FrameInferenceBackend {
  FakeFrameInferenceBackend({this.onInfer, FrameInferenceResult? fixedResult})
    : _fixedResult =
          fixedResult ??
          const FrameInferenceResult(
            tokens: <OcrTextToken>[],
            faceBoxes: <NormalizedRect>[],
            barcodeBoxes: <NormalizedRect>[],
          );

  final Future<FrameInferenceResult> Function(FrameInfoDto frame)? onInfer;
  final FrameInferenceResult _fixedResult;
  int callCount = 0;
  int resetCount = 0;

  @override
  Future<FrameInferenceResult> inferFrame(FrameInfoDto frame) async {
    callCount++;
    if (onInfer != null) {
      return onInfer!(frame);
    }
    return _fixedResult;
  }

  @override
  void resetSession() {
    resetCount++;
  }

  @override
  double get headerOcrConfMin => PolicyConstants.headerOcrConfMin;

  @override
  double get pageLowConfThreshold => PolicyConstants.pageLowConfThreshold;

  @override
  double get pageLowConfRatioMax => PolicyConstants.pageLowConfRatioMax;
}
