import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/session_controller.dart';
import 'package:pii_redactor_mobile/core/types.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';
import 'package:pii_redactor_mobile/ui/canvas/redaction_preview_screen.dart';
import 'package:pii_redactor_mobile/ui/home_screen.dart';
import 'package:pii_redactor_mobile/ui/settings/settings_screen.dart';
import 'package:pii_redactor_mobile/ui/theme.dart';
import 'package:pii_redactor_mobile/ui/vault/vault_screen.dart';
import 'package:pii_redactor_mobile/ui/widgets/ios_paste_control_view.dart';
import 'package:pii_redactor_mobile/ui/widgets/liquid_glass_widgets.dart';

class _ValidPreviewFakeBridge extends FakeNativeHostBridge {
  static final Uint8List _onePixelPng = Uint8List.fromList(const <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, //
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, //
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
    0x42, 0x60, 0x82,
  ]);

  @override
  Future<Uint8List> decodePreviewTile(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 1600,
    int cropTop = -1,
    int cropHeight = -1,
  }) async => _onePixelPng;
}

void main() {
  testWidgets(
    'iOS HomeScreen shows iOS intake prompt, keeps IosPasteControlView outside GlassCard, and avoids BackdropFilter',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTokens.buildTheme(GlassThemeMode.clear),
          home: HomeScreen(onPickMedia: () {}, onOpenSettings: () {}),
        ),
      );

      expect(find.text('选择照片、文件或粘贴开始'), findsOneWidget);
      expect(find.byType(IosPasteControlView), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        find.descendant(
          of: find.byType(GlassCard),
          matching: find.byType(IosPasteControlView),
        ),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS SettingsScreen enables frosted AppBar BackdropFilter and extendBodyBehindAppBar',
    (WidgetTester tester) async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTokens.buildTheme(GlassThemeMode.clear),
          home: SettingsScreen(bridge: bridge),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsOneWidget);
      final Scaffold scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBodyBehindAppBar, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('Android SettingsScreen renders zero BackdropFilter', (
    WidgetTester tester,
  ) async {
    final FakeNativeHostBridge bridge = FakeNativeHostBridge();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTokens.buildTheme(GlassThemeMode.clear),
        home: SettingsScreen(bridge: bridge),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(BackdropFilter), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'iOS VaultScreen uses frosted AppBar and preserves encrypted semantics isolation',
    (WidgetTester tester) async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();
      final VaultRepository repo = VaultRepository(bridge);
      await repo.addCustomWordsBatch('PrivateSecret123');

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTokens.buildTheme(GlassThemeMode.clear),
          home: VaultScreen(vaultRepository: repo),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.text('P••••••••••••••3'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS RedactionPreviewScreen queue card long-press opens frosted action sheet and toggles page exclusion',
    (WidgetTester tester) async {
      final FakeNativeHostBridge bridge = _ValidPreviewFakeBridge();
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
      addTearDown(ctrl.dispose);

      await ctrl.startSessionFromHandles(<int>[101]);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTokens.buildTheme(GlassThemeMode.clear),
          home: RedactionPreviewScreen(
            controller: ctrl,
            bridge: bridge,
            onClose: () {},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final Finder card = find.byKey(const Key('queue_card_0_1'));
      expect(card, findsOneWidget);
      expect(ctrl.documents.first.pages[1].excludedFromExport, isFalse);

      await tester.longPress(card);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('ios_queue_action_sheet')), findsOneWidget);
      expect(find.byKey(const Key('ios_sheet_toggle_exclude')), findsOneWidget);

      await tester.tap(find.byKey(const Key('ios_sheet_toggle_exclude')));
      await tester.pump(const Duration(milliseconds: 300));

      expect(ctrl.documents.first.pages[1].excludedFromExport, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
