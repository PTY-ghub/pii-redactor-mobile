import 'dart:math' as math;

import '../policy_constants.dart';
import '../types.dart';

class FormAnchorResult {
  const FormAnchorResult({
    required this.boxes,
    required this.unredactedStrongAnchors,
  });

  final List<RawDetectionBox> boxes;

  /// Expected rightward pixel rectangles for strong anchors that had no value redacted.
  final List<RawDetectionBox> unredactedStrongAnchors;
}

/// Two-stage axis-aligned FormAnchorDetector aligned with desktop label_obb_detector.py:
/// - Stage A: Single-token colon split (e.g., "姓名：李四" -> masks right value span)
/// - Stage B: Axis-aligned rightward extension with left CJK context gate,
///   stop-header termination (NO conf >= 0.80 gate), pure lab value cutoff,
///   and relative charH width caps.
class FormAnchorDetector {
  const FormAnchorDetector();

  static final RegExp _pureLabValueRe = RegExp(
    r'^[<>≤≥+-]?\d+(?:\.\d+)?(?:\s*(?:%|mmol/L|g/L|U/L|mg/dL|×10\^\d+/L|10\^\d+/L|fL|pg|mmHg|次/分|℃))?$',
    caseSensitive: false,
  );
  static final RegExp _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');
  static final RegExp _enLeadingPrefixRe = RegExp(r'^(?:\*+|\d+[.)]\s*)');
  static final RegExp _multiSpaceRe = RegExp(r'\s+');

  static final Set<String> _enStrongSet = PolicyConstants.englishStrongAnchors
      .toSet();
  static final Set<String> _enWideSet = PolicyConstants.englishWideAnchors
      .toSet();
  static final Set<String> _enBlocklistSet = PolicyConstants
      .englishAnchorBlocklist
      .toSet();
  static final Set<String> _enStopSet = PolicyConstants.englishStopHeaders
      .toSet();

  FormAnchorResult detect({
    required List<OcrTextToken> tokens,
    required double imageWidth,
    required double imageHeight,
  }) {
    if (tokens.isEmpty || imageWidth <= 0 || imageHeight <= 0) {
      return const FormAnchorResult(
        boxes: <RawDetectionBox>[],
        unredactedStrongAnchors: <RawDetectionBox>[],
      );
    }

    final List<String> sortedAnchors = List<String>.from(
      PolicyConstants.allAnchors,
    )..sort((a, b) => b.length.compareTo(a.length));
    final Set<String> strongSet = PolicyConstants.strongAnchors.toSet();
    final Set<String> wideSet = PolicyConstants.wideAnchors.toSet();

    final List<RawDetectionBox> boxes = <RawDetectionBox>[];
    final List<RawDetectionBox> unredactedStrong = <RawDetectionBox>[];

    for (int i = 0; i < tokens.length; i++) {
      final OcrTextToken tok = tokens[i];
      final String text = tok.text.trim();
      if (text.isEmpty) continue;

      final _AnchorMatch? match = _matchAnchor(text, sortedAnchors);
      if (match == null) continue;

      final bool isStrong =
          match.isEnglishStrong || strongSet.contains(match.anchor);
      final bool isWide = match.isEnglishWide || wideSet.contains(match.anchor);

      // Left CJK context gate: reject embedded narrative words (e.g., "关于姓名登记的说明").
      if (match.prefix.length >= 2 && _cjkCharRe.hasMatch(match.prefix)) {
        continue;
      }

      // Stage A: Single-token colon split ("姓名：李四").
      if (match.inlineValue.isNotEmpty) {
        if (_pureLabValueRe.hasMatch(match.inlineValue)) {
          continue;
        }
        final double charW = tok.width / math.max(1, tok.text.length);
        final int valStartIdx = tok.text.indexOf(
          match.inlineValue,
          match.colonIndex + 1,
        );
        final double vx0 = valStartIdx >= 0
            ? (valStartIdx < tok.charBoxes.length
                  ? tok.charBoxes[valStartIdx].x0
                  : tok.x0 + charW * valStartIdx)
            : tok.x0 + tok.width * 0.45;
        boxes.add(
          RawDetectionBox(
            x0: vx0,
            y0: tok.y0,
            x1: tok.x1,
            y1: tok.y1,
            source: MaskSource.formAnchor,
            category: 'form_anchor_inline',
            matchedText: match.inlineValue,
          ),
        );
        continue;
      }

      // Stage B: Axis-aligned rightward extension.
      final double charH = math.max(8.0, tok.height);
      final double maxExtend = isWide
          ? math.min(18.0 * charH, 0.55 * imageWidth)
          : math.min(8.0 * charH, 0.28 * imageWidth);
      final double searchRightLimit = math.min(imageWidth, tok.x1 + maxExtend);

      // Find same-row tokens to the right of anchor, sorted left-to-right.
      final List<OcrTextToken> rightTokens = <OcrTextToken>[];
      for (int j = 0; j < tokens.length; j++) {
        if (j == i) continue;
        final OcrTextToken cand = tokens[j];
        if (cand.x0 < tok.x1 - charH * 0.25) continue;
        if (cand.x0 > searchRightLimit) continue;
        final double vOverlap =
            math.min(cand.y1, tok.y1) - math.max(cand.y0, tok.y0);
        final double minH = math.min(cand.height, tok.height);
        if (minH > 0 && vOverlap >= minH * 0.45) {
          rightTokens.add(cand);
        }
      }
      rightTokens.sort((a, b) => a.x0.compareTo(b.x0));

      bool foundValue = false;
      for (final OcrTextToken rt in rightTokens) {
        final String rtText = rt.text.trim();
        if (rtText.isEmpty) continue;
        // Stop on stop-header regardless of OCR confidence (NO conf >= 0.80 gate).
        if (_isStopHeader(rtText)) break;
        // Stop on another form anchor.
        if (_matchAnchor(rtText, sortedAnchors) != null) break;
        // Stop on pure lab value.
        if (_pureLabValueRe.hasMatch(rtText)) break;

        boxes.add(
          RawDetectionBox(
            x0: rt.x0,
            y0: rt.y0,
            x1: math.min(rt.x1, searchRightLimit),
            y1: rt.y1,
            source: MaskSource.formAnchor,
            category: 'form_anchor_right',
            matchedText: rtText,
          ),
        );
        foundValue = true;
        if (!isWide) break;
      }

      if (!foundValue && isStrong) {
        unredactedStrong.add(
          RawDetectionBox(
            x0: tok.x1,
            y0: tok.y0,
            x1: math.min(
              imageWidth,
              tok.x1 + math.min(6.0 * charH, 0.22 * imageWidth),
            ),
            y1: tok.y1,
            source: MaskSource.formAnchor,
            category: 'anchor_without_redaction',
          ),
        );
      }
    }

    return FormAnchorResult(
      boxes: boxes,
      unredactedStrongAnchors: unredactedStrong,
    );
  }

  static String _normalizeEnglishHead(String rawHead) {
    String s = rawHead.trim();
    s = s.replaceFirst(_enLeadingPrefixRe, '').trim();
    s = s.replaceAll(_multiSpaceRe, ' ').toLowerCase();
    return s;
  }

  static _AnchorMatch? _matchAnchor(String text, List<String> sortedAnchors) {
    final int colonIdx = _firstColonIndex(text);
    final String head = (colonIdx >= 0 ? text.substring(0, colonIdx) : text)
        .trim();
    final String tail = (colonIdx >= 0 && colonIdx + 1 < text.length)
        ? text.substring(colonIdx + 1).trim()
        : '';

    // English branch: exact whole-phrase match only (no endsWith) after blocklist filter.
    final String enHead = _normalizeEnglishHead(head);
    if (enHead.isNotEmpty) {
      if (_enBlocklistSet.contains(enHead)) {
        return null;
      }
      final bool enStrong = _enStrongSet.contains(enHead);
      final bool enWide = _enWideSet.contains(enHead);
      if (enStrong || enWide) {
        return _AnchorMatch(
          anchor: enHead,
          prefix: '',
          colonIndex: colonIdx,
          inlineValue: tail,
          isEnglishStrong: enStrong,
          isEnglishWide: enWide,
        );
      }
    }

    for (final String anchor in sortedAnchors) {
      if (head == anchor) {
        return _AnchorMatch(
          anchor: anchor,
          prefix: '',
          colonIndex: colonIdx,
          inlineValue: tail,
        );
      }
      if (head.endsWith(anchor)) {
        final String prefix = head
            .substring(0, head.length - anchor.length)
            .trim();
        return _AnchorMatch(
          anchor: anchor,
          prefix: prefix,
          colonIndex: colonIdx,
          inlineValue: tail,
        );
      }
    }
    return null;
  }

  static int _firstColonIndex(String s) {
    final int cn = s.indexOf('：');
    final int en = s.indexOf(':');
    if (cn < 0) return en;
    if (en < 0) return cn;
    return math.min(cn, en);
  }

  static bool _isStopHeader(String text) {
    final int cIdx = _firstColonIndex(text);
    final String head = (cIdx >= 0 ? text.substring(0, cIdx) : text).trim();
    for (final String stop in PolicyConstants.stopHeaders) {
      if (head == stop || head.startsWith(stop)) return true;
    }
    final String enHead = _normalizeEnglishHead(head);
    if (enHead.isNotEmpty && _enStopSet.contains(enHead)) {
      return true;
    }
    return false;
  }
}

class _AnchorMatch {
  const _AnchorMatch({
    required this.anchor,
    required this.prefix,
    required this.colonIndex,
    required this.inlineValue,
    this.isEnglishStrong = false,
    this.isEnglishWide = false,
  });

  final String anchor;
  final String prefix;
  final int colonIndex;
  final String inlineValue;
  final bool isEnglishStrong;
  final bool isEnglishWide;
}
