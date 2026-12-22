import 'dart:math' as math;

import 'policy_constants.dart';
import 'types.dart';

/// Deduplicates overlapping masks from vertical long-image tiles (IoU >= 0.55)
/// and evaluates the 4 high-risk review signals aligned with desktop config.py.
class TilerMerger {
  const TilerMerger({
    this.iouThreshold = PolicyConstants.tileMergeIouThreshold,
  });

  final double iouThreshold;

  /// Deduplicate normalized masks across overlapping tiles.
  List<MaskRegion> deduplicateMasks(List<MaskRegion> regions) {
    final List<MaskRegion> kept = <MaskRegion>[];
    for (final MaskRegion cand in regions) {
      bool duplicate = false;
      for (final MaskRegion existing in kept) {
        if (existing.source == cand.source &&
            existing.rect.iou(cand.rect) >= iouThreshold) {
          duplicate = true;
          break;
        }
      }
      if (!duplicate) {
        kept.add(cand);
      }
    }
    return kept;
  }

  /// Evaluate the 4 ReviewReason signals for a single page.
  List<SuspectRegion> evaluateRisks({
    required List<OcrTextToken> tokens,
    required List<MaskRegion> activeMasks,
    required List<RawDetectionBox> unredactedStrongAnchors,
    required bool suspectedWeakChat,
    required bool isBlankPage,
    required double imageWidth,
    required double imageHeight,
    double headerOcrConfMin = PolicyConstants.headerOcrConfMin,
    double pageLowConfThreshold = PolicyConstants.pageLowConfThreshold,
    double pageLowConfRatioMax = PolicyConstants.pageLowConfRatioMax,
  }) {
    final List<SuspectRegion> suspects = <SuspectRegion>[];
    if (imageWidth <= 0 || imageHeight <= 0) return suspects;

    final int totalChars = tokens.fold<int>(
      0,
      (sum, t) => sum + t.text.trim().length,
    );

    // 1. DOC_ZERO_CONTENT: non-blank page with 0 readable OCR characters.
    if (!isBlankPage && totalChars == 0) {
      suspects.add(
        const SuspectRegion(
          id: 'risk_zero_content',
          reason: ReviewReason.docZeroContent,
          rect: null,
        ),
      );
      return suspects;
    }

    // 2. HEADER_OR_PAGE_LOW_OCR_CONF
    if (tokens.isNotEmpty) {
      final double headerLimitY = PolicyConstants.headerYRatio * imageHeight;
      final List<OcrTextToken> headerTokens = tokens
          .where((t) => t.centerY <= headerLimitY)
          .toList();
      final double headerAvgConf = headerTokens.isEmpty
          ? 1.0
          : headerTokens.fold<double>(0.0, (s, t) => s + t.confidence) /
                headerTokens.length;

      final List<OcrTextToken> lowConfTokens = tokens
          .where((t) => t.confidence < pageLowConfThreshold)
          .toList();
      final double lowConfRatio = lowConfTokens.length / tokens.length;

      if (headerTokens.isNotEmpty && headerAvgConf < headerOcrConfMin) {
        suspects.add(
          const SuspectRegion(
            id: 'risk_low_header_conf',
            reason: ReviewReason.headerOrPageLowOcrConf,
            rect: NormalizedRect(
              x0: 0.02,
              y0: 0.02,
              x1: 0.98,
              y1: PolicyConstants.headerYRatio,
            ),
          ),
        );
      } else if (lowConfRatio > pageLowConfRatioMax) {
        double x0 = imageWidth;
        double y0 = imageHeight;
        double x1 = 0.0;
        double y1 = 0.0;
        for (final OcrTextToken t in lowConfTokens) {
          x0 = math.min(x0, t.x0);
          y0 = math.min(y0, t.y0);
          x1 = math.max(x1, t.x1);
          y1 = math.max(y1, t.y1);
        }
        suspects.add(
          SuspectRegion(
            id: 'risk_low_page_conf',
            reason: ReviewReason.headerOrPageLowOcrConf,
            rect: NormalizedRect(
              x0: x0 / imageWidth,
              y0: y0 / imageHeight,
              x1: x1 / imageWidth,
              y1: y1 / imageHeight,
            ).clampUnit(),
          ),
        );
      }
    }

    // 3. ANCHOR_WITHOUT_REDACTION
    int anchorSeq = 0;
    for (final RawDetectionBox anchor in unredactedStrongAnchors) {
      final NormalizedRect norm = NormalizedRect(
        x0: anchor.x0 / imageWidth,
        y0: anchor.y0 / imageHeight,
        x1: anchor.x1 / imageWidth,
        y1: anchor.y1 / imageHeight,
      ).clampUnit();
      final bool covered = activeMasks.any((m) => m.rect.iou(norm) > 0.15);
      if (!covered) {
        suspects.add(
          SuspectRegion(
            id: 'risk_anchor_${anchorSeq++}',
            reason: ReviewReason.anchorWithoutRedaction,
            rect: norm,
          ),
        );
      }
    }

    // 4. CHAT_UI_SUSPECTED_UNROUTED
    if (suspectedWeakChat) {
      final double topH =
          (PolicyConstants.chatTopBarEndRatio * imageWidth / imageHeight).clamp(
            0.05,
            0.25,
          );
      suspects.add(
        SuspectRegion(
          id: 'risk_chat_unrouted',
          reason: ReviewReason.chatUiSuspectedUnrouted,
          rect: NormalizedRect(x0: 0.0, y0: 0.0, x1: 1.0, y1: topH),
        ),
      );
    }

    return suspects;
  }
}
