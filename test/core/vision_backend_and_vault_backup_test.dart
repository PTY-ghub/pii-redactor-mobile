import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.g.dart';
import 'package:pii_redactor_mobile/core/detectors/regex_detector.dart';
import 'package:pii_redactor_mobile/core/inference_backend.dart';
import 'package:pii_redactor_mobile/core/pipeline_isolate.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

class _FakeVisionApi extends VisionInferenceHostApi {
  final List<bool> receivedForceFast = <bool>[];
  VisionFrameResultDto Function(int frameHandle, bool forceFast)? handler;

  @override
  Future<VisionFrameResultDto> detectFrameWithVision(
    int frameHandle,
    bool forceFast,
  ) async {
    receivedForceFast.add(forceFast);
    if (handler != null) {
      return handler!(frameHandle, forceFast);
    }
    return VisionFrameResultDto(
      tokens: <VisionTextTokenDto>[],
      faceBoxes: <NormalizedBoxDto>[],
      barcodeBoxes: <NormalizedBoxDto>[],
      usedFastFallback: false,
      elapsedMs: 120,
    );
  }
}

void main() {
  group('VisionFrameInferenceBackend UTF-16 unpacking & circuit breaker', () {
    test('unpacks 4*text.length charBoxesFlat for Emoji-prefixed phone number without leftward shift', () async {
      // '🇺🇸' has 4 UTF-16 code units; '+1 415-555-0199' starts at UTF-16 index 4.
      const String text = '🇺🇸+1 415-555-0199';
      expect(text.length, 19);

      final Float64List flat = Float64List(text.length * 4);
      for (int i = 0; i < text.length; i++) {
        flat[i * 4] = 100.0 + i * 10.0;
        flat[i * 4 + 1] = 50.0;
        flat[i * 4 + 2] = 100.0 + (i + 1) * 10.0;
        flat[i * 4 + 3] = 80.0;
      }

      final _FakeVisionApi api = _FakeVisionApi()
        ..handler = (_, _) => VisionFrameResultDto(
          tokens: <VisionTextTokenDto>[
            VisionTextTokenDto(
              text: text,
              confidence: 0.94,
              x0: 100.0,
              y0: 50.0,
              x1: 290.0,
              y1: 80.0,
              charBoxesFlat: flat,
            ),
          ],
          faceBoxes: <NormalizedBoxDto>[
            NormalizedBoxDto(x0: 0.1, y0: 0.1, x1: 0.3, y1: 0.3),
          ],
          barcodeBoxes: <NormalizedBoxDto>[
            NormalizedBoxDto(x0: 0.6, y0: 0.6, x1: 0.8, y1: 0.8),
          ],
          usedFastFallback: false,
          elapsedMs: 185,
        );

      final VisionFrameInferenceBackend backend = VisionFrameInferenceBackend(
        api: api,
      );
      final FrameInferenceResult res = await backend.inferFrame(
        FrameInfoDto(frameHandle: 1, width: 1000, height: 1400),
      );

      expect(res.tokens.length, 1);
      expect(res.tokens.first.charBoxes.length, text.length);
      expect(res.faceBoxes.length, 1);
      expect(res.barcodeBoxes.length, 1);
      expect(res.elapsedMs, 185);

      // RegexDetector must map '+1 415-555-0199' starting at UTF-16 index 4 -> x0 == 140.0!
      const RegexDetector regex = RegexDetector();
      final List<RawDetectionBox> hits = regex.detect(res.tokens);
      final RawDetectionBox e164Hit = hits.firstWhere(
        (RawDetectionBox b) => b.category == 'e164_phone',
      );
      expect(e164Hit.x0, closeTo(140.0, 0.01));
      expect(e164Hit.x1, closeTo(290.0, 0.01));
    });

    test('latches forceFast=true after single usedFastFallback and resets on resetSession()', () async {
      int call = 0;
      final _FakeVisionApi api = _FakeVisionApi()
        ..handler = (_, bool forceFast) {
          call++;
          return VisionFrameResultDto(
            tokens: <VisionTextTokenDto>[],
            faceBoxes: <NormalizedBoxDto>[],
            barcodeBoxes: <NormalizedBoxDto>[],
            usedFastFallback: call == 1 || forceFast,
            elapsedMs: 50,
          );
        };

      final VisionFrameInferenceBackend backend = VisionFrameInferenceBackend(
        api: api,
      );
      final FrameInfoDto frame = FrameInfoDto(
        frameHandle: 1,
        width: 1000,
        height: 1400,
      );

      await backend.inferFrame(frame);
      await backend.inferFrame(frame);
      expect(api.receivedForceFast, equals(<bool>[false, true]));
      expect(backend.forceFast, isTrue);

      backend.resetSession();
      expect(backend.forceFast, isFalse);

      await backend.inferFrame(frame);
      expect(api.receivedForceFast, equals(<bool>[false, true, false]));
    });

    test('maps PlatformException with OSStatus details into RedactionException.nativeOsStatus', () async {
      final _FakeVisionApi api = _FakeVisionApi()
        ..handler = (_, _) => throw PlatformException(
          code: 'ERR_VISION_INFERENCE_FAILED',
          message: 'vision failed',
          details: -34018,
        );

      final VisionFrameInferenceBackend backend = VisionFrameInferenceBackend(
        api: api,
      );
      try {
        await backend.inferFrame(
          FrameInfoDto(frameHandle: 1, width: 100, height: 100),
        );
        fail('Expected RedactionException');
      } on RedactionException catch (e) {
        expect(e.errorCode, ErrorCode.errVisionInferenceFailed);
        expect(e.nativeOsStatus, -34018);
        expect(e.toString(), contains('-34018'));
      }

      // Verify parseNativeOsStatus helper formats
      expect(parseNativeOsStatus(-25300), -25300);
      expect(parseNativeOsStatus('-34018'), -34018);
      expect(parseNativeOsStatus(<String, Object>{'osStatus': -50}), -50);
      expect(parseNativeOsStatus(null), isNull);
    });

    test('Vision backend calibrates discrete 0.5 confidence without false header/page alarms while keeping blurry warning', () async {
      final Directory tmpDir = await Directory.systemTemp.createTemp(
        'pii_vision_conf_',
      );
      addTearDown(() => tmpDir.delete(recursive: true));

      final FakeNativeHostBridge bridge = FakeNativeHostBridge(
        runtimePaths: RuntimePaths(
          cacheDir: tmpDir.path,
          dataDir: tmpDir.path,
          modelsDir: tmpDir.path,
        ),
      );
      final DetectionPipeline visionPipeline = DetectionPipeline(
        bridge: bridge,
        inferenceBackend: VisionFrameInferenceBackend(api: _FakeVisionApi()),
      );
      final DetectionPipeline defaultPipeline = DetectionPipeline(
        bridge: bridge,
      );

      // Crisp CJK lab report under Apple Vision: discrete 0.5 for normal CJK/table
      // and 1 tiny 0.3 status-bar glyph (20% of tokens).
      const List<OcrTextToken> crispVisionTokens = <OcrTextToken>[
        OcrTextToken(
          text: '检验报告单',
          confidence: 0.50,
          x0: 120,
          y0: 80,
          x1: 420,
          y1: 120,
        ),
        OcrTextToken(
          text: '姓名：张三',
          confidence: 0.50,
          x0: 60,
          y0: 150,
          x1: 240,
          y1: 190,
        ),
        OcrTextToken(
          text: '40',
          confidence: 0.30,
          x0: 880,
          y0: 20,
          x1: 930,
          y1: 50,
        ),
        OcrTextToken(
          text: '抗生素敏感性',
          confidence: 0.50,
          x0: 60,
          y0: 500,
          x1: 320,
          y1: 540,
        ),
        OcrTextToken(
          text: '结果正常',
          confidence: 1.00,
          x0: 60,
          y0: 700,
          x1: 260,
          y1: 740,
        ),
      ];

      final PageAnalysisOutput visionOut = visionPipeline.applyRules(
        tokens: crispVisionTokens,
        faceBoxes: const <NormalizedRect>[],
        barcodeBoxes: const <NormalizedRect>[],
        imageWidth: 1000,
        imageHeight: 1400,
        hasCameraExif: false,
        requestedMode: RedactionMode.document,
        vault: VaultData.empty,
      );
      expect(
        visionOut.suspects.map((s) => s.reason),
        isNot(contains(ReviewReason.headerOrPageLowOcrConf)),
      );

      // Same 0.5 tokens under Android/default PaddleOCR baseline MUST still warn.
      final PageAnalysisOutput androidOut = defaultPipeline.applyRules(
        tokens: crispVisionTokens,
        faceBoxes: const <NormalizedRect>[],
        barcodeBoxes: const <NormalizedRect>[],
        imageWidth: 1000,
        imageHeight: 1400,
        hasCameraExif: false,
        requestedMode: RedactionMode.document,
        vault: VaultData.empty,
      );
      expect(
        androidOut.suspects.map((s) => s.reason),
        contains(ReviewReason.headerOrPageLowOcrConf),
      );

      // Genuinely blurry page under Vision (header avg 0.30 < 0.45) MUST still warn.
      final PageAnalysisOutput blurryVisionOut = visionPipeline.applyRules(
        tokens: const <OcrTextToken>[
          OcrTextToken(
            text: '模糊表头',
            confidence: 0.30,
            x0: 100,
            y0: 80,
            x1: 400,
            y1: 120,
          ),
          OcrTextToken(
            text: '模糊正文',
            confidence: 0.30,
            x0: 100,
            y0: 600,
            x1: 400,
            y1: 640,
          ),
        ],
        faceBoxes: const <NormalizedRect>[],
        barcodeBoxes: const <NormalizedRect>[],
        imageWidth: 1000,
        imageHeight: 1400,
        hasCameraExif: false,
        requestedMode: RedactionMode.document,
        vault: VaultData.empty,
      );
      expect(
        blurryVisionOut.suspects.map((s) => s.reason),
        contains(ReviewReason.headerOrPageLowOcrConf),
      );
    });
  });

  group('ErrorCode completeness (6 new codes)', () {
    test(
      'all ErrorCode values round-trip and unknown maps to errUnknownNative',
      () {
        expect(ErrorCode.values.length, 16);
        for (final ErrorCode code in ErrorCode.values) {
          expect(ErrorCode.fromNativeCode(code.code), code);
          expect(code.messageZh.isNotEmpty, isTrue);
        }
        expect(ErrorCode.fromNativeCode(null), ErrorCode.errUnknownNative);
        expect(
          ErrorCode.fromNativeCode('ERR_NON_EXISTENT'),
          ErrorCode.errUnknownNative,
        );
      },
    );
  });

  group('VaultRepository .piivault v1 export & import', () {
    late Directory tempDir;
    late FakeNativeHostBridge bridge;
    late VaultRepository repo;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pii_vault_backup_test_');
      bridge = FakeNativeHostBridge(
        runtimePaths: RuntimePaths(
          modelsDir: tempDir.path,
          dataDir: tempDir.path,
          cacheDir: tempDir.path,
        ),
      );
      repo = VaultRepository(bridge);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('exportBackupFile writes to exports/vault_<epochMs>/vault_backup_*.piivault', () async {
      await repo.save(
        const VaultData(
          customWords: <String>['张三', 'Acme Corp'],
          allowlist: <String>['示例公司'],
        ),
      );
      final DateTime fixedNow = DateTime(2026, 12, 22, 10, 30, 45);
      final String path = await repo.exportBackupFile(
        'StrongPass#2026',
        now: fixedNow,
      );
      expect(
        path.replaceAll('\\', '/'),
        contains(
          '/exports/vault_${fixedNow.millisecondsSinceEpoch}/vault_backup_20261222_103045.piivault',
        ),
      );
      expect(await File(path).exists(), isTrue);
    });

    test(
      'short passphrase (< 8 chars) fails closed before export or import',
      () async {
        await expectLater(
          () => repo.exportBackupFile('short7!'),
          throwsA(
            isA<RedactionException>().having(
              (RedactionException e) => e.errorCode,
              'errorCode',
              ErrorCode.errVaultBackupAuthFailed,
            ),
          ),
        );
        await expectLater(
          () => repo.importBackupFromPicker(
            '1234567',
            mode: VaultImportMode.merge,
          ),
          throwsA(
            isA<RedactionException>().having(
              (RedactionException e) => e.errorCode,
              'errorCode',
              ErrorCode.errVaultBackupAuthFailed,
            ),
          ),
        );
      },
    );

    test(
      'cancelled picker returns null without modifying existing vault',
      () async {
        await repo.save(
          const VaultData(customWords: <String>['保留词'], allowlist: <String>[]),
        );
        bridge.nextBackupEnvelopeToPick = null;
        final VaultData? res = await repo.importBackupFromPicker(
          'StrongPass#2026',
          mode: VaultImportMode.replace,
        );
        expect(res, isNull);
        final VaultData after = await repo.load();
        expect(after.customWords, equals(<String>['保留词']));
      },
    );

    test('merge mode unions sets with allowlist taking precedence; replace mode overwrites', () async {
      // Export a backup containing "ConflictWord" in customWords and "AllowOnly" in allowlist.
      await repo.save(
        const VaultData(
          customWords: <String>['IncomingWord', 'ConflictWord'],
          allowlist: <String>['AllowOnly'],
        ),
      );
      final String backupPath = await repo.exportBackupFile('StrongPass#2026');
      final String envelope = await File(backupPath).readAsString();

      // Now set local vault with "LocalWord" in customWords and "conflictword" in allowlist.
      await repo.save(
        const VaultData(
          customWords: <String>['LocalWord'],
          allowlist: <String>['conflictword'],
        ),
      );

      bridge.nextBackupEnvelopeToPick = envelope;
      final VaultData? merged = await repo.importBackupFromPicker(
        'StrongPass#2026',
        mode: VaultImportMode.merge,
      );
      expect(merged, isNotNull);
      expect(
        merged!.customWords,
        containsAll(<String>['LocalWord', 'IncomingWord']),
      );
      // Allowlist precedence: 'ConflictWord' must be excluded from customWords!
      expect(merged.customWords, isNot(contains('ConflictWord')));
      expect(
        merged.allowlist,
        containsAll(<String>['conflictword', 'AllowOnly']),
      );

      // Replace mode overwrites local vault with backup contents.
      final VaultData? replaced = await repo.importBackupFromPicker(
        'StrongPass#2026',
        mode: VaultImportMode.replace,
      );
      expect(replaced, isNotNull);
      expect(
        replaced!.customWords,
        equals(<String>['IncomingWord', 'ConflictWord']),
      );
      expect(replaced.allowlist, equals(<String>['AllowOnly']));
    });

    test('wrong passphrase or corrupted envelope fails closed and leaves existing vault intact', () async {
      await repo.save(
        const VaultData(
          customWords: <String>['原词条'],
          allowlist: <String>['原白名单'],
        ),
      );
      final String backupPath = await repo.exportBackupFile('CorrectPass123');
      bridge.nextBackupEnvelopeToPick = await File(backupPath).readAsString();

      await expectLater(
        () => repo.importBackupFromPicker(
          'WrongPass123',
          mode: VaultImportMode.replace,
        ),
        throwsA(
          isA<RedactionException>().having(
            (RedactionException e) => e.errorCode,
            'errorCode',
            ErrorCode.errVaultBackupAuthFailed,
          ),
        ),
      );

      bridge.nextBackupEnvelopeToPick = '{corrupted json';
      await expectLater(
        () => repo.importBackupFromPicker(
          'CorrectPass123',
          mode: VaultImportMode.merge,
        ),
        throwsA(
          isA<RedactionException>().having(
            (RedactionException e) => e.errorCode,
            'errorCode',
            ErrorCode.errVaultBackupAuthFailed,
          ),
        ),
      );

      final VaultData intact = await repo.load();
      expect(intact.customWords, equals(<String>['原词条']));
      expect(intact.allowlist, equals(<String>['原白名单']));
    });
  });
}
