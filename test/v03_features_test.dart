import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/box_normalizer.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/stats/redaction_stats_repository.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

void main() {
  group(
    'v0.3 P1-5: Tilted OBB 4-vertex polygon normalization & ray-cast hit',
    () {
      test('retains expanded 4-point polygon when tilt > 5 deg and omits for axis-aligned', () {
        const BoxNormalizer norm = BoxNormalizer();
        // ~14 deg tilted quad
        const List<NormalizedPoint> tiltedQuad = <NormalizedPoint>[
          NormalizedPoint(200, 200),
          NormalizedPoint(400, 250),
          NormalizedPoint(390, 290),
          NormalizedPoint(190, 240),
        ];
        // 0 deg horizontal quad
        const List<NormalizedPoint> flatQuad = <NormalizedPoint>[
          NormalizedPoint(100, 500),
          NormalizedPoint(300, 500),
          NormalizedPoint(300, 540),
          NormalizedPoint(100, 540),
        ];

        final List<MaskRegion> masks = norm.normalize(
          rawBoxes: const <RawDetectionBox>[
            RawDetectionBox(
              x0: 190,
              y0: 200,
              x1: 400,
              y1: 290,
              source: MaskSource.regex,
              quadPx: tiltedQuad,
            ),
            RawDetectionBox(
              x0: 100,
              y0: 500,
              x1: 300,
              y1: 540,
              source: MaskSource.regex,
              quadPx: flatQuad,
            ),
          ],
          faceBoxes: const <NormalizedRect>[],
          barcodeBoxes: const <NormalizedRect>[],
          imageWidth: 1000,
          imageHeight: 1000,
        );

        expect(masks.length, 2);
        expect(masks[0].polygon, isNotNull);
        expect(masks[0].polygon!.length, 4);
        // Center of tilted quad is inside polygon
        expect(masks[0].containsPoint(0.295, 0.245), isTrue);
        // Top-right corner of AABB (0.39, 0.205) is outside the tilted strip
        expect(masks[0].containsPoint(0.39, 0.205), isFalse);

        // Axis-aligned box keeps polygon == null
        expect(masks[1].polygon, isNull);
      });
    },
  );

  group('v0.3 P1-2, P1-3 & P1-4: Suspect conversion, PDF DPI & zero-plaintext stats', () {
    test('converts suspect to manual mask, honors PDF DPI preset, and records zero-plaintext stats', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('pii_v03_');
      addTearDown(() => tmp.delete(recursive: true));

      final FakeNativeHostBridge bridge = FakeNativeHostBridge(
        runtimePaths: RuntimePaths(
          modelsDir: tmp.path,
          dataDir: tmp.path,
          cacheDir: tmp.path,
        ),
      );
      bridge.headers[21] = const MediaHeader(
        sourceHandle: 21,
        mimeType: 'application/pdf',
        fileBytes: 4096,
        width: 1000,
        height: 1400,
        pageCount: 2,
        isPdf: true,
        isAnimated: false,
        hasCameraExif: false,
      );

      final RedactionStatsRepository statsRepo = RedactionStatsRepository(
        bridge,
      );
      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: VaultRepository(bridge),
        statsRepository: statsRepo,
      );

      await ctrl.startSessionFromHandles(<int>[21]);
      expect(ctrl.hasPdfDocument, isTrue);

      // P1-2: Convert suspect spotlight to manual mask
      const SuspectRegion suspect = SuspectRegion(
        id: 's1',
        reason: ReviewReason.headerOrPageLowOcrConf,
        rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.4, y1: 0.2),
      );
      ctrl.activePage!.suspects = const <SuspectRegion>[suspect];
      ctrl.convertSuspectToMask(suspect);
      expect(ctrl.activePage!.unreviewedSuspects, isEmpty);
      expect(ctrl.activeMasksForPage(ctrl.activePage!).length, 1);

      // P1-3: Export PDF with 150 DPI light preset
      await ctrl.saveExportsToLocal(pdfMaxDpi: 150, pdfJpegQuality: 78);
      expect(bridge.lastPdfDpi, 150);
      expect(bridge.lastPdfQuality, 78);

      // P1-4: Verify zero-plaintext stats file contents & reset
      final RedactionStats loaded = await statsRepo.load();
      expect(loaded.redactedDocs, 1);
      expect(loaded.redactedPages, 2);
      expect(loaded.totalMasks, 1);
      final String rawJson = await File('${tmp.path}/stats.json')
          .readAsString();
      expect(rawJson.contains('TM_'), isFalse);

      final RedactionStats cleared = await statsRepo.reset();
      expect(cleared.redactedDocs, 0);
      expect(cleared.totalMasks, 0);
      await ctrl.disposeSession(silent: true);
    });
  });
}
