import 'dart:math' as math;

import '../policy_constants.dart';
import '../types.dart';

class _CharOrigin {
  const _CharOrigin({
    required this.tokenIndex,
    required this.charIndex,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final int tokenIndex;
  final int charIndex;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
}

class _MergedLine {
  const _MergedLine({
    required this.rawText,
    required this.rawOrigins,
    required this.compactText,
    required this.compactOrigins,
  });

  final String rawText;
  final List<_CharOrigin> rawOrigins;
  final String compactText;
  final List<_CharOrigin> compactOrigins;
}

/// Phase 1 RegexDetector aligned with desktop regex_detector.py:
/// - Cross-token same-line merging (buildMergedLines)
/// - Space / hyphen / fullwidth-space stripping with char-index back-mapping
/// - 6 strong formats with explicit boundary & checksum validators:
///   1. 18-digit CN Resident ID (Mod 11-2 + valid birth date)
///   2. 16-19 digit Bank Card (Luhn + reject all-same-digit, avoids 13-digit barcodes)
///   3. CN Mobile Phone (1[3-9]xxxxxxxxx)
///   4. CN Landline (0xx-xxxxxxxx / 0xxx-xxxxxxx)
///   5. Email address
///   6. 18-digit Unified Social Credit Code (Mod 31)
/// - Contextual label PII right of 医保号/社保号/微信号/病案号/门诊号/住院号/体检号/条码号/卡号.
class RegexDetector {
  const RegexDetector();

  static final RegExp _idCardRe = RegExp(r'[1-9]\d{16}[\dXx]');
  static final RegExp _bankCardRe = RegExp(r'\d{16,19}');
  static final RegExp _mobileRe = RegExp(r'1[3-9]\d{9}');
  static final RegExp _landlineRe = RegExp(r'0\d{2,3}-?\d{7,8}');
  static final RegExp _emailRe = RegExp(
    r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}',
  );
  static final RegExp _usccRe = RegExp(
    r'[0-9A-HJ-NPQRTUWXY]{2}\d{6}[0-9A-HJ-NPQRTUWXY]{10}',
  );
  static final RegExp _e164PhoneRe = RegExp(
    r'\+(?:[1-9]\d{0,2}(?:[\s\-\.\(\)]+\d+){1,6}|[1-9]\d{9,14})',
  );
  static final RegExp _isoDateSubstrRe = RegExp(
    r'\b(?:19|20)\d{2}-\d{1,2}-\d{1,2}\b',
  );
  static final RegExp _multiDotVersionRe = RegExp(r'^\+\d+(?:\.\d+){2,}$');
  static final RegExp _contextValRe = RegExp(r'[A-Za-z0-9_-]{6,24}');

  List<RawDetectionBox> detect(List<OcrTextToken> tokens) {
    if (tokens.isEmpty) return const <RawDetectionBox>[];

    final List<_MergedLine> lines = _buildMergedLines(tokens);
    final List<RawDetectionBox> results = <RawDetectionBox>[];

    for (final _MergedLine line in lines) {
      // 1. 18-digit CN Resident ID (compact)
      _scanCompact(
        line: line,
        regex: _idCardRe,
        category: 'cn_id',
        boundaryCheck: _isNonAlnumBoundary,
        validator: isValidCnIdCard,
        out: results,
      );

      // 2. 16-19 digit Bank Card (compact)
      _scanCompact(
        line: line,
        regex: _bankCardRe,
        category: 'bank_card',
        boundaryCheck: _isNonDigitBoundary,
        validator: isValidBankCard,
        out: results,
      );

      // 3. CN Mobile Phone (compact)
      _scanCompact(
        line: line,
        regex: _mobileRe,
        category: 'mobile_phone',
        boundaryCheck: _isNonDigitBoundary,
        validator: (_) => true,
        out: results,
      );

      // 4. Landline (raw, so hyphen format is preserved and digits don't merge falsely)
      _scanRaw(
        line: line,
        regex: _landlineRe,
        category: 'landline',
        boundaryCheck: _isNonDigitBoundary,
        validator: (s) {
          final String digits = s.replaceAll('-', '');
          return digits.length >= 10 && digits.length <= 12;
        },
        out: results,
      );

      // 5. Email (raw)
      _scanRaw(
        line: line,
        regex: _emailRe,
        category: 'email',
        boundaryCheck: _isNonAlnumBoundary,
        validator: (_) => true,
        out: results,
      );

      // 6. 18-digit USCC (compact)
      _scanCompact(
        line: line,
        regex: _usccRe,
        category: 'uscc',
        boundaryCheck: _isNonAlnumBoundary,
        validator: isValidUscc,
        out: results,
      );

      // 7. E.164 international phone numbers (raw ONLY, never compact)
      _scanRaw(
        line: line,
        regex: _e164PhoneRe,
        category: 'e164_phone',
        boundaryCheck: _isE164Boundary,
        validator: _e164PhoneValidator,
        out: results,
      );

      // 8. Contextual label PII right of sensitive ID keywords
      _scanContextualLabels(line, results);
    }

    return results;
  }

  static void _scanCompact({
    required _MergedLine line,
    required RegExp regex,
    required String category,
    required bool Function(String text, int start, int end) boundaryCheck,
    required bool Function(String value) validator,
    required List<RawDetectionBox> out,
  }) {
    final String text = line.compactText;
    for (final RegExpMatch m in regex.allMatches(text)) {
      if (!boundaryCheck(text, m.start, m.end)) continue;
      final String val = m.group(0)!;
      if (!validator(val)) continue;
      final RawDetectionBox? box = _boxFromOrigins(
        line.compactOrigins,
        m.start,
        m.end,
        category,
        val,
      );
      if (box != null) out.add(box);
    }
  }

  static void _scanRaw({
    required _MergedLine line,
    required RegExp regex,
    required String category,
    required bool Function(String text, int start, int end) boundaryCheck,
    required bool Function(String value) validator,
    required List<RawDetectionBox> out,
  }) {
    final String text = line.rawText;
    for (final RegExpMatch m in regex.allMatches(text)) {
      if (!boundaryCheck(text, m.start, m.end)) continue;
      final String val = m.group(0)!;
      if (!validator(val)) continue;
      final RawDetectionBox? box = _boxFromOrigins(
        line.rawOrigins,
        m.start,
        m.end,
        category,
        val,
      );
      if (box != null) out.add(box);
    }
  }

  static void _scanContextualLabels(
    _MergedLine line,
    List<RawDetectionBox> out,
  ) {
    final String text = line.rawText;
    for (final String kw in PolicyConstants.contextualLabelKeywords) {
      int searchFrom = 0;
      while (searchFrom < text.length) {
        final int pos = text.indexOf(kw, searchFrom);
        if (pos < 0) break;
        searchFrom = pos + kw.length;
        int cursor = searchFrom;
        // Skip optional colon/whitespace after keyword.
        while (cursor < text.length &&
            ' :：\t\u3000\u00a0'.contains(text[cursor])) {
          cursor++;
        }
        if (cursor >= text.length) continue;
        final String tail = text.substring(cursor);
        final Match? m = _contextValRe.matchAsPrefix(tail);
        if (m != null) {
          final String val = m.group(0)!;
          // Require at least one digit so ordinary English words aren't flagged.
          if (RegExp(r'\d').hasMatch(val)) {
            final RawDetectionBox? box = _boxFromOrigins(
              line.rawOrigins,
              cursor,
              cursor + m.end,
              'context_label_id',
              val,
            );
            if (box != null) out.add(box);
          }
        }
      }
    }
  }

  static RawDetectionBox? _boxFromOrigins(
    List<_CharOrigin> origins,
    int start,
    int end,
    String category,
    String matchedText,
  ) {
    if (start < 0 || end <= start || end > origins.length) return null;
    double x0 = double.infinity;
    double y0 = double.infinity;
    double x1 = -double.infinity;
    double y1 = -double.infinity;
    for (int i = start; i < end; i++) {
      final _CharOrigin o = origins[i];
      if (o.x0 < x0) x0 = o.x0;
      if (o.y0 < y0) y0 = o.y0;
      if (o.x1 > x1) x1 = o.x1;
      if (o.y1 > y1) y1 = o.y1;
    }
    if (!x0.isFinite || !y0.isFinite || x1 <= x0 || y1 <= y0) return null;
    return RawDetectionBox(
      x0: x0,
      y0: y0,
      x1: x1,
      y1: y1,
      source: MaskSource.regex,
      category: category,
      matchedText: matchedText,
    );
  }

  static bool _isNonDigitBoundary(String text, int start, int end) {
    if (start > 0 && _isAsciiDigit(text.codeUnitAt(start - 1))) return false;
    if (end < text.length && _isAsciiDigit(text.codeUnitAt(end))) return false;
    return true;
  }

  static bool _isNonAlnumBoundary(String text, int start, int end) {
    if (start > 0 && _isAsciiAlnum(text.codeUnitAt(start - 1))) return false;
    if (end < text.length && _isAsciiAlnum(text.codeUnitAt(end))) return false;
    return true;
  }

  /// E.164 boundary: left side only rejects preceding digit or '+' (allows OCR
  /// adhesion like `Tel+1 415-555-0199`); right side keeps non-alnum boundary.
  static bool _isE164Boundary(String text, int start, int end) {
    if (start > 0) {
      final int prev = text.codeUnitAt(start - 1);
      if (_isAsciiDigit(prev) || prev == 0x2B /* '+' */ ) return false;
    }
    if (end < text.length && _isAsciiAlnum(text.codeUnitAt(end))) return false;
    return true;
  }

  static bool _e164PhoneValidator(String value) {
    if (_isoDateSubstrRe.hasMatch(value)) return false;
    if (_multiDotVersionRe.hasMatch(value)) return false;
    int digitCount = 0;
    for (int i = 0; i < value.length; i++) {
      if (_isAsciiDigit(value.codeUnitAt(i))) digitCount++;
    }
    final bool hasSeparators = digitCount < value.length - 1;
    if (hasSeparators) {
      return digitCount >= 8 && digitCount <= 15;
    }
    return digitCount >= 10 && digitCount <= 15;
  }

  static bool _isAsciiDigit(int cu) => cu >= 0x30 && cu <= 0x39;
  static bool _isAsciiAlnum(int cu) =>
      (cu >= 0x30 && cu <= 0x39) ||
      (cu >= 0x41 && cu <= 0x5A) ||
      (cu >= 0x61 && cu <= 0x7A);

  /// Group OCR tokens on the same horizontal line (vertical overlap >= 50%),
  /// sort left-to-right, and build both raw and compact (space/hyphen stripped)
  /// text with character-to-pixel origin maps.
  static List<_MergedLine> _buildMergedLines(List<OcrTextToken> tokens) {
    final List<int> indices = List<int>.generate(tokens.length, (i) => i)
      ..sort((a, b) {
        final double dy = tokens[a].y0 - tokens[b].y0;
        if (dy.abs() > 4.0) return dy < 0 ? -1 : 1;
        return tokens[a].x0.compareTo(tokens[b].x0);
      });

    final List<List<int>> lineGroups = <List<int>>[];
    for (final int idx in indices) {
      final OcrTextToken tok = tokens[idx];
      bool placed = false;
      for (final List<int> group in lineGroups) {
        final OcrTextToken ref = tokens[group.first];
        final double overlap =
            math.min(tok.y1, ref.y1) - math.max(tok.y0, ref.y0);
        final double minH = math.min(tok.height, ref.height);
        if (minH > 0 && overlap >= minH * 0.5) {
          group.add(idx);
          placed = true;
          break;
        }
      }
      if (!placed) {
        lineGroups.add(<int>[idx]);
      }
    }

    final List<_MergedLine> merged = <_MergedLine>[];
    for (final List<int> group in lineGroups) {
      group.sort((a, b) => tokens[a].x0.compareTo(tokens[b].x0));
      final StringBuffer rawSb = StringBuffer();
      final List<_CharOrigin> rawOrigins = <_CharOrigin>[];
      final StringBuffer compactSb = StringBuffer();
      final List<_CharOrigin> compactOrigins = <_CharOrigin>[];

      for (final int tIdx in group) {
        final OcrTextToken tok = tokens[tIdx];
        final int len = tok.text.length;
        if (len == 0) continue;
        final double charW = tok.width / len;

        for (int cIdx = 0; cIdx < len; cIdx++) {
          final String ch = tok.text[cIdx];
          final _CharOrigin origin = (cIdx < tok.charBoxes.length)
              ? _CharOrigin(
                  tokenIndex: tIdx,
                  charIndex: cIdx,
                  x0: tok.charBoxes[cIdx].x0,
                  y0: tok.charBoxes[cIdx].y0,
                  x1: tok.charBoxes[cIdx].x1,
                  y1: tok.charBoxes[cIdx].y1,
                )
              : _CharOrigin(
                  tokenIndex: tIdx,
                  charIndex: cIdx,
                  x0: tok.x0 + charW * cIdx,
                  y0: tok.y0,
                  x1: tok.x0 + charW * (cIdx + 1),
                  y1: tok.y1,
                );
          rawSb.write(ch);
          rawOrigins.add(origin);

          if (ch != ' ' && ch != '-' && ch != '\u3000' && ch != '\u00a0') {
            compactSb.write(ch);
            compactOrigins.add(origin);
          }
        }
      }

      merged.add(
        _MergedLine(
          rawText: rawSb.toString(),
          rawOrigins: rawOrigins,
          compactText: compactSb.toString(),
          compactOrigins: compactOrigins,
        ),
      );
    }

    return merged;
  }

  /// GB 11643-1999 Mod 11-2 checksum + valid birth date (1900..2099).
  static bool isValidCnIdCard(String id) {
    if (id.length != 18) return false;
    final int? year = int.tryParse(id.substring(6, 10));
    final int? month = int.tryParse(id.substring(10, 12));
    final int? day = int.tryParse(id.substring(12, 14));
    if (year == null || month == null || day == null) return false;
    if (year < 1900 ||
        year > 2099 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      return false;
    }
    final DateTime dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) return false;

    const List<int> weights = <int>[
      7,
      9,
      10,
      5,
      8,
      4,
      2,
      1,
      6,
      3,
      7,
      9,
      10,
      5,
      8,
      4,
      2,
    ];
    const String checkMap = '10X98765432';
    int sum = 0;
    for (int i = 0; i < 17; i++) {
      final int d = id.codeUnitAt(i) - 0x30;
      if (d < 0 || d > 9) return false;
      sum += d * weights[i];
    }
    final String expected = checkMap[sum % 11];
    return id[17].toUpperCase() == expected;
  }

  /// Luhn checksum for 16-19 digit bank cards, rejecting all-identical digits.
  static bool isValidBankCard(String digits) {
    if (digits.length < 16 || digits.length > 19) return false;
    bool allSame = true;
    for (int i = 1; i < digits.length; i++) {
      if (digits.codeUnitAt(i) != digits.codeUnitAt(0)) {
        allSame = false;
        break;
      }
    }
    if (allSame) return false;

    int sum = 0;
    bool alt = false;
    for (int i = digits.length - 1; i >= 0; i--) {
      int n = digits.codeUnitAt(i) - 0x30;
      if (n < 0 || n > 9) return false;
      if (alt) {
        n *= 2;
        if (n > 9) n -= 9;
      }
      sum += n;
      alt = !alt;
    }
    return sum % 10 == 0;
  }

  /// GB 32100-2015 Mod 31 checksum for 18-character Unified Social Credit Code.
  static bool isValidUscc(String code) {
    if (code.length != 18) return false;
    const String charset = '0123456789ABCDEFGHJKLMNPQRTUWXY';
    const List<int> weights = <int>[
      1,
      3,
      9,
      27,
      19,
      26,
      16,
      17,
      20,
      29,
      25,
      13,
      8,
      24,
      10,
      30,
      28,
    ];
    int sum = 0;
    for (int i = 0; i < 17; i++) {
      final int idx = charset.indexOf(code[i]);
      if (idx < 0) return false;
      sum += idx * weights[i];
    }
    final int checkIdx = (31 - (sum % 31)) % 31;
    return code[17] == charset[checkIdx];
  }
}
