import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pii_redactor_mobile/bridge/native_bridge.dart';
import 'package:pii_redactor_mobile/core/preferences/ui_preferences_repository.dart';
import 'package:pii_redactor_mobile/core/runtime_paths.dart';

void main() {
  group('UiPreferencesRepository', () {
    test(
      'returns clear by default when ui_prefs.json does not exist',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'pii_prefs_',
        );
        addTearDown(() => tmp.delete(recursive: true));

        final FakeNativeHostBridge bridge = FakeNativeHostBridge(
          runtimePaths: RuntimePaths(
            modelsDir: tmp.path,
            dataDir: tmp.path,
            cacheDir: tmp.path,
          ),
        );
        final UiPreferencesRepository repo = UiPreferencesRepository(bridge);
        expect(await repo.load(), GlassThemeMode.clear);
      },
    );

    test(
      'round-trips clear <-> skyBlue atomically with zero .tmp residue',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'pii_prefs_',
        );
        addTearDown(() => tmp.delete(recursive: true));

        final FakeNativeHostBridge bridge = FakeNativeHostBridge(
          runtimePaths: RuntimePaths(
            modelsDir: tmp.path,
            dataDir: tmp.path,
            cacheDir: tmp.path,
          ),
        );
        final UiPreferencesRepository repo = UiPreferencesRepository(bridge);

        await repo.save(GlassThemeMode.skyBlue);
        expect(await repo.load(), GlassThemeMode.skyBlue);
        expect(File('${tmp.path}/ui_prefs.json.tmp').existsSync(), isFalse);

        await repo.save(GlassThemeMode.clear);
        expect(await repo.load(), GlassThemeMode.clear);
        expect(File('${tmp.path}/ui_prefs.json.tmp').existsSync(), isFalse);
      },
    );

    test(
      'serializes rapid concurrent toggles with latest-value-wins',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'pii_prefs_',
        );
        addTearDown(() => tmp.delete(recursive: true));

        final FakeNativeHostBridge bridge = FakeNativeHostBridge(
          runtimePaths: RuntimePaths(
            modelsDir: tmp.path,
            dataDir: tmp.path,
            cacheDir: tmp.path,
          ),
        );
        final UiPreferencesRepository repo = UiPreferencesRepository(bridge);

        await Future.wait<void>(<Future<void>>[
          repo.save(GlassThemeMode.skyBlue),
          repo.save(GlassThemeMode.clear),
          repo.save(GlassThemeMode.skyBlue),
        ]);
        expect(await repo.load(), GlassThemeMode.skyBlue);
        expect(File('${tmp.path}/ui_prefs.json.tmp').existsSync(), isFalse);
      },
    );

    test(
      'falls back safely to clear on corrupt JSON or unknown enum',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'pii_prefs_',
        );
        addTearDown(() => tmp.delete(recursive: true));

        final FakeNativeHostBridge bridge = FakeNativeHostBridge(
          runtimePaths: RuntimePaths(
            modelsDir: tmp.path,
            dataDir: tmp.path,
            cacheDir: tmp.path,
          ),
        );
        final UiPreferencesRepository repo = UiPreferencesRepository(bridge);
        final File prefsFile = File('${tmp.path}/ui_prefs.json');

        await prefsFile.writeAsString('{not-valid-json');
        expect(await repo.load(), GlassThemeMode.clear);

        await prefsFile.writeAsString(
          '{"schema_version":1,"glass_theme":"neon"}',
        );
        expect(await repo.load(), GlassThemeMode.clear);

        await prefsFile.writeAsString('[1,2,3]');
        expect(await repo.load(), GlassThemeMode.clear);
      },
    );
  });
}
