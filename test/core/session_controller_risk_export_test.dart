import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';

void main() {
  group('RedactionSessionController whole-batch risk export checks', () {
    test('scans all included pages (not just activePage) and tracks includedPageCount', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('pii_risk_');
      addTearDown(() => tmp.delete(recursive: true));

      final FakeNativeHostBridge bridge = FakeNativeHostBridge(
        runtimePaths: RuntimePaths(
          modelsDir: tmp.path,
          dataDir: tmp.path,
          cacheDir: tmp.path,
        ),
      );
      bridge.headers[101] = const MediaHeader(
        sourceHandle: 101,
        mimeType: 'application/pdf',
        fileBytes: 4096,
        width: 1000,
        height: 1400,
        pageCount: 2,
        isPdf: true,
        isAnimated: false,
        hasCameraExif: false,
      );

      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: VaultRepository(bridge),
      );

      await ctrl.startSessionFromHandles(<int>[101]);
      for (final PageEntry p in ctrl.documents.first.pages) {
        p.suspects = const <SuspectRegion>[];
      }
      expect(ctrl.includedPageCount, 2);
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isFalse);

      // Place an unreviewed suspect on page 2 while page 1 remains active.
      final PageEntry page2 = ctrl.documents.first.pages[1];
      page2.suspects = const <SuspectRegion>[
        SuspectRegion(
          id: 's_p2',
          reason: ReviewReason.headerOrPageLowOcrConf,
          rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.3, y1: 0.2),
        ),
      ];

      expect(ctrl.activePageIndex, 0);
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isTrue);

      // Excluding page 2 clears the blocking risk on included pages.
      ctrl.togglePageExcluded(0, 1);
      expect(ctrl.includedPageCount, 1);
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isFalse);

      // Re-including page 2 immediately re-triggers the blocking risk check.
      ctrl.togglePageExcluded(0, 1);
      expect(ctrl.includedPageCount, 2);
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isTrue);

      // Excluding all pages brings includedPageCount to 0.
      ctrl.togglePageExcluded(0, 0);
      ctrl.togglePageExcluded(0, 1);
      expect(ctrl.includedPageCount, 0);
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isFalse);
    });

    test('preserves camera-photo exemption for headerOrPageLowOcrConf while blocking other reasons', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('pii_cam_');
      addTearDown(() => tmp.delete(recursive: true));

      final FakeNativeHostBridge bridge = FakeNativeHostBridge(
        runtimePaths: RuntimePaths(
          modelsDir: tmp.path,
          dataDir: tmp.path,
          cacheDir: tmp.path,
        ),
      );
      bridge.headers[202] = const MediaHeader(
        sourceHandle: 202,
        mimeType: 'image/jpeg',
        fileBytes: 2048,
        width: 1200,
        height: 1600,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: true,
      );

      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: VaultRepository(bridge),
      );

      await ctrl.startSessionFromHandles(<int>[202]);
      final PageEntry page = ctrl.activePage!;
      page.suspects = const <SuspectRegion>[
        SuspectRegion(
          id: 's_cam_ocr',
          reason: ReviewReason.headerOrPageLowOcrConf,
          rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.3, y1: 0.2),
        ),
      ];
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isFalse);

      // Non-exempt suspect on a camera photo still blocks export.
      page.suspects = const <SuspectRegion>[
        SuspectRegion(
          id: 's_cam_chat',
          reason: ReviewReason.chatUiSuspectedUnrouted,
        ),
      ];
      expect(ctrl.hasAnyUnreviewedIncludedSuspects, isTrue);
    });
  });
}
