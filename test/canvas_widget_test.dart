import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';
import 'package:pii_redactor_mobile/ui/canvas/redaction_preview_screen.dart';
import 'package:pii_redactor_mobile/ui/home_screen.dart';

void main() {
  testWidgets(
    'HomeScreen renders zero-permission badge and primary intake CTA',
    (WidgetTester tester) async {
      bool picked = false;
      await tester.pumpWidget(
        MaterialApp(
          home: HomeScreen(
            onPickMedia: () => picked = true,
            onOpenVault: () {},
            onOpenSettings: () {},
          ),
        ),
      );
      expect(find.textContaining('零联网'), findsOneWidget);
      await tester.tap(find.byKey(const Key('btn_pick_media')));
      expect(picked, isTrue);
    },
  );

  testWidgets(
    'Canvas separates Browse vs Brush and requires 2-step mask removal',
    (WidgetTester tester) async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      bridge.headers[1] = const MediaHeader(
        sourceHandle: 1,
        mimeType: 'image/jpeg',
        fileBytes: 120000,
        width: 1000,
        height: 1400,
        pageCount: 1,
        isPdf: false,
        isAnimated: false,
        hasCameraExif: true,
      );

      final RedactionSessionController ctrl = RedactionSessionController(
        bridge: bridge,
        vaultRepository: VaultRepository(bridge),
      );
      await tester.runAsync(() => ctrl.startSessionFromHandles(<int>[1]));

      // Inject one text mask to test secondary removal & allowlist button
      ctrl.activePage!.masks = const <MaskRegion>[
        MaskRegion(
          id: 'auto_0_regex',
          rect: NormalizedRect(x0: 0.1, y0: 0.1, x1: 0.9, y1: 0.9),
          source: MaskSource.regex,
          matchedText: '13812345678',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: RedactionPreviewScreen(
            controller: ctrl,
            bridge: bridge,
            onClose: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap inside mask in default Browse mode -> popover appears (NOT immediately deleted!)
      await tester.tap(find.byKey(const Key('mask_canvas_gesture_layer')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('btn_remove_mask')), findsOneWidget);
      expect(find.byKey(const Key('btn_add_allowlist')), findsOneWidget);
      expect(ctrl.activePage!.activeMasks.length, 1);

      // Secondary confirm removes the mask
      await tester.tap(find.byKey(const Key('btn_remove_mask')));
      await tester.pumpAndSettle();
      expect(ctrl.activePage!.activeMasks.length, 0);
    },
  );
}
