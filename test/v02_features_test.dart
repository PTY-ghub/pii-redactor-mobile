import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/box_normalizer.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';
import 'package:pii_redactor_mobile/ui/vault/vault_screen.dart';

void main() {
  group('v0.2 P0-2: Adaptive text padding & category toggles', () {
    test(
      'BoxNormalizer expands text boxes with tight horizontal and safe vertical coverage',
      () {
        const BoxNormalizer norm = BoxNormalizer();
        final List<MaskRegion> masks = norm.normalize(
          rawBoxes: const <RawDetectionBox>[
            // 40px tall text box -> expected padX = 2.0px, padY = 2.4px
            RawDetectionBox(
              x0: 100,
              y0: 200,
              x1: 300,
              y1: 240,
              source: MaskSource.regex,
              category: 'mobile_phone',
            ),
            // 12px tall text box -> expected padX = 2.0px (floor), padY = 2.0px (floor)
            RawDetectionBox(
              x0: 100,
              y0: 300,
              x1: 200,
              y1: 312,
              source: MaskSource.wordlist,
              category: 'custom_word',
            ),
          ],
          faceBoxes: const <NormalizedRect>[],
          barcodeBoxes: const <NormalizedRect>[],
          imageWidth: 1000,
          imageHeight: 1000,
        );

        expect(masks.length, 2);
        expect(masks[0].rect.x0, closeTo((100 - 2.0) / 1000, 1e-6));
        expect(masks[0].rect.x1, closeTo((300 + 2.0) / 1000, 1e-6));
        expect(masks[0].rect.y0, closeTo((200 - 2.4) / 1000, 1e-6));
        expect(masks[1].rect.x0, closeTo((100 - 2.0) / 1000, 1e-6));
        expect(masks[1].rect.x1, closeTo((200 + 2.0) / 1000, 1e-6));
      },
    );

    test(
      'Category toggles filter auto sources without disabling manual masks',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp('pii_v02_');
        addTearDown(() => tmp.delete(recursive: true));

        final FakeNativeHostBridge bridge = FakeNativeHostBridge(
          runtimePaths: RuntimePaths(
            modelsDir: tmp.path,
            dataDir: tmp.path,
            cacheDir: tmp.path,
          ),
        );
        bridge.headers[1] = const MediaHeader(
          sourceHandle: 1,
          mimeType: 'image/png',
          fileBytes: 2048,
          width: 1000,
          height: 1000,
          pageCount: 1,
          isPdf: false,
          isAnimated: false,
          hasCameraExif: false,
        );

        final RedactionSessionController ctrl = RedactionSessionController(
          bridge: bridge,
          vaultRepository: VaultRepository(bridge),
        );
        await ctrl.startSessionFromHandles(<int>[1]);
        final PageEntry page = ctrl.activePage!;
        page.masks = const <MaskRegion>[
          MaskRegion(
            id: 'r1',
            rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.3, y1: 0.15),
            source: MaskSource.regex,
          ),
          MaskRegion(
            id: 'f1',
            rect: NormalizedRect(x0: 0.5, y0: 0.2, x1: 0.7, y1: 0.4),
            source: MaskSource.face,
          ),
        ];
        ctrl.addManualMask(
          const NormalizedRect(x0: 0.2, y0: 0.6, x1: 0.4, y1: 0.7),
        );

        expect(ctrl.activeMasksForPage(page).length, 3);
        expect(ctrl.autoSourceCountsForPage(page), <MaskSource, int>{
          MaskSource.regex: 1,
          MaskSource.face: 1,
        });

        ctrl.toggleSourceEnabled(MaskSource.face);
        expect(ctrl.isSourceEnabled(MaskSource.face), isFalse);
        expect(ctrl.activeMasksForPage(page).length, 2);

        // Manual source cannot be disabled via category toggle.
        ctrl.toggleSourceEnabled(MaskSource.manual);
        expect(ctrl.isSourceEnabled(MaskSource.manual), isTrue);
        expect(ctrl.activeMasksForPage(page).length, 2);

        ctrl.toggleSourceEnabled(MaskSource.face);
        expect(ctrl.activeMasksForPage(page).length, 3);
        await ctrl.disposeSession(silent: true);
      },
    );
  });

  group(
    'v0.2 P0-3 & P0-4: Vault batch delete, biometric gate & queue exclude',
    () {
      test('VaultRepository batch removal updates atomically', () async {
        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        final VaultRepository repo = VaultRepository(bridge);
        await repo.addCustomWordsBatch('张三, 李四, 王五, 赵六');
        final VaultData after = await repo.removeCustomWordsBatch(<String>{
          '李四',
          '赵六',
        });
        expect(after.customWords, <String>['张三', '王五']);
      });

      testWidgets('VaultScreen gates plaintext reveal behind biometric auth', (
        WidgetTester tester,
      ) async {
        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        final VaultRepository repo = VaultRepository(bridge);
        await repo.addCustomWordsBatch('陈小明');
        final ValueNotifier<bool> hideNotifier = ValueNotifier<bool>(false);
        addTearDown(hideNotifier.dispose);

        bridge.nextBiometricAuthResult = false;
        await tester.pumpWidget(
          MaterialApp(
            home: VaultScreen(
              vaultRepository: repo,
              hidePlaintextNotifier: hideNotifier,
              onAuthenticateReveal: bridge.authenticateForVaultReveal,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially masked
        expect(find.text('陈•明'), findsOneWidget);
        expect(find.text('陈小明'), findsNothing);

        // Denied biometric auth -> stays masked
        await tester.tap(find.byKey(const Key('btn_vault_reveal')));
        await tester.pumpAndSettle();
        expect(bridge.biometricAuthCalls, 1);
        expect(find.text('陈小明'), findsNothing);

        // Approved biometric auth -> reveals plaintext
        bridge.nextBiometricAuthResult = true;
        await tester.tap(find.byKey(const Key('btn_vault_reveal')));
        await tester.pumpAndSettle();
        expect(bridge.biometricAuthCalls, 2);
        expect(find.text('陈小明'), findsOneWidget);
      });

      test(
        'Batch queue page exclusion skips excluded documents on export',
        () async {
          final Directory tmp = await Directory.systemTemp.createTemp('pii_q_');
          addTearDown(() => tmp.delete(recursive: true));

          final FakeNativeHostBridge bridge = FakeNativeHostBridge(
            runtimePaths: RuntimePaths(
              modelsDir: tmp.path,
              dataDir: tmp.path,
              cacheDir: tmp.path,
            ),
          );
          for (final int h in <int>[10, 11]) {
            bridge.headers[h] = MediaHeader(
              sourceHandle: h,
              mimeType: 'image/png',
              fileBytes: 1024,
              width: 800,
              height: 800,
              pageCount: 1,
              isPdf: false,
              isAnimated: false,
              hasCameraExif: false,
            );
          }

          final RedactionSessionController ctrl = RedactionSessionController(
            bridge: bridge,
            vaultRepository: VaultRepository(bridge),
          );
          await ctrl.startSessionFromHandles(<int>[10, 11]);
          expect(ctrl.totalPageCount, 2);
          expect(ctrl.excludedPageCount, 0);

          ctrl.togglePageExcluded(0, 0);
          expect(ctrl.excludedPageCount, 1);

          final List<String> saved = await ctrl.saveExportsToLocal();
          expect(saved.length, 1);
          await ctrl.disposeSession(silent: true);
        },
      );
    },
  );
}
