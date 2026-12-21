import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/core/box_normalizer.dart';
import 'package:pii_redactor_mobile/core/detectors/chat_layout_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/form_anchor_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/regex_detector.dart';
import 'package:pii_redactor_mobile/core/detectors/wordlist_detector.dart';
import 'package:pii_redactor_mobile/core/filename_generator.dart';
import 'package:pii_redactor_mobile/core/tiler_merger.dart';
import 'package:pii_redactor_mobile/core/types.dart';

void main() {
  group('RegexDetector (6 strong formats + cross-token merge + context)', () {
    const RegexDetector det = RegexDetector();

    test('validates CN ID Mod 11-2, Bank Card Luhn, and USCC Mod 31', () {
      expect(RegexDetector.isValidCnIdCard('11010519900307651X'), isFalse);
      // Compute valid CN ID: 11010119900307 -> check digit
      expect(RegexDetector.isValidCnIdCard('11010519491231002X'), isTrue);
      expect(RegexDetector.isValidCnIdCard('11010519900230002X'), isFalse);

      // Valid Luhn 16-digit card vs all-same digits vs 13-digit barcode
      expect(RegexDetector.isValidBankCard('6222021001112345670'), isTrue);
      expect(RegexDetector.isValidBankCard('0000000000000000'), isFalse);
      expect(RegexDetector.isValidBankCard('1234567890123'), isFalse);

      // Valid USCC Mod 31
      expect(RegexDetector.isValidUscc('91350100M000100Y43'), isTrue);
      expect(RegexDetector.isValidUscc('91350100M000100Y44'), isFalse);
    });

    test('merges cross-token grouped bank card and hyphenated phone', () {
      final List<OcrTextToken> tokens = <OcrTextToken>[
        const OcrTextToken(
          text: '卡号：6222 0210',
          confidence: 0.95,
          x0: 10,
          y0: 100,
          x1: 200,
          y1: 130,
        ),
        const OcrTextToken(
          text: '0111 2345 670',
          confidence: 0.95,
          x0: 210,
          y0: 102,
          x1: 420,
          y1: 130,
        ),
        const OcrTextToken(
          text: '手机 138-1234-5678',
          confidence: 0.96,
          x0: 10,
          y0: 160,
          x1: 300,
          y1: 190,
        ),
        const OcrTextToken(
          text: '邮箱 test.user@demo.cn 固话 020-87654321 病案号：MR20260088',
          confidence: 0.96,
          x0: 10,
          y0: 220,
          x1: 700,
          y1: 250,
        ),
      ];

      final List<RawDetectionBox> hits = det.detect(tokens);
      final Set<String> categories = hits.map((h) => h.category).toSet();
      expect(categories, contains('bank_card'));
      expect(categories, contains('mobile_phone'));
      expect(categories, contains('email'));
      expect(categories, contains('landline'));
      expect(categories, contains('context_label_id'));
    });
  });

  group('WordlistDetector', () {
    const WordlistDetector det = WordlistDetector();

    test('matches longest word first and respects allowlist', () {
      final List<OcrTextToken> tokens = <OcrTextToken>[
        const OcrTextToken(
          text: '患者张小宝就读实验小学，白细胞正常',
          confidence: 0.95,
          x0: 0,
          y0: 0,
          x1: 320,
          y1: 30,
        ),
      ];
      final List<RawDetectionBox> hits = det.detect(
        tokens: tokens,
        customWords: <String>['张小', '张小宝', '实验小学', '白细胞'],
        allowlist: <String>['白细胞'],
      );
      final Set<String?> texts = hits.map((h) => h.matchedText).toSet();
      expect(texts, contains('张小宝'));
      expect(texts, contains('实验小学'));
      expect(texts, isNot(contains('张小')));
      expect(texts, isNot(contains('白细胞')));
    });
  });

  group('FormAnchorDetector', () {
    const FormAnchorDetector det = FormAnchorDetector();

    test('Stage A splits inline colon and Stage B stops on stop-header & lab values', () {
      final List<OcrTextToken> tokens = <OcrTextToken>[
        // Stage A inline
        const OcrTextToken(
          text: '姓名：李四',
          confidence: 0.92,
          x0: 20,
          y0: 40,
          x1: 180,
          y1: 70,
        ),
        // Stage B right value then low-conf stop header
        const OcrTextToken(
          text: '就诊人',
          confidence: 0.95,
          x0: 20,
          y0: 100,
          x1: 100,
          y1: 130,
        ),
        const OcrTextToken(
          text: '王五',
          confidence: 0.90,
          x0: 115,
          y0: 100,
          x1: 175,
          y1: 130,
        ),
        const OcrTextToken(
          text: '性别',
          confidence: 0.45, // Low confidence stop header must still stop!
          x0: 190,
          y0: 100,
          x1: 240,
          y1: 130,
        ),
        // Strong anchor with NO right value -> unredactedStrongAnchors
        const OcrTextToken(
          text: '病案号',
          confidence: 0.95,
          x0: 20,
          y0: 170,
          x1: 100,
          y1: 200,
        ),
        const OcrTextToken(
          text: '6.45 mmol/L',
          confidence: 0.95,
          x0: 120,
          y0: 170,
          x1: 260,
          y1: 200,
        ),
      ];

      final FormAnchorResult res = det.detect(
        tokens: tokens,
        imageWidth: 1000,
        imageHeight: 1400,
      );
      expect(
        res.boxes.map((b) => b.matchedText),
        containsAll(<String>['李四', '王五']),
      );
      expect(res.boxes.map((b) => b.matchedText), isNot(contains('性别')));
      expect(res.unredactedStrongAnchors.length, 1);
    });
  });

  group('ChatLayoutDetector', () {
    const ChatLayoutDetector det = ChatLayoutDetector();

    test('auto-activates on phone screenshot without camera EXIF and masks @mention', () {
      final List<OcrTextToken> tokens = <OcrTextToken>[
        const OcrTextToken(
          text: '家庭群(6)',
          confidence: 0.95,
          x0: 420,
          y0: 110,
          x1: 660,
          y1: 155,
        ),
        const OcrTextToken(
          text: '好的 @张阿姨 明天见',
          confidence: 0.95,
          x0: 200,
          y0: 500,
          x1: 700,
          y1: 545,
        ),
      ];

      final ChatLayoutDecision decision = det.analyze(
        tokens: tokens,
        imageWidth: 1080,
        imageHeight: 2400,
        hasCameraExif: false,
        requestedMode: RedactionMode.auto,
      );
      expect(decision.shouldActivateChat, isTrue);
      expect(
        decision.boxes.map((b) => b.category),
        containsAll(<String>[
          'chat_header',
          'chat_left_avatar_col',
          'chat_right_avatar_col',
          'chat_mention',
        ]),
      );
    });
  });

  group('BoxNormalizer, TilerMerger & FilenameGenerator', () {
    test('normalizes with padPx, deduplicates overlapping tiles, and flags 4 risks', () {
      const BoxNormalizer norm = BoxNormalizer();
      final List<MaskRegion> masks = norm.normalize(
        rawBoxes: const <RawDetectionBox>[
          RawDetectionBox(
            x0: 100,
            y0: 100,
            x1: 200,
            y1: 130,
            source: MaskSource.regex,
          ),
          RawDetectionBox(
            x0: 101,
            y0: 101,
            x1: 201,
            y1: 131,
            source: MaskSource.regex,
          ),
        ],
        faceBoxes: const <NormalizedRect>[],
        barcodeBoxes: const <NormalizedRect>[],
        imageWidth: 1000,
        imageHeight: 1000,
      );
      const TilerMerger merger = TilerMerger();
      final List<MaskRegion> deduped = merger.deduplicateMasks(masks);
      expect(deduped.length, 1);

      final List<SuspectRegion> zeroContent = merger.evaluateRisks(
        tokens: const <OcrTextToken>[],
        activeMasks: const <MaskRegion>[],
        unredactedStrongAnchors: const <RawDetectionBox>[],
        suspectedWeakChat: false,
        isBlankPage: false,
        imageWidth: 1000,
        imageHeight: 1000,
      );
      expect(zeroContent.single.reason, ReviewReason.docZeroContent);
    });

    test('generates zero-plaintext TM_YYYYMMDD_HHMMSS filenames & extension mapping', () {
      final DateTime ts = DateTime(2026, 12, 15, 9, 5, 3);
      expect(
        FilenameGenerator.generate(timestamp: ts, extension: 'jpg'),
        'TM_20261215_090503.jpg',
      );
      expect(
        FilenameGenerator.generate(
          timestamp: ts,
          extension: '.pdf',
          batchIndex: 2,
        ),
        'TM_20261215_090503_02.pdf',
      );
      expect(
        FilenameGenerator.outputExtension(
          isPdf: false,
          sourceMimeType: 'image/heic',
          imageHeight: 3000,
        ),
        'jpg',
      );
      expect(
        FilenameGenerator.outputExtension(
          isPdf: false,
          sourceMimeType: 'image/jpeg',
          imageHeight: 8000,
        ),
        'png',
      );
    });
  });
}
