import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.g.dart';
import 'package:pii_redactor_mobile/core/detectors/chat_layout_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/form_anchor_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/regex_detector.dart';
import 'package:pii_redactor_mobile/core/inference_backend.dart';
import 'package:pii_redactor_mobile/core/policy_constants.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

ProxyRgbImage _buildUniformChatProxy() {
  const int w = 240;
  const int h = 520;
  final Uint8List rgb = Uint8List(w * h * 3);
  for (int i = 0; i < w * h; i++) {
    rgb[i * 3] = 237;
    rgb[i * 3 + 1] = 237;
    rgb[i * 3 + 2] = 237;
  }
  return ProxyRgbImage(width: w, height: h, rgbBytes: rgb);
}

void main() {
  group('PolicyConstants closed English wordlists & screen widths', () {
    test('exact counts and iPhone 16 Pro width 1206', () {
      expect(PolicyConstants.commonPhoneScreenWidths, contains(1206));
      expect(PolicyConstants.englishStrongAnchors.length, 17);
      expect(PolicyConstants.englishWideAnchors.length, 6);
      expect(PolicyConstants.englishAnchorBlocklist.length, 34);
      expect(PolicyConstants.englishStopHeaders.length, 24);
      // Verify duplicate '日期' was removed
      expect(
        PolicyConstants.stopHeaders.where((String s) => s == '日期').length,
        1,
      );
    });
  });

  group('Bug 1 & Bug 2: sourcePixelWidth & Dynamic Island status clock', () {
    test('1320x2868 downsampled to 1031x2240 activates auto-chat with sourcePixelWidth=1320 and keeps coordinates normalized to 1031x2240', () async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      bridge.headers[1] = const MediaHeader(
        sourceHandle: 1,
        mimeType: 'image/png',
        fileBytes: 500000,
        width: 1320,
        height: 2868,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: false,
      );

      final _DownsampledFakeBridge dsBridge = _DownsampledFakeBridge(
        frameW: 1031,
        frameH: 2240,
        proxy: _buildUniformChatProxy(),
      )..headers[1] = bridge.headers[1]!;

      const List<OcrTextToken> tokens = <OcrTextToken>[
        OcrTextToken(
          text: 'Alice',
          confidence: 0.96,
          x0: 420,
          y0: 140,
          x1: 610,
          y1: 185,
        ),
        OcrTextToken(
          text: '14:30',
          confidence: 0.95,
          x0: 460,
          y0: 280,
          x1: 570,
          y1: 315,
        ),
        OcrTextToken(
          text: 'Call me +1 415-555-0199',
          confidence: 0.95,
          x0: 200,
          y0: 500,
          x1: 720,
          y1: 540,
        ),
      ];

      final FakeFrameInferenceBackend backend = FakeFrameInferenceBackend(
        fixedResult: const FrameInferenceResult(
          tokens: tokens,
          faceBoxes: <NormalizedRect>[],
          barcodeBoxes: <NormalizedRect>[],
        ),
      );

      final VaultRepository vaultRepo = VaultRepository(dsBridge);
      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: dsBridge,
        vaultRepository: vaultRepo,
        inferenceBackend: backend,
      );

      await ctrl.startSessionFromHandles(<int>[1]);
      final PageEntry page = ctrl.activePage!;
      expect(page.width, 1031);
      expect(page.height, 2240);
      expect(page.effectiveMode, RedactionMode.chat);
      expect(page.autoActivatedChat, isTrue);

      // Verify normalized header box is centered around x=420..610 / 1031 (~0.407..0.591), NOT shifted by 1320!
      final MaskRegion headerMask = page.masks.firstWhere(
        (MaskRegion m) => m.category == 'chat_header',
      );
      expect(headerMask.rect.x0, greaterThan(0.38));
      expect(headerMask.rect.x1, lessThan(0.62));

      // Verify switchMode back to document and then auto preserves sourcePixelWidth recomputation
      ctrl.switchMode(RedactionMode.document);
      expect(ctrl.activePage!.effectiveMode, RedactionMode.document);
      ctrl.switchMode(RedactionMode.auto);
      expect(ctrl.activePage!.effectiveMode, RedactionMode.chat);

      // Verify addMaskTextToAllowlist recomputation also preserves sourcePixelWidth
      final MaskRegion phoneMask = ctrl.activePage!.masks.firstWhere(
        (MaskRegion m) => m.source == MaskSource.regex,
      );
      await ctrl.addMaskTextToAllowlist(phoneMask.id);
      expect(ctrl.activePage!.effectiveMode, RedactionMode.chat);

      await ctrl.disposeSession();
    });

    test('iPhone 16 Pro width 1206 matches phone width heuristic', () {
      const ChatLayoutDetector detector = ChatLayoutDetector();
      final ChatLayoutDecision decision = detector.analyze(
        tokens: const <OcrTextToken>[
          OcrTextToken(
            text: 'Bob',
            confidence: 0.95,
            x0: 360,
            y0: 120,
            x1: 520,
            y1: 165,
          ),
          OcrTextToken(
            text: '10:20',
            confidence: 0.95,
            x0: 380,
            y0: 260,
            x1: 500,
            y1: 295,
          ),
        ],
        imageWidth: 900,
        imageHeight:
            1300, // aspect 1.44 < 1.6, relies purely on sourcePixelWidth=1206
        hasCameraExif: false,
        requestedMode: RedactionMode.auto,
        proxyRgb: _buildUniformChatProxy(),
        sourcePixelWidth: 1206,
      );
      expect(decision.shouldActivateChat, isTrue);
    });

    test('Dynamic Island top-left status clock (9:41) does NOT truncate chat topBarH', () {
      const ChatLayoutDetector detector = ChatLayoutDetector();
      const double w = 1080;
      const double h = 2340;
      final ChatLayoutDecision decision = detector.analyze(
        tokens: const <OcrTextToken>[
          // Top-left Dynamic Island clock at y=95 (0.088*w >= 0.08*w), centerX = 90 (< 0.25*w)
          OcrTextToken(
            text: '9:41',
            confidence: 0.98,
            x0: 40,
            y0: 95,
            x1: 140,
            y1: 130,
          ),
          // Contact title below status bar
          OcrTextToken(
            text: 'Product Team',
            confidence: 0.96,
            x0: 340,
            y0: 145,
            x1: 740,
            y1: 195,
          ),
          // Centered message timestamp
          OcrTextToken(
            text: '14:30',
            confidence: 0.95,
            x0: 480,
            y0: 300,
            x1: 600,
            y1: 335,
          ),
        ],
        imageWidth: w,
        imageHeight: h,
        hasCameraExif: false,
        requestedMode: RedactionMode.chat,
      );
      expect(decision.shouldActivateChat, isTrue);
      final RawDetectionBox header = decision.boxes.firstWhere(
        (RawDetectionBox b) => b.category == 'chat_header',
      );
      // Header must cover the contact title (y1 >= 195), NOT be truncated to 91 by 9:41!
      expect(header.y1, greaterThanOrEqualTo(195.0));
    });
  });

  group('RegexDetector E.164 international phone numbers', () {
    const RegexDetector regex = RegexDetector();

    OcrTextToken tok(String text) => OcrTextToken(
      text: text,
      confidence: 0.96,
      x0: 10,
      y0: 10,
      x1: 10.0 + text.length * 12.0,
      y1: 34,
    );

    test('matches valid separated, unseparated, and OCR-adhered E.164', () {
      for (final String sample in <String>[
        '+1 415-555-0199',
        '+1 (415) 555-0199',
        '+44 20 7946 0958',
        '+14155550199',
        '+8613800138000',
        'Tel+1 415-555-0199',
      ]) {
        final List<RawDetectionBox> hits = regex.detect(<OcrTextToken>[
          tok(sample),
        ]);
        expect(
          hits.any((RawDetectionBox b) => b.category == 'e164_phone'),
          isTrue,
          reason: 'Expected E.164 hit for: $sample',
        );
      }
    });

    test('rejects thousands amounts, ISO dates, version strings, and bad left boundaries', () {
      for (final String negative in <String>[
        '+12,345,678',
        '+1 2026-12-17',
        '+1.2.3',
        '+10.20.30.40',
        '123+1 415-555-0199',
        '++1 415-555-0199',
        '+1234567', // only 7 digits
      ]) {
        final List<RawDetectionBox> hits = regex.detect(<OcrTextToken>[
          tok(negative),
        ]);
        expect(
          hits.any((RawDetectionBox b) => b.category == 'e164_phone'),
          isFalse,
          reason: 'Should NOT match E.164 for: $negative',
        );
      }
    });
  });

  group('FormAnchorDetector English anchors, blocklist, and stop headers', () {
    const FormAnchorDetector detector = FormAnchorDetector();

    test('matches English strong & wide anchors (multi-segment address) and strips leading prefix', () {
      const List<OcrTextToken> tokens = <OcrTextToken>[
        OcrTextToken(
          text: '*Full Name: Alice Johnson',
          confidence: 0.96,
          x0: 20,
          y0: 40,
          x1: 360,
          y1: 70,
        ),
        OcrTextToken(
          text: '1. Billing Address:',
          confidence: 0.96,
          x0: 20,
          y0: 100,
          x1: 220,
          y1: 130,
        ),
        OcrTextToken(
          text: '742 Evergreen Terrace',
          confidence: 0.95,
          x0: 240,
          y0: 100,
          x1: 480,
          y1: 130,
        ),
        OcrTextToken(
          text: 'Salt Lake City',
          confidence: 0.95,
          x0: 500,
          y0: 100,
          x1: 680,
          y1: 130,
        ),
      ];

      final FormAnchorResult res = detector.detect(
        tokens: tokens,
        imageWidth: 1000,
        imageHeight: 1400,
      );
      final List<String?> texts = res.boxes
          .map((RawDetectionBox b) => b.matchedText)
          .toList();
      expect(texts, contains('Alice Johnson'));
      expect(texts, contains('742 Evergreen Terrace'));
      // "Salt Lake City" must NOT be truncated by stop header "city"!
      expect(texts, contains('Salt Lake City'));
    });

    test('rejects blocklist headers and non-exact suffix headers', () {
      const List<OcrTextToken> tokens = <OcrTextToken>[
        OcrTextToken(
          text: 'Username: alice_dev',
          confidence: 0.96,
          x0: 20,
          y0: 40,
          x1: 280,
          y1: 70,
        ),
        OcrTextToken(
          text: 'Order ID: ORD-998877',
          confidence: 0.96,
          x0: 20,
          y0: 90,
          x1: 280,
          y1: 120,
        ),
        OcrTextToken(
          text: 'IP Address: 192.168.1.1',
          confidence: 0.96,
          x0: 20,
          y0: 140,
          x1: 300,
          y1: 170,
        ),
        // Suffix only (not exact phrase) -> must NOT match
        OcrTextToken(
          text: 'Company Full Name: Example Ltd',
          confidence: 0.96,
          x0: 20,
          y0: 190,
          x1: 360,
          y1: 220,
        ),
      ];

      final FormAnchorResult res = detector.detect(
        tokens: tokens,
        imageWidth: 1000,
        imageHeight: 1400,
      );
      expect(res.boxes, isEmpty);
    });

    test('whole-word English stop headers do NOT falsely truncate Agency or Sexton', () {
      const List<OcrTextToken> tokens = <OcrTextToken>[
        OcrTextToken(
          text: 'Home Address:',
          confidence: 0.96,
          x0: 20,
          y0: 40,
          x1: 180,
          y1: 70,
        ),
        OcrTextToken(
          text: 'Agency',
          confidence: 0.95,
          x0: 200,
          y0: 40,
          x1: 280,
          y1: 70,
        ),
        OcrTextToken(
          text: 'Sexton',
          confidence: 0.95,
          x0: 300,
          y0: 40,
          x1: 380,
          y1: 70,
        ),
        OcrTextToken(
          text: 'Gender:',
          confidence: 0.95,
          x0: 400,
          y0: 40,
          x1: 480,
          y1: 70,
        ),
        OcrTextToken(
          text: 'Female',
          confidence: 0.95,
          x0: 500,
          y0: 40,
          x1: 580,
          y1: 70,
        ),
      ];

      final FormAnchorResult res = detector.detect(
        tokens: tokens,
        imageWidth: 1000,
        imageHeight: 1400,
      );
      final List<String?> texts = res.boxes
          .map((RawDetectionBox b) => b.matchedText)
          .toList();
      expect(texts, containsAll(<String>['Agency', 'Sexton']));
      expect(texts, isNot(contains('Gender:')));
      expect(texts, isNot(contains('Female')));
    });
  });

  group('ChatLayoutDetector 32-char @handle & email exclusion', () {
    const ChatLayoutDetector detector = ChatLayoutDetector();

    test('matches 32-char @handle, strips trailing punctuation, and excludes email @', () {
      final ChatLayoutDecision decision = detector.analyze(
        tokens: const <OcrTextToken>[
          OcrTextToken(
            text: 'Group Chat',
            confidence: 0.95,
            x0: 360,
            y0: 100,
            x1: 720,
            y1: 150,
          ),
          OcrTextToken(
            text: 'Ping @overseas_handle_1234567890_abcd, and @bob_dev。',
            confidence: 0.95,
            x0: 200,
            y0: 400,
            x1: 900,
            y1: 440,
          ),
          OcrTextToken(
            text: 'Contact alice.smith@example.com for details',
            confidence: 0.95,
            x0: 200,
            y0: 500,
            x1: 900,
            y1: 540,
          ),
        ],
        imageWidth: 1080,
        imageHeight: 2160,
        hasCameraExif: false,
        requestedMode: RedactionMode.chat,
      );

      final List<String?> mentions = decision.boxes
          .where((RawDetectionBox b) => b.category == 'chat_mention')
          .map((RawDetectionBox b) => b.matchedText)
          .toList();
      expect(
        mentions,
        equals(<String>['@overseas_handle_1234567890_abcd', '@bob_dev']),
      );
    });
  });
}

class _DownsampledFakeBridge extends FakeNativeHostBridge {
  _DownsampledFakeBridge({
    required this.frameW,
    required this.frameH,
    required this.proxy,
  });

  final int frameW;
  final int frameH;
  final ProxyRgbImage proxy;

  @override
  Future<FrameInfoDto> decodeInferenceFrame(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2240,
    int cropTop = -1,
    int cropHeight = -1,
  }) async {
    return FrameInfoDto(
      frameHandle: sourceHandle * 100 + pageIndex + 1,
      width: frameW,
      height: frameH,
    );
  }

  @override
  Future<ProxyRgbImage?> extractFrameProxyRgb(
    int frameHandle, {
    int maxWidth = 240,
  }) async => proxy;
}
