import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../bridge/native_bridge.dart';
import '../io/atomic_file_writer.dart';
import '../runtime_paths.dart';

/// Supported Clear Liquid Glass theme palettes.
enum GlassThemeMode {
  clear,
  skyBlue;

  static GlassThemeMode fromStorageName(Object? raw) {
    if (raw == 'skyBlue') return GlassThemeMode.skyBlue;
    return GlassThemeMode.clear;
  }
}

/// Zero-dependency, zero-plaintext UI preference store persisted atomically to
/// `${paths.dataDir}/ui_prefs.json` (`noBackupFilesDir` on Android,
/// `isExcludedFromBackup` on iOS).
class UiPreferencesRepository {
  UiPreferencesRepository(this._bridge);

  final NativeHostBridge _bridge;
  Future<void> _writeChain = Future<void>.value();
  GlassThemeMode? _pendingMode;

  Future<File> _prefsFile() async {
    final RuntimePaths paths = await _bridge.getRuntimePaths();
    return File('${paths.dataDir}/ui_prefs.json');
  }

  Future<GlassThemeMode> load() async {
    try {
      final File file = await _prefsFile();
      if (!await file.exists()) return GlassThemeMode.clear;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return GlassThemeMode.clear;
      return GlassThemeMode.fromStorageName(decoded['glass_theme']);
    } catch (_) {
      return GlassThemeMode.clear;
    }
  }

  /// Persists [mode] with latest-value-wins single-flight serialization so
  /// rapid toggles never race on the `.tmp` file.
  Future<void> save(GlassThemeMode mode) {
    _pendingMode = mode;
    _writeChain = _writeChain.then((_) async {
      final GlassThemeMode? next = _pendingMode;
      if (next == null) return;
      _pendingMode = null;
      try {
        final File file = await _prefsFile();
        final String payload = jsonEncode(<String, dynamic>{
          'schema_version': 1,
          'glass_theme': next.name,
        });
        await writeFileAtomic(file, payload);
      } catch (_) {}
    });
    return _writeChain;
  }
}
