import 'dart:math' as math;
import 'dart:typed_data';

import '../policy_constants.dart';
import '../types.dart';

class ChatLayoutDecision {
  const ChatLayoutDecision({
    required this.shouldActivateChat,
    required this.suspectedWeakChat,
    required this.boxes,
  });

  final bool shouldActivateChat;
  final bool suspectedWeakChat;
  final List<RawDetectionBox> boxes;
}

class _BgSample {
  const _BgSample(this.r, this.g, this.b, this.std);

  final double r;
  final double g;
  final double b;
  final double std;
}

/// ChatLayoutDetector aligned with desktop `chat_ui_detector.py`:
/// - Auto-activation heuristic: phone width or tall aspect (>= 1.6) + uniform
///   edge background (`bg_std < 4.5`) + chat cue (centered timestamp or bottom input bar hint).
/// - Tight top contact/group title box (preserves status bar & nav icons).
/// - Pixel-level foreground connected components for individual left/right avatars
///   and bubble-aligned fallback avatar slots (never blind full-height black bars).
/// - Bottom input bar protection (text hints + horizontal divider line).
/// - Text-level chat PII: `@mentions`, merged forwarding card titles, quote-reply
///   prefixes (excluding timestamps/URLs), and canvas-background-verified group chat
///   nicknames (protecting 1-on-1 message bubble text).
class ChatLayoutDetector {
  const ChatLayoutDetector();

  static final RegExp _centerTimestampRe = RegExp(
    r'^(?:(?:今天|昨天|前天|星期[一二三四五六日天]|周[一二三四五六日天]|'
    r'\d{4}年\d{1,2}月\d{1,2}日|\d{1,2}月\d{1,2}日|\d{4}[-/.]\d{1,2}[-/.]\d{1,2})\s*)?'
    r'(?:凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*\d{1,2}[:：]\d{2}$',
  );
  static final RegExp _timeMinuteTailRe = RegExp(r'^\d{2}(?:\s|$)');
  static final RegExp _inputBarHintRe = RegExp(r'(?:按住|转文字|说话|发送|输入)');
  static final RegExp _atMentionRe = RegExp(r'@[^\s\u2005]{1,32}');
  static final RegExp _emailLocalCharRe = RegExp(r'[A-Za-z0-9._%+-]');
  static const String _atTrailingPunct = ',.;:!?)]}，。；：！？】）';
  static final RegExp _quotePrefixRe = RegExp(r'^([^\s:：]{1,15})[:：]');
  static final RegExp _forwardTitleRe = RegExp(r'(?:聊天记录|的聊天记录)$');
  static const Set<String> _urlSchemes = <String>{
    'http',
    'https',
    'ftp',
    'ftps',
    'mailto',
    'tel',
    'weixin',
  };

  static const double _bgStdMax = 4.5;
  static const double _fgDiffThresh = 12.0;

  ChatLayoutDecision analyze({
    required List<OcrTextToken> tokens,
    required double imageWidth,
    required double imageHeight,
    required bool hasCameraExif,
    required RedactionMode requestedMode,
    ProxyRgbImage? proxyRgb,
    int? sourcePixelWidth,
  }) {
    if (imageWidth <= 0 || imageHeight <= 0) {
      return const ChatLayoutDecision(
        shouldActivateChat: false,
        suspectedWeakChat: false,
        boxes: <RawDetectionBox>[],
      );
    }

    final bool hasValidProxy =
        proxyRgb != null &&
        proxyRgb.width >= 16 &&
        proxyRgb.height >= 16 &&
        proxyRgb.rgbBytes.length >= proxyRgb.width * proxyRgb.height * 3;
    final ProxyRgbImage? proxy = hasValidProxy ? proxyRgb : null;
    final _BgSample? bg = proxy != null ? _sampleEdgeBgAndStd(proxy) : null;

    final double aspect = imageHeight / imageWidth;
    final bool isPhoneWidth = _matchesPhoneWidth(
      sourcePixelWidth ?? imageWidth.round(),
    );
    final bool hasTopTitleText = _hasTopBarTitleText(tokens, imageWidth);
    final bool hasChatCue =
        _hasCenteredTimestamp(tokens, imageWidth) ||
        _hasBottomInputHint(tokens, imageWidth, imageHeight);

    final bool autoHit;
    final bool weakChatSuspected;
    if (proxy != null && bg != null) {
      final bool isChatCanvas =
          (isPhoneWidth || aspect >= 1.6) && bg.std < _bgStdMax;
      bool hasStructuralAvatarCue = false;
      if (requestedMode == RedactionMode.auto &&
          !hasCameraExif &&
          isChatCanvas &&
          !hasChatCue) {
        // Fallback cue when faint gray timestamps/input hints are missed by OCR:
        // verify >= 2 aligned avatars/bubbles exist on the uniform chat canvas.
        final List<RawDetectionBox> probeBoxes = <RawDetectionBox>[];
        final List<(double, double)> probeLeft = <(double, double)>[];
        final List<(double, double)> probeRight = <(double, double)>[];
        final double probeTop = math.min(imageHeight, 0.20 * imageWidth);
        final double probeBottom = math.max(
          probeTop,
          imageHeight - 0.24 * imageWidth,
        );
        _detectAvatarsFromProxy(
          proxy: proxy,
          bg: bg,
          w: imageWidth,
          h: imageHeight,
          topBarH: probeTop,
          bottomBarY: probeBottom,
          boxes: probeBoxes,
          leftAvatarsY: probeLeft,
          rightAvatarsY: probeRight,
        );
        // Fallback cue when faint gray timestamps/input hints are missed by OCR:
        // require >= 3 direct square avatars (~0.075W..0.14W) on a uniform
        // non-white chat canvas so mind-maps/documents never false-trigger.
        final bool isNonWhiteCanvas = bg.r < 250 || bg.g < 250 || bg.b < 250;
        final int directSquareAvatars = probeBoxes.where((RawDetectionBox b) {
          if (b.category != 'chat_avatar_left' &&
              b.category != 'chat_avatar_right') {
            return false;
          }
          final double bw = b.x1 - b.x0;
          final double bh = b.y1 - b.y0;
          if (bw < 0.075 * imageWidth || bh < 0.075 * imageWidth) return false;
          final double ratio = bw / math.max(1.0, bh);
          return ratio >= 0.72 && ratio <= 1.38;
        }).length;
        hasStructuralAvatarCue = isNonWhiteCanvas && directSquareAvatars >= 2;
      }
      autoHit =
          requestedMode == RedactionMode.auto &&
          !hasCameraExif &&
          isChatCanvas &&
          (hasChatCue || hasStructuralAvatarCue);
      weakChatSuspected =
          requestedMode != RedactionMode.chat &&
          !autoHit &&
          !hasCameraExif &&
          isPhoneWidth &&
          bg.std < _bgStdMax &&
          (hasChatCue || hasTopTitleText);
    } else {
      autoHit =
          requestedMode == RedactionMode.auto &&
          !hasCameraExif &&
          isPhoneWidth &&
          aspect >= PolicyConstants.chatAutoMinAspectRatio &&
          (hasChatCue || hasTopTitleText);
      weakChatSuspected =
          requestedMode != RedactionMode.chat &&
          !autoHit &&
          !hasCameraExif &&
          aspect >= 1.6 &&
          (hasChatCue || hasTopTitleText);
    }

    final bool active = requestedMode == RedactionMode.chat || autoHit;
    if (!active) {
      return ChatLayoutDecision(
        shouldActivateChat: false,
        suspectedWeakChat: weakChatSuspected,
        boxes: const <RawDetectionBox>[],
      );
    }

    final List<RawDetectionBox> boxes = <RawDetectionBox>[];

    // 1. Top navigation bar: tight contact/group title box only (never full-width banner).
    final ({double topBarH, List<RawDetectionBox> titleBoxes}) topBar =
        _detectTopBarAndTitleBoxes(
          proxy: proxy,
          tokens: tokens,
          w: imageWidth,
          h: imageHeight,
        );
    final double topBarH = topBar.topBarH;
    boxes.addAll(topBar.titleBoxes);

    // 2. Bottom input bar protection (voice / input box / emoji / +).
    final double bottomBarY = _detectBottomInputBarY(
      proxy: proxy,
      tokens: tokens,
      w: imageWidth,
      h: imageHeight,
    );

    // 3. Individual left/right avatars & bubble-aligned fallback slots.
    final List<(double, double)> leftAvatarsY = <(double, double)>[];
    final List<(double, double)> rightAvatarsY = <(double, double)>[];

    if (proxy != null && bg != null) {
      _detectAvatarsFromProxy(
        proxy: proxy,
        bg: bg,
        w: imageWidth,
        h: imageHeight,
        topBarH: topBarH,
        bottomBarY: bottomBarY,
        boxes: boxes,
        leftAvatarsY: leftAvatarsY,
        rightAvatarsY: rightAvatarsY,
      );
    } else if (bottomBarY > topBarH + 16.0) {
      // Fallback when no pixel proxy is available (e.g. OCR-only unit tests).
      boxes.add(
        RawDetectionBox(
          x0: PolicyConstants.chatLeftAvatarX0Ratio * imageWidth,
          y0: topBarH,
          x1: PolicyConstants.chatLeftAvatarX1Ratio * imageWidth,
          y1: bottomBarY,
          source: MaskSource.chatUi,
          category: 'chat_left_avatar_col',
        ),
      );
      boxes.add(
        RawDetectionBox(
          x0: PolicyConstants.chatRightAvatarX0Ratio * imageWidth,
          y0: topBarH,
          x1: PolicyConstants.chatRightAvatarX1Ratio * imageWidth,
          y1: bottomBarY,
          source: MaskSource.chatUi,
          category: 'chat_right_avatar_col',
        ),
      );
    }

    // 4. Text-level chat PII (@mentions, forwarding title, quote prefix, group nicknames).
    for (final OcrTextToken tok in tokens) {
      if (tok.y1 <= topBarH || tok.y0 >= bottomBarY) continue;
      final String trimmed = tok.text.trim();
      if (trimmed.isEmpty) continue;
      if (_isTimestampToken(trimmed)) continue;

      final double charW = tok.width / math.max(1, tok.text.length);

      // 4a. @mention inside bubbles (up to 32 chars, excluding email '@' and stripping trailing punctuation)
      for (final RegExpMatch m in _atMentionRe.allMatches(tok.text)) {
        if (m.start > 0 && _emailLocalCharRe.hasMatch(tok.text[m.start - 1])) {
          continue;
        }
        int end = m.end;
        while (end > m.start + 1 &&
            _atTrailingPunct.contains(tok.text[end - 1])) {
          end--;
        }
        if (end <= m.start + 1) continue;
        final String handleText = tok.text.substring(m.start, end);
        final ({double x0, double x1}) span = _sliceTokenX(
          tok,
          charW,
          m.start,
          end,
        );
        boxes.add(
          RawDetectionBox(
            x0: span.x0,
            y0: tok.y0,
            x1: span.x1,
            y1: tok.y1,
            source: MaskSource.chatUi,
            category: 'chat_mention',
            matchedText: handleText,
          ),
        );
      }

      // 4b. Merged forwarding card title ("XX的聊天记录")
      if (_forwardTitleRe.hasMatch(trimmed)) {
        boxes.add(
          RawDetectionBox(
            x0: tok.x0,
            y0: tok.y0,
            x1: tok.x1,
            y1: tok.y1,
            source: MaskSource.chatUi,
            category: 'chat_forward_title',
            matchedText: trimmed,
          ),
        );
      }

      // 4c. Quote reply prefix before colon (<= 15 chars, inside bubble, excluding timestamps/URLs)
      final RegExpMatch? qm = _quotePrefixRe.firstMatch(tok.text);
      if (qm != null &&
          tok.x0 >= 0.16 * imageWidth &&
          tok.x0 <= 0.65 * imageWidth) {
        final String prefix = qm.group(1)!;
        final String afterColon = tok.text.substring(qm.end);
        final bool isDigits = RegExp(r'^\d+$').hasMatch(prefix);
        final bool isTimeLike =
            isDigits || _timeMinuteTailRe.hasMatch(afterColon);
        final bool isUrl =
            afterColon.startsWith('//') ||
            _urlSchemes.contains(prefix.toLowerCase());
        if (!isTimeLike && !isUrl) {
          final ({double x0, double x1}) span = _sliceTokenX(
            tok,
            charW,
            qm.start,
            qm.start + prefix.length,
          );
          boxes.add(
            RawDetectionBox(
              x0: span.x0,
              y0: tok.y0,
              x1: span.x1,
              y1: tok.y1,
              source: MaskSource.chatUi,
              category: 'chat_quote_nick',
              matchedText: prefix,
            ),
          );
        }
      }

      // 4d. Group chat sender nickname: sits outside bubbles directly on chat canvas bg_color.
      if (proxy != null &&
          bg != null &&
          tok.x0 >= 0.15 * imageWidth &&
          tok.x0 <= 0.32 * imageWidth &&
          tok.width <= 0.45 * imageWidth) {
        for (final (double ay0, double ay1) in leftAvatarsY) {
          final double avH = math.max(1.0, ay1 - ay0);
          if (tok.y0 >= ay0 - 0.15 * avH &&
              tok.y0 <= ay0 + 0.40 * avH &&
              tok.height <= 0.55 * avH) {
            if (_isTokenOnChatCanvasBg(
              proxy: proxy,
              bg: bg,
              x0: tok.x0,
              y0: tok.y0,
              x1: tok.x1,
              y1: tok.y1,
              imageWidth: imageWidth,
              imageHeight: imageHeight,
            )) {
              boxes.add(
                RawDetectionBox(
                  x0: tok.x0,
                  y0: tok.y0,
                  x1: tok.x1,
                  y1: tok.y1,
                  source: MaskSource.chatUi,
                  category: 'chat_group_nick',
                  matchedText: trimmed,
                ),
              );
            }
            break;
          }
        }
      }
    }

    return ChatLayoutDecision(
      shouldActivateChat: true,
      suspectedWeakChat: false,
      boxes: boxes,
    );
  }

  static ({double x0, double x1}) _sliceTokenX(
    OcrTextToken tok,
    double charW,
    int start,
    int end,
  ) {
    final double x0 = (start < tok.charBoxes.length)
        ? tok.charBoxes[start].x0
        : tok.x0 + charW * start;
    final double x1 = (end - 1 >= 0 && end - 1 < tok.charBoxes.length)
        ? tok.charBoxes[end - 1].x1
        : tok.x0 + charW * end;
    return (x0: x0, x1: x1);
  }

  static _BgSample _sampleEdgeBgAndStd(ProxyRgbImage proxy) {
    final int pw = proxy.width;
    final int ph = proxy.height;
    final Uint8List rgb = proxy.rgbBytes;
    final int y0 = math.min(ph - 1, (0.24 * pw).floor());
    final int stripW = math.max(2, (0.02 * pw).floor());

    final List<int> rs = <int>[];
    final List<int> gs = <int>[];
    final List<int> bs = <int>[];

    for (int y = y0; y < ph; y++) {
      final int rowBase = y * pw * 3;
      for (int x = 0; x < stripW; x++) {
        final int off = rowBase + x * 3;
        rs.add(rgb[off]);
        gs.add(rgb[off + 1]);
        bs.add(rgb[off + 2]);
      }
      for (int x = pw - stripW; x < pw; x++) {
        final int off = rowBase + x * 3;
        rs.add(rgb[off]);
        gs.add(rgb[off + 1]);
        bs.add(rgb[off + 2]);
      }
    }

    if (rs.isEmpty) {
      return const _BgSample(255.0, 255.0, 255.0, 255.0);
    }

    final List<int> rsSorted = List<int>.from(rs)..sort();
    final List<int> gsSorted = List<int>.from(gs)..sort();
    final List<int> bsSorted = List<int>.from(bs)..sort();
    final double bgR = rsSorted[rsSorted.length ~/ 2].toDouble();
    final double bgG = gsSorted[gsSorted.length ~/ 2].toDouble();
    final double bgB = bsSorted[bsSorted.length ~/ 2].toDouble();

    final List<double> dists = List<double>.generate(rs.length, (int i) {
      final double dr = (rs[i] - bgR).abs();
      final double dg = (gs[i] - bgG).abs();
      final double db = (bs[i] - bgB).abs();
      return math.max(dr, math.max(dg, db));
    });
    final List<double> distsSorted = List<double>.from(dists)..sort();
    final double cutoff = math.max(
      1.0,
      distsSorted[((distsSorted.length - 1) * 0.85).round()],
    );

    double sum = 0.0;
    double sumSq = 0.0;
    int count = 0;
    for (int i = 0; i < rs.length; i++) {
      if (dists[i] <= cutoff) {
        final double r = rs[i].toDouble();
        final double g = gs[i].toDouble();
        final double b = bs[i].toDouble();
        sum += r + g + b;
        sumSq += r * r + g * g + b * b;
        count += 3;
      }
    }
    if (count == 0) return _BgSample(bgR, bgG, bgB, 255.0);
    final double mean = sum / count;
    final double variance = math.max(0.0, (sumSq / count) - mean * mean);
    return _BgSample(bgR, bgG, bgB, math.sqrt(variance));
  }

  static ({double topBarH, List<RawDetectionBox> titleBoxes})
  _detectTopBarAndTitleBoxes({
    required ProxyRgbImage? proxy,
    required List<OcrTextToken> tokens,
    required double w,
    required double h,
  }) {
    double topBarH = math.min(h, 0.20 * w);

    if (proxy != null) {
      final int ph = proxy.height;
      final double scaleY = ph / h;
      final int searchLo = math.min(
        ph - 3,
        math.max(4, (0.10 * w * scaleY).round()),
      );
      final int searchHi = math.min(ph - 2, (0.27 * w * scaleY).round());
      if (searchHi > searchLo + 4) {
        int lastStrong = -1;
        for (int y = searchLo; y < searchHi; y++) {
          final double diff = _rowGrayMeanDiff(proxy, y, y - 1);
          if (diff > 6.0) {
            lastStrong = y;
          }
        }
        if (lastStrong >= 0) {
          topBarH = (lastStrong + 1) / scaleY;
        }
      }
    }

    double? firstTsY;
    final List<OcrTextToken> titleTokens = <OcrTextToken>[];
    for (final OcrTextToken tok in tokens) {
      if (tok.y0 > 0.32 * w) continue;
      final String trimmed = tok.text.trim();
      if (trimmed.isEmpty) continue;
      if (_isTimestampToken(trimmed)) {
        final double tsCx = 0.5 * (tok.x0 + tok.x1);
        if (tok.y0 >= 0.08 * w &&
            tsCx >= 0.25 * w &&
            tsCx <= 0.75 * w &&
            (firstTsY == null || tok.y0 < firstTsY)) {
          firstTsY = tok.y0;
        }
        continue;
      }
      final double cx = 0.5 * (tok.x0 + tok.x1);
      if (tok.y0 >= 0.06 * w &&
          tok.y0 <= 0.23 * w &&
          cx >= 0.15 * w &&
          cx <= 0.85 * w) {
        titleTokens.add(tok);
      }
    }

    if (titleTokens.isNotEmpty) {
      double titleBottom = titleTokens.first.y1;
      for (final OcrTextToken t in titleTokens) {
        if (t.y1 > titleBottom) titleBottom = t.y1;
      }
      final double needed = titleBottom + 0.015 * w;
      if (needed > topBarH) topBarH = needed;
    }

    if (firstTsY != null) {
      final double safeCap = math.max(0.10 * w, firstTsY - 4.0);
      if (topBarH > safeCap) topBarH = safeCap;
    }

    topBarH = topBarH.clamp(1.0, h);

    final List<RawDetectionBox> titleBoxes = <RawDetectionBox>[];
    if (titleTokens.isNotEmpty) {
      double minX = titleTokens.first.x0;
      double minY = titleTokens.first.y0;
      double maxX = titleTokens.first.x1;
      double maxY = titleTokens.first.y1;
      for (final OcrTextToken t in titleTokens) {
        if (t.x0 < minX) minX = t.x0;
        if (t.y0 < minY) minY = t.y0;
        if (t.x1 > maxX) maxX = t.x1;
        if (t.y1 > maxY) maxY = t.y1;
      }
      titleBoxes.add(
        RawDetectionBox(
          x0: math.max(0.08 * w, minX - 0.004 * w),
          y0: math.max(0.0, minY - 0.003 * w),
          x1: math.min(0.92 * w, maxX + 0.004 * w),
          y1: math.min(topBarH, maxY + 0.003 * w),
          source: MaskSource.chatUi,
          category: 'chat_header',
        ),
      );
    } else {
      final double navY0 = math.max(0.0, topBarH - 0.11 * w);
      titleBoxes.add(
        RawDetectionBox(
          x0: 0.18 * w,
          y0: navY0,
          x1: 0.82 * w,
          y1: topBarH,
          source: MaskSource.chatUi,
          category: 'chat_header',
        ),
      );
    }

    return (topBarH: topBarH, titleBoxes: titleBoxes);
  }

  static double _detectBottomInputBarY({
    required ProxyRgbImage? proxy,
    required List<OcrTextToken> tokens,
    required double w,
    required double h,
  }) {
    double bottomLimit = h;
    final double scanStartY = math.max(0.0, h - 0.24 * w);

    for (final OcrTextToken tok in tokens) {
      if (tok.y0 >= scanStartY && _inputBarHintRe.hasMatch(tok.text)) {
        bottomLimit = math.min(
          bottomLimit,
          math.max(scanStartY, tok.y0 - 0.04 * w),
        );
      }
    }

    if (proxy != null) {
      final int ph = proxy.height;
      final double scaleY = ph / h;
      final int pLo = math.max(2, (scanStartY * scaleY).round());
      final int pHi = math.max(pLo + 1, ph - (0.06 * w * scaleY).round());
      if (pHi > pLo + 4 && pHi < ph) {
        for (int y = pLo; y < pHi; y++) {
          if (_rowGrayMeanDiff(proxy, y, y - 1) > 5.0) {
            bottomLimit = math.min(bottomLimit, y / scaleY);
            break;
          }
        }
      }
    }

    return bottomLimit.clamp(0.0, h);
  }

  static void _detectAvatarsFromProxy({
    required ProxyRgbImage proxy,
    required _BgSample bg,
    required double w,
    required double h,
    required double topBarH,
    required double bottomBarY,
    required List<RawDetectionBox> boxes,
    required List<(double, double)> leftAvatarsY,
    required List<(double, double)> rightAvatarsY,
  }) {
    final int pw = proxy.width;
    final int ph = proxy.height;
    final Uint8List rgb = proxy.rgbBytes;
    final double scaleX = pw / w;
    final double scaleY = ph / h;
    final double invX = 1.0 / scaleX;
    final double invY = 1.0 / scaleY;

    final int topProxy = (topBarH * scaleY).round().clamp(0, ph);
    final int bottomProxy = (bottomBarY * scaleY).round().clamp(0, ph);
    if (bottomProxy <= topProxy + 4) return;

    final Uint8List fg = Uint8List(pw * ph);
    for (int y = topProxy; y < bottomProxy; y++) {
      final int row = y * pw;
      final int rgbRow = row * 3;
      for (int x = 0; x < pw; x++) {
        final int off = rgbRow + x * 3;
        final double dr = (rgb[off] - bg.r).abs();
        final double dg = (rgb[off + 1] - bg.g).abs();
        final double db = (rgb[off + 2] - bg.b).abs();
        if (math.max(dr, math.max(dg, db)) > _fgDiffThresh) {
          fg[row + x] = 1;
        }
      }
    }

    // Morphological close: radius=1 (3x3) for <=300px proxy so avatars (~0.017W gap
    // from adjacent bubbles) stay cleanly separated; radius=2..3 for wider proxies.
    final int radius = pw <= 300 ? 1 : (pw <= 420 ? 2 : 3);
    final Uint8List closed = _morphClose(fg, pw, ph, radius);

    // 8-connected components BFS.
    final Uint8List visited = Uint8List(pw * ph);
    final Int32List queue = Int32List(pw * ph);
    const List<int> dx8 = <int>[-1, 0, 1, -1, 1, -1, 0, 1];
    const List<int> dy8 = <int>[-1, -1, -1, 0, 0, 1, 1, 1];

    final double avatarHMin = 0.092 * w;
    final double avPad = 0.003 * w;
    final List<double> leftBubbleYs = <double>[];
    final List<double> rightBubbleYs = <double>[];
    double? measuredLeftX0;
    double? measuredLeftX1;
    double? measuredRightX0;
    double? measuredRightX1;

    for (int y = topProxy; y < bottomProxy; y++) {
      final int row = y * pw;
      for (int x = 0; x < pw; x++) {
        final int idx = row + x;
        if (closed[idx] == 0 || visited[idx] != 0) continue;

        int head = 0;
        int tail = 0;
        queue[tail++] = idx;
        visited[idx] = 1;
        int minX = x;
        int maxX = x;
        int minY = y;
        int maxY = y;

        while (head < tail) {
          final int cur = queue[head++];
          final int cx = cur % pw;
          final int cy = cur ~/ pw;
          if (cx < minX) minX = cx;
          if (cx > maxX) maxX = cx;
          if (cy < minY) minY = cy;
          if (cy > maxY) maxY = cy;

          for (int k = 0; k < 8; k++) {
            final int nx = cx + dx8[k];
            final int ny = cy + dy8[k];
            if (nx < 0 || ny < topProxy || nx >= pw || ny >= bottomProxy) {
              continue;
            }
            final int nIdx = ny * pw + nx;
            if (closed[nIdx] != 0 && visited[nIdx] == 0) {
              visited[nIdx] = 1;
              queue[tail++] = nIdx;
            }
          }
        }

        final int cw = maxX - minX + 1;
        final int ch = maxY - minY + 1;
        if (cw < 3 || ch < 3) continue;

        final double x0 = minX * invX;
        final double y0 = minY * invY;
        final double x1 = (maxX + 1) * invX;
        final double y1 = (maxY + 1) * invY;
        final double relX0 = x0 / w;
        final double relX1 = x1 / w;
        final double relW = (x1 - x0) / w;
        final double relH = (y1 - y0) / w;

        // Pass 1: Direct avatar square in left or right column.
        final bool isLeftCol =
            relX0 >= 0.005 && relX1 <= 0.165 && relW >= 0.03 && relW <= 0.155;
        final bool isRightCol =
            relX0 >= 0.835 && relX1 <= 0.995 && relW >= 0.03 && relW <= 0.155;
        if ((isLeftCol || isRightCol) && relH >= 0.03 && relH <= 0.15) {
          // Use exact measured pixel contour (+ tiny anti-alias pad) so masks tightly hug
          // each avatar without merging adjacent rows; only expand clipped light-edge avatars.
          final double rawW = x1 - x0;
          final double rawH = y1 - y0;
          final bool isFullSquare = rawW >= 0.075 * w && rawH >= 0.075 * w;
          final double avX0;
          final double avX1;
          final double avY0;
          final double avY1;
          if (isFullSquare) {
            avX0 = math.max(0.0, x0 - avPad);
            avX1 = math.min(w, x1 + avPad);
            avY0 = math.max(topBarH, y0 - avPad);
            avY1 = math.min(bottomBarY, y1 + avPad);
            if (isLeftCol) {
              measuredLeftX0 = avX0;
              measuredLeftX1 = avX1;
            } else {
              measuredRightX0 = avX0;
              measuredRightX1 = avX1;
            }
          } else {
            final double cyMid = 0.5 * (y0 + y1);
            final double boxH = math.min(
              0.12 * w,
              math.max(rawH + 2.0 * avPad, avatarHMin),
            );
            avY0 = math.max(topBarH, cyMid - 0.5 * boxH);
            avY1 = math.min(bottomBarY, avY0 + boxH);
            avX0 = isLeftCol ? 0.025 * w : 0.865 * w;
            avX1 = isLeftCol ? 0.135 * w : 0.975 * w;
          }
          boxes.add(
            RawDetectionBox(
              x0: avX0,
              y0: avY0,
              x1: avX1,
              y1: avY1,
              source: MaskSource.chatUi,
              category: isLeftCol ? 'chat_avatar_left' : 'chat_avatar_right',
            ),
          );
          if (isLeftCol) {
            leftAvatarsY.add((avY0, avY1));
          } else {
            rightAvatarsY.add((avY0, avY1));
          }
          continue;
        }

        final bool isCenteredCard =
            relX0 >= 0.14 && relX0 <= 0.25 && relX1 >= 0.75 && relX1 <= 0.86;
        final bool isRightBubble =
            relX1 >= 0.76 && relX1 <= 0.87 && relW >= 0.10 && relH >= 0.04;
        final bool isLeftBubble =
            relX0 >= 0.13 && relX0 <= 0.21 && relW >= 0.10 && relH >= 0.04;
        if (!isCenteredCard && isLeftBubble && !isRightBubble) {
          leftBubbleYs.add(y0);
        } else if (!isCenteredCard && isRightBubble && !isLeftBubble) {
          rightBubbleYs.add(y0);
        }
      }
    }

    // Pass 2: Fallback avatar slots ONLY near bubbles that have no direct avatar.
    final double fallbackLeftX0 = measuredLeftX0 ?? (0.025 * w);
    final double fallbackLeftX1 = measuredLeftX1 ?? (0.135 * w);
    final double fallbackRightX0 = measuredRightX0 ?? (0.865 * w);
    final double fallbackRightX1 = measuredRightX1 ?? (0.975 * w);
    final double fallbackLeftH = math.max(
      avatarHMin,
      fallbackLeftX1 - fallbackLeftX0,
    );
    final double fallbackRightH = math.max(
      avatarHMin,
      fallbackRightX1 - fallbackRightX0,
    );

    for (final double y0 in leftBubbleYs) {
      if (leftAvatarsY.any((pair) => (y0 - pair.$1).abs() <= 0.12 * w)) {
        continue;
      }
      final double avY0 = math.max(topBarH, y0 - avPad);
      final double avY1 = math.min(bottomBarY, avY0 + fallbackLeftH);
      boxes.add(
        RawDetectionBox(
          x0: fallbackLeftX0,
          y0: avY0,
          x1: fallbackLeftX1,
          y1: avY1,
          source: MaskSource.chatUi,
          category: 'chat_avatar_left_slot',
        ),
      );
      leftAvatarsY.add((avY0, avY1));
    }

    for (final double y0 in rightBubbleYs) {
      if (rightAvatarsY.any((pair) => (y0 - pair.$1).abs() <= 0.12 * w)) {
        continue;
      }
      final double avY0 = math.max(topBarH, y0 - avPad);
      final double avY1 = math.min(bottomBarY, avY0 + fallbackRightH);
      boxes.add(
        RawDetectionBox(
          x0: fallbackRightX0,
          y0: avY0,
          x1: fallbackRightX1,
          y1: avY1,
          source: MaskSource.chatUi,
          category: 'chat_avatar_right_slot',
        ),
      );
      rightAvatarsY.add((avY0, avY1));
    }
  }

  /// Separable rectangular morphological close (dilate then erode) in O(W*H*radius).
  static Uint8List _morphClose(Uint8List src, int w, int h, int r) {
    final Uint8List tmp = Uint8List(w * h);
    final Uint8List dil = Uint8List(w * h);
    final Uint8List tmp2 = Uint8List(w * h);
    final Uint8List out = Uint8List(w * h);

    // Dilate H
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        final int x0 = math.max(0, x - r);
        final int x1 = math.min(w - 1, x + r);
        int v = 0;
        for (int k = x0; k <= x1; k++) {
          if (src[row + k] != 0) {
            v = 1;
            break;
          }
        }
        tmp[row + x] = v;
      }
    }
    // Dilate V
    for (int y = 0; y < h; y++) {
      final int y0 = math.max(0, y - r);
      final int y1 = math.min(h - 1, y + r);
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        int v = 0;
        for (int k = y0; k <= y1; k++) {
          if (tmp[k * w + x] != 0) {
            v = 1;
            break;
          }
        }
        dil[row + x] = v;
      }
    }
    // Erode H
    for (int y = 0; y < h; y++) {
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        final int x0 = math.max(0, x - r);
        final int x1 = math.min(w - 1, x + r);
        int v = 1;
        for (int k = x0; k <= x1; k++) {
          if (dil[row + k] == 0) {
            v = 0;
            break;
          }
        }
        tmp2[row + x] = v;
      }
    }
    // Erode V
    for (int y = 0; y < h; y++) {
      final int y0 = math.max(0, y - r);
      final int y1 = math.min(h - 1, y + r);
      final int row = y * w;
      for (int x = 0; x < w; x++) {
        int v = 1;
        for (int k = y0; k <= y1; k++) {
          if (tmp2[k * w + x] == 0) {
            v = 0;
            break;
          }
        }
        out[row + x] = v;
      }
    }
    return out;
  }

  static bool _isTokenOnChatCanvasBg({
    required ProxyRgbImage proxy,
    required _BgSample bg,
    required double x0,
    required double y0,
    required double x1,
    required double y1,
    required double imageWidth,
    required double imageHeight,
  }) {
    final int pw = proxy.width;
    final int ph = proxy.height;
    final Uint8List rgb = proxy.rgbBytes;
    final double scaleX = pw / imageWidth;
    final double scaleY = ph / imageHeight;

    final int px0 = (x0 * scaleX).round().clamp(0, pw - 1);
    final int py0 = (y0 * scaleY).round().clamp(0, ph - 1);
    final int px1 = math.max(px0 + 1, (x1 * scaleX).round().clamp(1, pw));
    final int py1 = math.max(py0 + 1, (y1 * scaleY).round().clamp(1, ph));

    const int pad = 3;
    final int oy0 = math.max(0, py0 - pad);
    final int oy1 = math.min(ph, py1 + pad);
    final int ox0 = math.max(0, px0 - pad);
    final int ox1 = math.min(pw, px1 + pad);

    int total = 0;
    int matches = 0;

    void checkPixel(int x, int y) {
      final int off = (y * pw + x) * 3;
      final double dr = (rgb[off] - bg.r).abs();
      final double dg = (rgb[off + 1] - bg.g).abs();
      final double db = (rgb[off + 2] - bg.b).abs();
      total++;
      if (math.max(dr, math.max(dg, db)) <= _fgDiffThresh) {
        matches++;
      }
    }

    for (int y = oy0; y < py0; y++) {
      for (int x = ox0; x < ox1; x++) {
        checkPixel(x, y);
      }
    }
    for (int y = py1; y < oy1; y++) {
      for (int x = ox0; x < ox1; x++) {
        checkPixel(x, y);
      }
    }
    for (int y = py0; y < py1; y++) {
      for (int x = ox0; x < px0; x++) {
        checkPixel(x, y);
      }
      for (int x = px1; x < ox1; x++) {
        checkPixel(x, y);
      }
    }

    if (total == 0) return false;
    return (matches / total) >= 0.70;
  }

  static double _rowGrayMeanDiff(ProxyRgbImage proxy, int yA, int yB) {
    final int pw = proxy.width;
    final Uint8List rgb = proxy.rgbBytes;
    final int rowA = yA * pw * 3;
    final int rowB = yB * pw * 3;
    double sum = 0.0;
    for (int x = 0; x < pw; x++) {
      final int oA = rowA + x * 3;
      final int oB = rowB + x * 3;
      final double gA =
          0.299 * rgb[oA] + 0.587 * rgb[oA + 1] + 0.114 * rgb[oA + 2];
      final double gB =
          0.299 * rgb[oB] + 0.587 * rgb[oB + 1] + 0.114 * rgb[oB + 2];
      sum += (gA - gB).abs();
    }
    return sum / math.max(1, pw);
  }

  static bool _isTimestampToken(String text) =>
      _centerTimestampRe.hasMatch(text.trim());

  static bool _hasCenteredTimestamp(List<OcrTextToken> tokens, double pageW) {
    for (final OcrTextToken tok in tokens) {
      if (!_isTimestampToken(tok.text)) continue;
      final double cx = 0.5 * (tok.x0 + tok.x1);
      if (cx >= 0.25 * pageW && cx <= 0.75 * pageW) return true;
    }
    return false;
  }

  static bool _hasBottomInputHint(
    List<OcrTextToken> tokens,
    double w,
    double h,
  ) {
    final double scanStartY = math.max(0.0, h - 0.24 * w);
    for (final OcrTextToken tok in tokens) {
      if (tok.y0 >= scanStartY && _inputBarHintRe.hasMatch(tok.text)) {
        return true;
      }
    }
    return false;
  }

  static bool _matchesPhoneWidth(int widthPx) {
    for (final int w in PolicyConstants.commonPhoneScreenWidths) {
      if ((widthPx - w).abs() <= 16) return true;
    }
    return false;
  }

  static bool _hasTopBarTitleText(
    List<OcrTextToken> tokens,
    double imageWidth,
  ) {
    final double yMin = PolicyConstants.chatTopBarStartRatio * imageWidth;
    final double yMax = PolicyConstants.chatTopBarEndRatio * imageWidth;
    for (final OcrTextToken tok in tokens) {
      final String trimmed = tok.text.trim();
      if (trimmed.isEmpty || _isTimestampToken(trimmed)) continue;
      if (tok.centerY >= yMin && tok.centerY <= yMax) {
        return true;
      }
    }
    return false;
  }
}
