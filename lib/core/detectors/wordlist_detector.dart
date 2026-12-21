import 'dart:math' as math;

import '../policy_constants.dart';
import '../types.dart';

class _WordCharOrigin {
  const _WordCharOrigin({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;
}

class _WordMergedLine {
  const _WordMergedLine({
    required this.rawText,
    required this.rawNorm,
    required this.rawOrigins,
    required this.compactText,
    required this.compactNorm,
    required this.compactOrigins,
  });

  final String rawText;
  final String rawNorm;
  final List<_WordCharOrigin> rawOrigins;
  final String compactText;
  final String compactNorm;
  final List<_WordCharOrigin> compactOrigins;
}

/// Longest-match-first private wordlist detector with:
/// - Same-line cross-token merging (aligned with desktop `wordlist_detector.py`)
/// - Case-insensitive + fullwidth-ASCII normalization
/// - Space-stripped fallback scan (catches OCR-spaced tokens like "P C B")
/// - Allowlist full-containment exemption.
class WordlistDetector {
  const WordlistDetector();

  List<RawDetectionBox> detect({
    required List<OcrTextToken> tokens,
    required List<String> customWords,
    required List<String> allowlist,
  }) {
    if (tokens.isEmpty || customWords.isEmpty) return const <RawDetectionBox>[];

    final List<String> sortedWords =
        customWords
            .map((w) => _normalize(w.trim()))
            .where((w) => w.length >= PolicyConstants.customWordMinLen)
            .toSet()
            .toList()
          ..sort((a, b) => b.length.compareTo(a.length));

    if (sortedWords.isEmpty) return const <RawDetectionBox>[];

    final List<String> cleanAllow = allowlist
        .map((w) => _normalize(w.trim()))
        .where((w) => w.length >= PolicyConstants.allowlistMinLen)
        .toSet()
        .toList();

    final List<_WordMergedLine> lines = _buildMergedLines(tokens);
    final List<RawDetectionBox> results = <RawDetectionBox>[];

    for (final _WordMergedLine line in lines) {
      if (line.rawNorm.isEmpty) continue;

      final List<({int s, int e})> rawMatchedSpans = _scanString(
        display: line.rawText,
        norm: line.rawNorm,
        origins: line.rawOrigins,
        sortedWords: sortedWords,
        cleanAllow: cleanAllow,
        out: results,
      );

      // Compact (space-stripped) scan catches split/spaced OCR like "P C B" or "张 三".
      final List<String> compactWords =
          sortedWords
              .map(_stripSpaces)
              .where((w) => w.length >= PolicyConstants.customWordMinLen)
              .toSet()
              .toList()
            ..sort((a, b) => b.length.compareTo(a.length));
      if (compactWords.isEmpty || line.compactNorm.isEmpty) continue;

      // Skip compact pass if raw and compact are identical.
      if (line.compactNorm == line.rawNorm) continue;

      final List<String> compactAllow = cleanAllow
          .map(_stripSpaces)
          .where((w) => w.length >= PolicyConstants.allowlistMinLen)
          .toSet()
          .toList();

      final List<RawDetectionBox> compactHits = <RawDetectionBox>[];
      _scanString(
        display: line.compactText,
        norm: line.compactNorm,
        origins: line.compactOrigins,
        sortedWords: compactWords,
        cleanAllow: compactAllow,
        out: compactHits,
      );

      // Only add compact hits that don't duplicate an already-emitted raw box.
      for (final RawDetectionBox cand in compactHits) {
        final bool overlapsExisting =
            rawMatchedSpans.isNotEmpty &&
            results.any(
              (existing) =>
                  existing.source == MaskSource.wordlist &&
                  _iou(existing, cand) >= 0.5,
            );
        if (!overlapsExisting) {
          results.add(cand);
        }
      }
    }

    return results;
  }

  static List<({int s, int e})> _scanString({
    required String display,
    required String norm,
    required List<_WordCharOrigin> origins,
    required List<String> sortedWords,
    required List<String> cleanAllow,
    required List<RawDetectionBox> out,
  }) {
    final List<({int s, int e})> allowSpans = <({int s, int e})>[];
    for (final String allow in cleanAllow) {
      int pos = 0;
      while (pos < norm.length) {
        final int idx = norm.indexOf(allow, pos);
        if (idx < 0) break;
        allowSpans.add((s: idx, e: idx + allow.length));
        pos = idx + 1;
      }
    }

    final List<bool> claimed = List<bool>.filled(norm.length, false);
    final List<({int s, int e})> matched = <({int s, int e})>[];

    for (final String word in sortedWords) {
      int pos = 0;
      while (pos < norm.length) {
        final int idx = norm.indexOf(word, pos);
        if (idx < 0) break;
        final int end = idx + word.length;
        pos = idx + 1;

        bool occupied = false;
        for (int k = idx; k < end; k++) {
          if (claimed[k]) {
            occupied = true;
            break;
          }
        }
        if (occupied) continue;

        final bool allowProtected = allowSpans.any(
          (a) => a.s <= idx && end <= a.e,
        );
        if (allowProtected) continue;

        for (int k = idx; k < end; k++) {
          claimed[k] = true;
        }
        matched.add((s: idx, e: end));

        double x0 = double.infinity;
        double y0 = double.infinity;
        double x1 = -double.infinity;
        double y1 = -double.infinity;
        for (int k = idx; k < end && k < origins.length; k++) {
          final _WordCharOrigin o = origins[k];
          if (o.x0 < x0) x0 = o.x0;
          if (o.y0 < y0) y0 = o.y0;
          if (o.x1 > x1) x1 = o.x1;
          if (o.y1 > y1) y1 = o.y1;
        }
        if (!x0.isFinite || !y0.isFinite || x1 <= x0 || y1 <= y0) continue;

        out.add(
          RawDetectionBox(
            x0: x0,
            y0: y0,
            x1: x1,
            y1: y1,
            source: MaskSource.wordlist,
            category: 'wordlist',
            matchedText: display.substring(idx, end),
          ),
        );
      }
    }
    return matched;
  }

  /// Normalizes ASCII case and fullwidth ASCII characters (U+FF01..U+FF5E -> U+0021..U+007E).
  static String _normalize(String s) {
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      int cu = s.codeUnitAt(i);
      if (cu >= 0xFF01 && cu <= 0xFF5E) {
        cu -= 0xFEE0;
      } else if (cu == 0x3000) {
        cu = 0x20;
      }
      if (cu >= 0x41 && cu <= 0x5A) {
        cu += 32; // ASCII lowercase
      }
      sb.writeCharCode(cu);
    }
    return sb.toString();
  }

  static String _stripSpaces(String s) =>
      s.replaceAll(RegExp(r'[\s\u3000\u00a0]+'), '');

  static bool _isSpaceChar(String ch) =>
      ch == ' ' || ch == '\t' || ch == '\u3000' || ch == '\u00a0';

  static double _iou(RawDetectionBox a, RawDetectionBox b) {
    final double ix0 = math.max(a.x0, b.x0);
    final double iy0 = math.max(a.y0, b.y0);
    final double ix1 = math.min(a.x1, b.x1);
    final double iy1 = math.min(a.y1, b.y1);
    if (ix1 <= ix0 || iy1 <= iy0) return 0.0;
    final double inter = (ix1 - ix0) * (iy1 - iy0);
    final double areaA = math.max(1e-6, (a.x1 - a.x0) * (a.y1 - a.y0));
    final double areaB = math.max(1e-6, (b.x1 - b.x0) * (b.y1 - b.y0));
    return inter / math.max(1e-6, areaA + areaB - inter);
  }

  static List<_WordMergedLine> _buildMergedLines(List<OcrTextToken> tokens) {
    final List<int> indices = List<int>.generate(tokens.length, (i) => i)
      ..sort((a, b) {
        final double dy = tokens[a].y0 - tokens[b].y0;
        if (dy.abs() > 4.0) return dy < 0 ? -1 : 1;
        return tokens[a].x0.compareTo(tokens[b].x0);
      });

    final List<List<int>> groups = <List<int>>[];
    for (final int idx in indices) {
      final OcrTextToken tok = tokens[idx];
      bool placed = false;
      for (final List<int> g in groups) {
        final OcrTextToken ref = tokens[g.first];
        final double overlap =
            math.min(tok.y1, ref.y1) - math.max(tok.y0, ref.y0);
        final double minH = math.min(tok.height, ref.height);
        if (minH > 0 && overlap >= minH * 0.5) {
          g.add(idx);
          placed = true;
          break;
        }
      }
      if (!placed) groups.add(<int>[idx]);
    }

    final List<_WordMergedLine> lines = <_WordMergedLine>[];
    for (final List<int> g in groups) {
      g.sort((a, b) => tokens[a].x0.compareTo(tokens[b].x0));
      final StringBuffer rawSb = StringBuffer();
      final List<_WordCharOrigin> rawOrigins = <_WordCharOrigin>[];
      final StringBuffer compactSb = StringBuffer();
      final List<_WordCharOrigin> compactOrigins = <_WordCharOrigin>[];

      for (final int tIdx in g) {
        final OcrTextToken tok = tokens[tIdx];
        final int len = tok.text.length;
        if (len == 0) continue;
        final double charW = tok.width / len;
        for (int cIdx = 0; cIdx < len; cIdx++) {
          final String ch = tok.text[cIdx];
          final _WordCharOrigin o = (cIdx < tok.charBoxes.length)
              ? _WordCharOrigin(
                  x0: tok.charBoxes[cIdx].x0,
                  y0: tok.charBoxes[cIdx].y0,
                  x1: tok.charBoxes[cIdx].x1,
                  y1: tok.charBoxes[cIdx].y1,
                )
              : _WordCharOrigin(
                  x0: tok.x0 + charW * cIdx,
                  y0: tok.y0,
                  x1: tok.x0 + charW * (cIdx + 1),
                  y1: tok.y1,
                );
          rawSb.write(ch);
          rawOrigins.add(o);
          if (!_isSpaceChar(ch)) {
            compactSb.write(ch);
            compactOrigins.add(o);
          }
        }
      }

      final String rawText = rawSb.toString();
      final String compactText = compactSb.toString();
      lines.add(
        _WordMergedLine(
          rawText: rawText,
          rawNorm: _normalize(rawText),
          rawOrigins: rawOrigins,
          compactText: compactText,
          compactNorm: _normalize(compactText),
          compactOrigins: compactOrigins,
        ),
      );
    }

    return lines;
  }
}
