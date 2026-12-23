import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/vault/vault_repository.dart';
import 'package:pii_redactor_mobile/ui/home_screen.dart';
import 'package:pii_redactor_mobile/ui/settings/settings_screen.dart';
import 'package:pii_redactor_mobile/ui/theme.dart';
import 'package:pii_redactor_mobile/ui/vault/vault_screen.dart';
import 'package:pii_redactor_mobile/ui/widgets/liquid_glass_widgets.dart';

void main() {
  testWidgets(
    'HomeScreen renders BrandLogoV4, concise prompt, and omits legacy green trust banner',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTokens.buildTheme(GlassThemeMode.clear),
          home: HomeScreen(onPickMedia: () {}, onOpenSettings: () {}),
        ),
      );

      expect(find.byType(BrandLogoV4), findsOneWidget);
      expect(find.text('选择文件或拍照开始'), findsOneWidget);
      expect(find.text('零联网 · 零危险权限 · 原图不落盘'), findsNothing);
      expect(find.text('本地离线脱敏'), findsNothing);
    },
  );

  testWidgets(
    'SettingsScreen switches GlassThemeMode live inside pushed route and preserves 零权限验真',
    (WidgetTester tester) async {
      final FakeNativeHostBridge bridge = FakeNativeHostBridge();

      GlassThemeMode currentMode = GlassThemeMode.clear;
      late StateSetter rootSetState;
      final GlobalKey<NavigatorState> navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setState) {
            rootSetState = setState;
            return MaterialApp(
              navigatorKey: navKey,
              theme: AppTokens.buildTheme(currentMode),
              themeAnimationDuration: Duration.zero,
              home: Scaffold(
                body: TextButton(
                  onPressed: () {
                    navKey.currentState!.push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsScreen(
                          bridge: bridge,
                          onThemeModeChanged: (GlassThemeMode next) {
                            rootSetState(() => currentMode = next);
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            );
          },
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('seg_glass_theme')), findsOneWidget);
      expect(find.text('零权限验真'), findsOneWidget);

      await tester.tap(find.text('晴空冰蓝'));
      await tester.pumpAndSettle();

      expect(currentMode, GlassThemeMode.skyBlue);
      final BuildContext settingsCtx = tester.element(
        find.byType(SettingsScreen),
      );
      expect(LiquidGlassTheme.of(settingsCtx).mode, GlassThemeMode.skyBlue);
    },
  );

  testWidgets(
    'VaultScreen blocks plaintext in semantics tree, preserves inputs during biometric onInactive, and clears on hidden',
    (WidgetTester tester) async {
      final SemanticsHandle semanticsHandle = tester.ensureSemantics();
      try {
        final FakeNativeHostBridge bridge = FakeNativeHostBridge();
        final VaultRepository repo = VaultRepository(bridge);
        await repo.addCustomWordsBatch('SecretToken999');

        final Completer<bool> bioCompleter = Completer<bool>();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTokens.buildTheme(GlassThemeMode.clear),
            home: VaultScreen(
              vaultRepository: repo,
              onAuthenticateReveal: ({required String reason}) =>
                  bioCompleter.future,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Type uncommitted draft input before tapping biometric reveal.
        await tester.enterText(
          find.byKey(const Key('input_vault_words')),
          'DraftWord123',
        );
        await tester.pump();

        // Trigger biometric reveal; simulate system BiometricPrompt firing inactive.
        await tester.tap(find.byKey(const Key('btn_vault_reveal')));
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();

        // Draft input must survive in-app biometric prompt's onInactive.
        expect(find.text('DraftWord123'), findsOneWidget);

        // Complete biometric unlock -> app returns to resumed; plaintext is visually
        // rendered, but excluded from semantics tree.
        bioCompleter.complete(true);
        await tester.pumpAndSettle();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.text('SecretToken999'), findsOneWidget);
        expect(find.bySemanticsLabel('已加密词条'), findsOneWidget);
        expect(find.bySemanticsLabel('SecretToken999'), findsNothing);

        // Backgrounding via inactive -> hidden must immediately re-mask AND clear draft inputs.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pumpAndSettle();
        expect(find.text('SecretToken999'), findsNothing);
        expect(find.text('DraftWord123'), findsNothing);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );
}
