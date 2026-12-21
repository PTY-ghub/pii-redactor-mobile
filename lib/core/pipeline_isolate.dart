import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../bridge/native_bridge.dart';
import '../bridge/native_bridge.g.dart';
import 'box_normalizer.dart';
import 'detectors/chat_layout_detector.dart';
import 'detectors/form_anchor_detector.dart';
import 'detectors/regex_detector.dart';
import 'detectors/wordlist_detector.dart';
import 'inference_postproc/ctc_decoder.dart';
import 'inference_postproc/dbnet_postproc.dart';
import 'inference_postproc/yunet_postproc.dart';
import 'policy_constants.dart';
import 'tiler_merger.dart';
import 'types.dart';
import 'vault/vault_repository.dart';

class PageAnalysisOutput {
  const PageAnalysisOutput({
    required this.tokens,
    required this.faceBoxes,
    required this.barcodeBoxes,
    required this.masks,
    required this.suspects,
    required this.effectiveMode,
    required this.autoActivatedChat,
    required this.frameWidth,
    required this.frameHeight,
    this.chatProxyRgb,
  });

  final List<OcrTextToken> tokens;
  final List<NormalizedRect> faceBoxes;
  final List<NormalizedRect> barcodeBoxes;
  final List<MaskRegion> masks;
  final List<SuspectRegion> suspects;
  final RedactionMode effectiveMode;
  final bool autoActivatedChat;
  final int frameWidth;
  final int frameHeight;
  final ProxyRgbImage? chatProxyRgb;
}

/// Core detection pipeline combining native ONNX/ZXing inference with
/// 100% shared pure-Dart post-processing and Phase 1 detectors.
class DetectionPipeline {
  DetectionPipeline({
    required this.bridge,
    this.dbNet = const DbNetPostProcessor(),
    this.yunet = const YunetPostProcessor(
      scoreThreshold: PolicyConstants.yunetScoreThresh,
      nmsThreshold: PolicyConstants.yunetNmsThresh,
    ),
    this.regexDetector = const RegexDetector(),
    this.wordlistDetector = const WordlistDetector(),
    this.formAnchorDetector = const FormAnchorDetector(),
    this.chatLayoutDetector = const ChatLayoutDetector(),
    this.boxNormalizer = const BoxNormalizer(),
    this.tilerMerger = const TilerMerger(),
  });

  final NativeHostBridge bridge;
  final DbNetPostProcessor dbNet;
  final YunetPostProcessor yunet;
  final RegexDetector regexDetector;
  final WordlistDetector wordlistDetector;
  final FormAnchorDetector formAnchorDetector;
  final ChatLayoutDetector chatLayoutDetector;
  final BoxNormalizer boxNormalizer;
  final TilerMerger tilerMerger;

  CtcDecoder? _ctcDecoder;

  /// Ensures background isolate can invoke Pigeon host channels.
  static void ensureBackgroundChannelInitialized(RootIsolateToken? token) {
    if (token != null) {
      BackgroundIsolateBinaryMessenger.ensureInitialized(token);
    }
  }

  Future<CtcDecoder> _loadCtcDecoder() async {
    if (_ctcDecoder != null) return _ctcDecoder!;
    final paths = await bridge.getRuntimePaths();
    final File keysFile = File('${paths.modelsDir}/ppocr_keys_v1.txt');
    if (await keysFile.exists()) {
      final String content = await keysFile.readAsString();
      _ctcDecoder = CtcDecoder.fromKeysFileContent(content);
      return _ctcDecoder!;
    }
    _ctcDecoder = CtcDecoder(const <String>[]);
    return _ctcDecoder!;
  }

  /// Runs inference on one page (or tiled slices for tall screenshots H/W > 2.5).
  Future<PageAnalysisOutput> analyzePage({
    required MediaHeader header,
    required int pageIndex,
    required VaultData vault,
    required RedactionMode requestedMode,
    bool Function()? isCancelled,
  }) async {
    final CtcDecoder ctc = await _loadCtcDecoder();

    if (header.isLongImage) {
      return _analyzeTiledLongImage(
        header: header,
        ctc: ctc,
        vault: vault,
        requestedMode: requestedMode,
        isCancelled: isCancelled,
      );
    }

    final FrameInfoDto frame = await bridge.decodeInferenceFrame(
      header.sourceHandle,
      pageIndex: pageIndex,
      maxLongEdge: PolicyConstants.standardInferenceMaxSide,
    );

    try {
      if (isCancelled?.call() ?? false) {
        return PageAnalysisOutput(
          tokens: const <OcrTextToken>[],
          faceBoxes: const <NormalizedRect>[],
          barcodeBoxes: const <NormalizedRect>[],
          masks: const <MaskRegion>[],
          suspects: const <SuspectRegion>[],
          effectiveMode: RedactionMode.document,
          autoActivatedChat: false,
          frameWidth: frame.width,
          frameHeight: frame.height,
        );
      }

      final ({
        List<OcrTextToken> tokens,
        List<NormalizedRect> faces,
        List<NormalizedRect> barcodes,
        ProxyRgbImage? proxyRgb,
      })
      raw = await _runSingleFrameInference(frame, ctc);

      return applyRules(
        tokens: raw.tokens,
        faceBoxes: raw.faces,
        barcodeBoxes: raw.barcodes,
        imageWidth: frame.width.toDouble(),
        imageHeight: frame.height.toDouble(),
        hasCameraExif: header.hasCameraExif,
        requestedMode: requestedMode,
        vault: vault,
        chatProxyRgb: raw.proxyRgb,
      );
    } finally {
      await bridge.releaseFrame(frame.frameHandle);
    }
  }

  Future<PageAnalysisOutput> _analyzeTiledLongImage({
    required MediaHeader header,
    required CtcDecoder ctc,
    required VaultData vault,
    required RedactionMode requestedMode,
    bool Function()? isCancelled,
  }) async {
    final int fullW = header.width;
    final int fullH = header.height;
    const int tileH = PolicyConstants.tileMaxHeight;
    const int overlap = PolicyConstants.tileOverlap;
    const int step = tileH - overlap;

    final List<OcrTextToken> allTokens = <OcrTextToken>[];
    final List<NormalizedRect> allFaces = <NormalizedRect>[];
    final List<NormalizedRect> allBarcodes = <NormalizedRect>[];

    for (int top = 0; top < fullH; top += step) {
      if (isCancelled?.call() ?? false) break;
      final int curH = math.min(tileH, fullH - top);
      final FrameInfoDto frame = await bridge.decodeInferenceFrame(
        header.sourceHandle,
        pageIndex: 0,
        maxLongEdge: PolicyConstants.tileMaxHeight,
        cropTop: top,
        cropHeight: curH,
      );
      try {
        final ({
          List<OcrTextToken> tokens,
          List<NormalizedRect> faces,
          List<NormalizedRect> barcodes,
          ProxyRgbImage? proxyRgb,
        })
        tileOut = await _runSingleFrameInference(
          frame,
          ctc,
          extractProxy: false,
        );

        final double scaleX = fullW / math.max(1, frame.width);
        final double scaleY = curH / math.max(1, frame.height);

        for (final OcrTextToken t in tileOut.tokens) {
          allTokens.add(
            OcrTextToken(
              text: t.text,
              confidence: t.confidence,
              x0: t.x0 * scaleX,
              y0: top + t.y0 * scaleY,
              x1: t.x1 * scaleX,
              y1: top + t.y1 * scaleY,
              charBoxes: t.charBoxes
                  .map(
                    (c) => CharSpanPx(
                      char: c.char,
                      x0: c.x0 * scaleX,
                      y0: top + c.y0 * scaleY,
                      x1: c.x1 * scaleX,
                      y1: top + c.y1 * scaleY,
                    ),
                  )
                  .toList(growable: false),
            ),
          );
        }

        for (final NormalizedRect f in tileOut.faces) {
          allFaces.add(
            NormalizedRect(
              x0: f.x0,
              y0: (top + f.y0 * curH) / fullH,
              x1: f.x1,
              y1: (top + f.y1 * curH) / fullH,
            ).clampUnit(),
          );
        }

        for (final NormalizedRect b in tileOut.barcodes) {
          allBarcodes.add(
            NormalizedRect(
              x0: b.x0,
              y0: (top + b.y0 * curH) / fullH,
              x1: b.x1,
              y1: (top + b.y1 * curH) / fullH,
            ).clampUnit(),
          );
        }
      } finally {
        await bridge.releaseFrame(frame.frameHandle);
      }

      if (top + curH >= fullH) break;
    }

    // Extract a single compact low-res RGB proxy of the full tall image for
    // desktop-aligned chat layout detection (avatars, bubbles, group nicknames).
    ProxyRgbImage? longProxy;
    if (!(isCancelled?.call() ?? false)) {
      try {
        final FrameInfoDto proxyFrame = await bridge.decodeInferenceFrame(
          header.sourceHandle,
          pageIndex: 0,
          maxLongEdge: 1600,
        );
        try {
          longProxy = await bridge.extractFrameProxyRgb(
            proxyFrame.frameHandle,
            maxWidth: 240,
          );
        } finally {
          await bridge.releaseFrame(proxyFrame.frameHandle);
        }
      } catch (_) {}
    }

    final PageAnalysisOutput output = applyRules(
      tokens: allTokens,
      faceBoxes: allFaces,
      barcodeBoxes: allBarcodes,
      imageWidth: fullW.toDouble(),
      imageHeight: fullH.toDouble(),
      hasCameraExif: header.hasCameraExif,
      requestedMode: requestedMode,
      vault: vault,
      chatProxyRgb: longProxy,
    );

    return PageAnalysisOutput(
      tokens: output.tokens,
      faceBoxes: output.faceBoxes,
      barcodeBoxes: output.barcodeBoxes,
      masks: tilerMerger.deduplicateMasks(output.masks),
      suspects: output.suspects,
      effectiveMode: output.effectiveMode,
      autoActivatedChat: output.autoActivatedChat,
      frameWidth: fullW,
      frameHeight: fullH,
    );
  }

  Future<
    ({
      List<OcrTextToken> tokens,
      List<NormalizedRect> faces,
      List<NormalizedRect> barcodes,
      ProxyRgbImage? proxyRgb,
    })
  >
  _runSingleFrameInference(
    FrameInfoDto frame,
    CtcDecoder ctc, {
    bool extractProxy = true,
  }) async {
    // 1. OCR Det + Pure-Dart DBNet postproc
    final DetProbMapDto prob = await bridge.runOcrDet(frame.frameHandle);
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
      final List<RecTokenRawDto> recRaws = await bridge.cropAndRunOcrClsRec(
        frame.frameHandle,
        quads,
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
    final YunetRawOutputDto yunetRaw = await bridge.runYunetFace(
      frame.frameHandle,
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
    final List<NormalizedRect> barcodes = await bridge.scanBarcodes(
      frame.frameHandle,
    );

    // 5. Low-res RGB proxy for desktop-aligned chat UI layout detection (~240px wide)
    final ProxyRgbImage? proxyRgb = extractProxy
        ? await bridge.extractFrameProxyRgb(frame.frameHandle, maxWidth: 240)
        : null;

    return (
      tokens: tokens,
      faces: faces,
      barcodes: barcodes,
      proxyRgb: proxyRgb,
    );
  }

  /// Pure-Dart rule recomputation (< 200 ms) used both after inference and on
  /// interactive mode switches / allowlist updates.
  PageAnalysisOutput applyRules({
    required List<OcrTextToken> tokens,
    required List<NormalizedRect> faceBoxes,
    required List<NormalizedRect> barcodeBoxes,
    required double imageWidth,
    required double imageHeight,
    required bool hasCameraExif,
    required RedactionMode requestedMode,
    required VaultData vault,
    Set<String> removedAutoKeys = const <String>{},
    List<MaskRegion> preservedManualMasks = const <MaskRegion>[],
    bool isBlankPage = false,
    ProxyRgbImage? chatProxyRgb,
  }) {
    final List<RawDetectionBox> rawBoxes = <RawDetectionBox>[];

    // 1. RegexDetector (6 strong formats + cross-token merge + contextual label)
    final List<RawDetectionBox> regexHits = regexDetector.detect(tokens);
    // Filter out regex hits whose matchedText is explicitly allowlisted
    final Set<String> allowLower = vault.allowlist
        .map((w) => w.trim().toLowerCase())
        .toSet();
    for (final RawDetectionBox box in regexHits) {
      final String? txt = box.matchedText?.trim().toLowerCase();
      if (txt != null && allowLower.contains(txt)) continue;
      rawBoxes.add(box);
    }

    // 2. WordlistDetector
    rawBoxes.addAll(
      wordlistDetector.detect(
        tokens: tokens,
        customWords: vault.customWords,
        allowlist: vault.allowlist,
      ),
    );

    // 3. FormAnchorDetector
    final FormAnchorResult formRes = formAnchorDetector.detect(
      tokens: tokens,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );
    for (final RawDetectionBox box in formRes.boxes) {
      final String? txt = box.matchedText?.trim().toLowerCase();
      if (txt != null && allowLower.contains(txt)) continue;
      rawBoxes.add(box);
    }

    // 4. ChatLayoutDetector
    final ChatLayoutDecision chatDecision = chatLayoutDetector.analyze(
      tokens: tokens,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      hasCameraExif: hasCameraExif,
      requestedMode: requestedMode,
      proxyRgb: chatProxyRgb,
    );
    rawBoxes.addAll(chatDecision.boxes);

    final List<MaskRegion> normalizedAuto = boxNormalizer.normalize(
      rawBoxes: rawBoxes,
      faceBoxes: faceBoxes,
      barcodeBoxes: barcodeBoxes,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      removedAutoKeys: removedAutoKeys,
    );

    final List<MaskRegion> mergedMasks = <MaskRegion>[
      ...normalizedAuto,
      ...preservedManualMasks,
    ];

    final List<SuspectRegion> suspects = tilerMerger.evaluateRisks(
      tokens: tokens,
      activeMasks: mergedMasks.where((m) => !m.removed).toList(growable: false),
      unredactedStrongAnchors: formRes.unredactedStrongAnchors,
      suspectedWeakChat: chatDecision.suspectedWeakChat,
      isBlankPage: isBlankPage,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
    );

    final RedactionMode effectiveMode = chatDecision.shouldActivateChat
        ? RedactionMode.chat
        : RedactionMode.document;

    return PageAnalysisOutput(
      tokens: tokens,
      faceBoxes: faceBoxes,
      barcodeBoxes: barcodeBoxes,
      masks: mergedMasks,
      suspects: suspects,
      effectiveMode: effectiveMode,
      autoActivatedChat:
          requestedMode == RedactionMode.auto &&
          chatDecision.shouldActivateChat,
      frameWidth: imageWidth.round(),
      frameHeight: imageHeight.round(),
      chatProxyRgb: chatProxyRgb,
    );
  }
}
