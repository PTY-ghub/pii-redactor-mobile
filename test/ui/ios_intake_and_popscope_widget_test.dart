import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';
import 'package:pii_redactor_mobile/ui/canvas/redaction_preview_screen.dart';
import 'package:pii_redactor_mobile/ui/home_screen.dart';
import 'package:pii_redactor_mobile/ui/settings/settings_screen.dart';

void main() {
  group('Phase 5 iOS UI adaptations (debugDefaultTargetPlatformOverride)', () {
    testWidgets(
      'HomeScreen hides capturePaper on iOS, shows dual pickers + badge + signing warn, and unmounts IosPasteControlView when inactive',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        bool photosTapped = false;
        bool docsTapped = false;
        final int soonExpireMs =
            DateTime.now().millisecondsSinceEpoch + 6 * 3600 * 1000;

        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              onPickMedia: () {},
              onPickPhotos: () => photosTapped = true,
              onPickDocuments: () => docsTapped = true,
              onCapturePaper: () {},
              onOpenSettings: () {},
              isPasteControlActive: true,
              provisioningStatus: ProvisioningStatusDto(
                remainingDays: 0,
                expirationEpochMs: soonExpireMs,
                isFreePersonalProfile: true,
              ),
            ),
          ),
        );

        expect(find.byKey(const Key('btn_capture_paper')), findsNothing);
        expect(find.byKey(const Key('btn_pick_photos')), findsOneWidget);
        expect(find.byKey(const Key('btn_pick_documents')), findsOneWidget);
        expect(find.text('选择照片、文件或粘贴开始'), findsOneWidget);
        expect(find.text('零联网 · 零相机权限 · 零目录残留'), findsNothing);
        expect(
          find.byKey(const Key('banner_signing_expiry_warn')),
          findsOneWidget,
        );
        expect(find.textContaining('不足 24 小时（今日到期）'), findsOneWidget);
        expect(find.byKey(const Key('ios_paste_control_view')), findsOneWidget);

        await tester.tap(find.byKey(const Key('btn_pick_photos')));
        await tester.tap(find.byKey(const Key('btn_pick_documents')));
        expect(photosTapped, isTrue);
        expect(docsTapped, isTrue);

        // Conditional unmount when isPasteControlActive == false
        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              onPickMedia: () {},
              onPickPhotos: () {},
              onPickDocuments: () {},
              onOpenSettings: () {},
              isPasteControlActive: false,
            ),
          ),
        );
        expect(find.byKey(const Key('ios_paste_control_view')), findsNothing);
      },
    );

    testWidgets(
      'RedactionPreviewScreen wraps root in PopScope(canPop: false) and routes pop to onClose',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        bridge.headers[1] = const MediaHeader(
          sourceHandle: 1,
          mimeType: 'image/png',
          fileBytes: 2048,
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
        );
        addTearDown(ctrl.dispose);
        await ctrl.startSessionFromHandles(<int>[1]);

        bool closed = false;
        await tester.pumpWidget(
          MaterialApp(
            home: RedactionPreviewScreen(
              controller: ctrl,
              bridge: bridge,
              onClose: () => closed = true,
            ),
          ),
        );

        final PopScope<Object?> popScope = tester.widget<PopScope<Object?>>(
          find.byWidgetPredicate((Widget w) => w is PopScope).first,
        );
        expect(popScope.canPop, isFalse);

        // Simulate system back / edge-swipe pop invocation
        popScope.onPopInvokedWithResult?.call(false, null);
        expect(closed, isTrue);
      },
    );

    testWidgets(
      'SettingsScreen on iOS renders removed camera permission, 7-day countdown, and zero-plaintext diagnostics panel',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        final RedactionSessionController ctrl = RedactionSessionController(
          bridge: bridge,
          vaultRepository: VaultRepository(bridge),
        );
        addTearDown(ctrl.dispose);
        ctrl.recordDiagnosticError(
          ErrorCode.errVisionInferenceFailed,
          nativeOsStatus: -34018,
        );

        final int soonExpireMs =
            DateTime.now().millisecondsSinceEpoch + 12 * 3600 * 1000;

        await tester.pumpWidget(
          MaterialApp(
            home: SettingsScreen(
              bridge: bridge,
              sessionController: ctrl,
              provisioningStatus: ProvisioningStatusDto(
                remainingDays: 0,
                expirationEpochMs: soonExpireMs,
                isFreePersonalProfile: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(find.text('无（已移除）'), 250);
        expect(find.text('无（已移除）'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('不足 24 小时（今日到期）'), 250);
        expect(find.text('不足 24 小时（今日到期）'), findsOneWidget);

        // Scroll to and expand offline diagnostics panel
        final Finder diagTile = find.byKey(
          const Key('panel_offline_diagnostics'),
        );
        await tester.scrollUntilVisible(diagTile, 300);
        await tester.ensureVisible(diagTile);
        await tester.pumpAndSettle();
        await tester.tap(find.text('离线运行诊断'));
        await tester.pumpAndSettle();

        expect(find.text('ERR_VISION_INFERENCE_FAILED'), findsOneWidget);
        expect(find.text('-34018'), findsOneWidget);
      },
    );
  });
}
