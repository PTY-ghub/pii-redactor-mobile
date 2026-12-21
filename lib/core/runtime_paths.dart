/// Immutable 3-directory runtime path contract injected by the native host.
/// Android: `noBackupFilesDir/models/<hash8>`, `noBackupFilesDir`, `cacheDir`.
/// Phase 2 iOS: maps directly to App Group shared container paths.
class RuntimePaths {
  const RuntimePaths({
    required this.modelsDir,
    required this.dataDir,
    required this.cacheDir,
  });

  final String modelsDir;
  final String dataDir;
  final String cacheDir;
}
