import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../bridge/native_bridge.dart';
import '../bridge/native_bridge.g.dart';
import 'box_normalizer.dart';
import 'detectors/chat_layout_detector.dart';
import 'detectors/form_anchor_detector.dart';
import 'detectors/regex_detector.dart';
import 'detectors/wordlist_detector.dart';
import 'inference_backend.dart';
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
    this.tileCount = 1,
    this.fastFallbackCount = 0,
    this.inferenceMs = 0,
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
  final int tileCount;
  final int fastFallbackCount;
  final int inferenceMs;
}

/// Core detection pipeline combining a pluggable [FrameInferenceBackend]
/// (Android ONNX / iOS Apple Vision / pure-core Noop) with 100% shared pure-Dart detectors.
class DetectionPipeline {
  DetectionPipeline({
    required this.bridge,
    FrameInferenceBackend? inferenceBackend,
    this.regexDetector = const RegexDetector(),
    this.wordlistDetector = const WordlistDetector(),
    this.formAnchorDetector = const FormAnchorDetector(),
    this.chatLayoutDetector = const ChatLayoutDetector(),
    this.boxNormalizer = const BoxNormalizer(),
    this.tilerMerger = const TilerMerger(),
  }) : inferenceBackend = inferenceBackend ?? const NoopFrameInferenceBackend();

  final NativeHostBridge bridge;
  final FrameInferenceBackend inferenceBackend;
  final RegexDetector regexDetector;
  final WordlistDetector wordlistDetector;
  final FormAnchorDetector formAnchorDetector;
  final ChatLayoutDetector chatLayoutDetector;
  final BoxNormalizer boxNormalizer;
  final TilerMerger tilerMerger;

  /// Ensures background isolate can invoke Pigeon host channels.
  static void ensureBackgroundChannelInitialized(RootIsolateToken? token) {
    if (token != null) {
      BackgroundIsolateBinaryMessenger.ensureInitialized(token);
    }
  }

  /// Runs inference on one page (or tiled slices for tall screenshots H/W > 2.5).
  Future<PageAnalysisOutput> analyzePage({
    required MediaHeader header,
    required int pageIndex,
    required VaultData vault,
    required RedactionMode requestedMode,
    bool Function()? isCancelled,
  }) async {
    if (header.isLongImage) {
      return _analyzeTiledLongImage(
        header: header,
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
          tileCount: 0,
          fastFallbackCount: 0,
          inferenceMs: 0,
        );
      }

      final FrameInferenceResult raw = await inferenceBackend.inferFrame(frame);
      final ProxyRgbImage? proxyRgb = await bridge.extractFrameProxyRgb(
        frame.frameHandle,
        maxWidth: 240,
      );

      final PageAnalysisOutput output = applyRules(
        tokens: raw.tokens,
        faceBoxes: raw.faceBoxes,
        barcodeBoxes: raw.barcodeBoxes,
        imageWidth: frame.width.toDouble(),
        imageHeight: frame.height.toDouble(),
        hasCameraExif: header.hasCameraExif,
        requestedMode: requestedMode,
        vault: vault,
        chatProxyRgb: proxyRgb,
        sourcePixelWidth: header.width,
      );

      return PageAnalysisOutput(
        tokens: output.tokens,
        faceBoxes: output.faceBoxes,
        barcodeBoxes: output.barcodeBoxes,
        masks: output.masks,
        suspects: output.suspects,
        effectiveMode: output.effectiveMode,
        autoActivatedChat: output.autoActivatedChat,
        frameWidth: output.frameWidth,
        frameHeight: output.frameHeight,
        chatProxyRgb: output.chatProxyRgb,
        tileCount: 1,
        fastFallbackCount: raw.usedFastFallback ? 1 : 0,
        inferenceMs: raw.elapsedMs,
      );
    } finally {
      await bridge.releaseFrame(frame.frameHandle);
    }
  }

  Future<PageAnalysisOutput> _analyzeTiledLongImage({
    required MediaHeader header,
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
    int tileCount = 0;
    int fastFallbackCount = 0;
    int totalInferenceMs = 0;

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
        final FrameInferenceResult tileOut = await inferenceBackend.inferFrame(
          frame,
        );
        tileCount++;
        if (tileOut.usedFastFallback) fastFallbackCount++;
        totalInferenceMs += tileOut.elapsedMs;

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

        for (final NormalizedRect f in tileOut.faceBoxes) {
          allFaces.add(
            NormalizedRect(
              x0: f.x0,
              y0: (top + f.y0 * curH) / fullH,
              x1: f.x1,
              y1: (top + f.y1 * curH) / fullH,
            ).clampUnit(),
          );
        }

        for (final NormalizedRect b in tileOut.barcodeBoxes) {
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
      sourcePixelWidth: fullW,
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
      chatProxyRgb: longProxy,
      tileCount: tileCount,
      fastFallbackCount: fastFallbackCount,
      inferenceMs: totalInferenceMs,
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
    int? sourcePixelWidth,
  }) {
    final List<RawDetectionBox> rawBoxes = <RawDetectionBox>[];

    // 1. RegexDetector (strong formats + cross-token merge + contextual label)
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
      sourcePixelWidth: sourcePixelWidth,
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
      headerOcrConfMin: inferenceBackend.headerOcrConfMin,
      pageLowConfThreshold: inferenceBackend.pageLowConfThreshold,
      pageLowConfRatioMax: inferenceBackend.pageLowConfRatioMax,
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
