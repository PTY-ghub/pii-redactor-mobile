import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/detectors/chat_layout_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/wordlist_detector.dart';
import 'package:pii_redactor_mobile/core/inference_backend.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

/// Builds a synthetic WeChat-like 240x480 RGB proxy image with:
/// - `#EDEDED` uniform chat background
/// - Top nav bar (`y < 48`) with a divider line at `y = 47`
/// - Bottom input bar (`y >= 435`) with a divider line at `y = 435`
/// - One left avatar (`x: 5..33, y: 80..108`) in dark blue
/// - One left white message bubble (`x: 42..165, y: 98..130`)
/// - One right avatar (`x: 206..234, y: 160..188`) in dark green
/// - One right green message bubble (`x: 90..198, y: 160..192`)
ProxyRgbImage _buildSyntheticWeChatProxy() {
  const int w = 240;
  const int h = 480;
  final Uint8List rgb = Uint8List(w * h * 3);

  void fillRect(int x0, int y0, int x1, int y1, int r, int g, int b) {
    for (int y = y0; y < y1; y++) {
      for (int x = x0; x < x1; x++) {
        final int off = (y * w + x) * 3;
        rgb[off] = r;
        rgb[off + 1] = g;
        rgb[off + 2] = b;
      }
    }
  }

  // Uniform #EDEDED chat canvas
  fillRect(0, 0, w, h, 237, 237, 237);
  // Top nav bar divider
  fillRect(0, 47, w, 48, 210, 210, 210);
  // Bottom input bar divider & surface
  fillRect(0, 435, w, 436, 200, 200, 200);
  fillRect(0, 436, w, h, 247, 247, 247);
  // Left avatar
  fillRect(5, 80, 33, 108, 40, 80, 140);
  // Left white bubble (below group nickname)
  fillRect(42, 98, 165, 130, 255, 255, 255);
  // Right avatar
  fillRect(206, 160, 234, 188, 30, 120, 60);
  // Right green bubble
  fillRect(90, 160, 198, 192, 149, 236, 105);

  return ProxyRgbImage(width: w, height: h, rgbBytes: rgb);
}

// Uses FakeFrameInferenceBackend with a Completer gate for progressive detection testing.

void main() {
  group('WordlistDetector v0.3.4 recall improvements', () {
    const WordlistDetector detector = WordlistDetector();

    test('matches PCB across case, fullwidth, spaced, and split tokens', () {
      final List<OcrTextToken> tokens = <OcrTextToken>[
        const OcrTextToken(
          text: '主板pcb设计图',
          confidence: 0.95,
          x0: 10,
          y0: 10,
          x1: 180,
          y1: 34,
        ),
        const OcrTextToken(
          text: 'ＰＣＢ打样',
          confidence: 0.92,
          x0: 10,
          y0: 50,
          x1: 150,
          y1: 74,
        ),
        const OcrTextToken(
          text: 'P C B',
          confidence: 0.90,
          x0: 10,
          y0: 90,
          x1: 110,
          y1: 114,
        ),
        // Split across two same-line tokens: "PC" + "B-2026"
        const OcrTextToken(
          text: 'PC',
          confidence: 0.91,
          x0: 10,
          y0: 130,
          x1: 40,
          y1: 154,
        ),
        const OcrTextToken(
          text: 'B-2026',
          confidence: 0.91,
          x0: 42,
          y0: 130,
          x1: 120,
          y1: 154,
        ),
      ];

      final List<RawDetectionBox> hits = detector.detect(
        tokens: tokens,
        customWords: const <String>['PCB'],
        allowlist: const <String>[],
      );

      expect(hits.length, 4);
      expect(hits.every((h) => h.source == MaskSource.wordlist), isTrue);
    });
  });

  group('ChatLayoutDetector desktop parity', () {
    const ChatLayoutDetector detector = ChatLayoutDetector();

    test(
      'pixel proxy detects tight title, individual avatars, group nick, '
      'quote prefix, forward title, @mention, and protects 1-on-1 bubble text',
      () {
        final ProxyRgbImage proxy = _buildSyntheticWeChatProxy();
        // Image is 1080x2160 (4.5x scale of 240x480 proxy)
        const double w = 1080.0;
        const double h = 2160.0;

        final List<OcrTextToken> tokens = <OcrTextToken>[
          // Top bar contact title (centered around y=140)
          const OcrTextToken(
            text: '研发核心群(8)',
            confidence: 0.96,
            x0: 360,
            y0: 120,
            x1: 720,
            y1: 170,
          ),
          // Centered timestamp (must trigger auto-chat AND NOT be redacted)
          const OcrTextToken(
            text: '昨天 14:30',
            confidence: 0.95,
            x0: 430,
            y0: 260,
            x1: 650,
            y1: 295,
          ),
          // Group sender nickname sitting on #EDEDED canvas right of left avatar (proxy y~82..90 -> 369..405)
          const OcrTextToken(
            text: '张工',
            confidence: 0.94,
            x0: 195,
            y0: 368,
            x1: 285,
            y1: 404,
          ),
          // Message text INSIDE white bubble (proxy y~104..122 -> 468..549) - must NOT be redacted as group nick
          const OcrTextToken(
            text: '收到没问题',
            confidence: 0.95,
            x0: 210,
            y0: 468,
            x1: 450,
            y1: 520,
          ),
          // Quote reply prefix + @mention inside bubble
          const OcrTextToken(
            text: '李四：请 @王五 看下',
            confidence: 0.95,
            x0: 210,
            y0: 900,
            x1: 620,
            y1: 945,
          ),
          // Forwarding card title
          const OcrTextToken(
            text: '张三的聊天记录',
            confidence: 0.95,
            x0: 210,
            y0: 1050,
            x1: 540,
            y1: 1095,
          ),
          // URL with colon must NOT trigger quote prefix
          const OcrTextToken(
            text: 'https://example.com',
            confidence: 0.95,
            x0: 210,
            y0: 1200,
            x1: 620,
            y1: 1245,
          ),
          // Bottom input bar hint
          const OcrTextToken(
            text: '按住 说话',
            confidence: 0.95,
            x0: 360,
            y0: 2020,
            x1: 720,
            y1: 2070,
          ),
        ];

        final ChatLayoutDecision decision = detector.analyze(
          tokens: tokens,
          imageWidth: w,
          imageHeight: h,
          hasCameraExif: false,
          requestedMode: RedactionMode.auto,
          proxyRgb: proxy,
        );

        expect(decision.shouldActivateChat, isTrue);

        final List<RawDetectionBox> headers = decision.boxes
            .where((b) => b.category == 'chat_header')
            .toList();
        expect(headers.length, 1);
        // Tight title box: must NOT span full width 0..1080!
        expect(headers.first.x0, greaterThan(100.0));
        expect(headers.first.x1, lessThan(980.0));

        final List<RawDetectionBox> leftAvatars = decision.boxes
            .where((b) => b.category == 'chat_avatar_left')
            .toList();
        final List<RawDetectionBox> rightAvatars = decision.boxes
            .where((b) => b.category == 'chat_avatar_right')
            .toList();
        expect(leftAvatars.length, 1);
        expect(rightAvatars.length, 1);
        // Individual square avatars, NOT full-height columns!
        expect(leftAvatars.first.y1 - leftAvatars.first.y0, lessThan(200.0));
        expect(rightAvatars.first.y1 - rightAvatars.first.y0, lessThan(200.0));

        // Group nickname on canvas bg IS redacted; 1-on-1 bubble body text is NOT.
        final List<RawDetectionBox> groupNicks = decision.boxes
            .where((b) => b.category == 'chat_group_nick')
            .toList();
        expect(groupNicks.map((b) => b.matchedText), contains('张工'));
        expect(groupNicks.map((b) => b.matchedText), isNot(contains('收到没问题')));

        // Quote prefix, @mention, and forwarding title are redacted; URL & timestamp are NOT.
        expect(
          decision.boxes
              .where((b) => b.category == 'chat_quote_nick')
              .map((b) => b.matchedText),
          equals(<String>['李四']),
        );
        expect(
          decision.boxes
              .where((b) => b.category == 'chat_mention')
              .map((b) => b.matchedText),
          equals(<String>['@王五']),
        );
        expect(
          decision.boxes
              .where((b) => b.category == 'chat_forward_title')
              .map((b) => b.matchedText),
          equals(<String>['张三的聊天记录']),
        );
      },
    );

    test('auto-activates chat mode from structural avatars even when faint timestamps/input hints are missed by OCR', () {
      final ProxyRgbImage proxy = _buildSyntheticWeChatProxy();
      const List<OcrTextToken> tokens = <OcrTextToken>[
        OcrTextToken(
          text: '东卉',
          confidence: 0.96,
          x0: 460,
          y0: 120,
          x1: 620,
          y1: 170,
        ),
        OcrTextToken(
          text: '内容怎么样',
          confidence: 0.95,
          x0: 210,
          y0: 468,
          x1: 450,
          y1: 520,
        ),
      ];

      final ChatLayoutDecision decision = detector.analyze(
        tokens: tokens,
        imageWidth: 1080.0,
        imageHeight: 2160.0,
        hasCameraExif: false,
        requestedMode: RedactionMode.auto,
        proxyRgb: proxy,
      );

      expect(decision.shouldActivateChat, isTrue);
      expect(
        decision.boxes.where((b) => b.category == 'chat_avatar_left').length,
        1,
      );
      expect(
        decision.boxes.where((b) => b.category == 'chat_avatar_right').length,
        1,
      );
    });
  });

  group('RedactionSessionController progressive background detection', () {
    test(
      'returns immediately in detecting state when backgroundDetection=true',
      () async {
        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        final Completer<void> gate = Completer<void>();
        final FakeFrameInferenceBackend backend = FakeFrameInferenceBackend(
          onInfer: (_) async {
            await gate.future;
            return const FrameInferenceResult(
              tokens: <OcrTextToken>[],
              faceBoxes: <NormalizedRect>[],
              barcodeBoxes: <NormalizedRect>[],
            );
          },
        );
        bridge.headers[1] = const MediaHeader(
          sourceHandle: 1,
          mimeType: 'image/jpeg',
          fileBytes: 1024,
          width: 1000,
          height: 1400,
          pageCount: 1,
          isPdf: false,
          isAnimated: false,
          hasCameraExif: false,
        );
        bridge.headers[2] = const MediaHeader(
          sourceHandle: 2,
          mimeType: 'image/jpeg',
          fileBytes: 1024,
          width: 1000,
          height: 1400,
          pageCount: 1,
          isPdf: false,
          isAnimated: false,
          hasCameraExif: false,
        );

        final RedactionSessionController ctrl = RedactionSessionController(
          bridge: bridge,
          vaultRepository: VaultRepository(bridge),
          inferenceBackend: backend,
        );

        // Must return immediately without waiting for gate!
        await ctrl.startSessionFromHandles(<int>[
          1,
          2,
        ], backgroundDetection: true);
        expect(ctrl.state, SessionState.detecting);
        expect(ctrl.isDetecting, isTrue);
        expect(ctrl.detectTotalPages, 2);
        expect(ctrl.detectCompletedPages, 0);

        // Release detection gate and verify completion.
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(ctrl.state, SessionState.editing);
        expect(ctrl.isDetecting, isFalse);
        expect(ctrl.detectCompletedPages, 2);
        ctrl.dispose();
      },
    );
  });
}
