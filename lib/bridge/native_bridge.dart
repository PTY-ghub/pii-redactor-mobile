import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../core/runtime_paths.dart';
import '../core/types.dart';
import 'native_bridge.g.dart';

export 'native_bridge.g.dart' show MediaPickKind, ProvisioningStatusDto;

class CacheStats {
  const CacheStats({
    required this.fileCount,
    required this.totalBytes,
    this.inboxRemainingCount = 0,
  });

  final int fileCount;
  final int totalBytes;
  final int inboxRemainingCount;
}

class PageJpegResult {
  const PageJpegResult({
    required this.jpegBytes,
    required this.pageWidthPt,
    required this.pageHeightPt,
  });

  final Uint8List jpegBytes;
  final double pageWidthPt;
  final double pageHeightPt;
}

/// Extracts optional integer OSStatus from [PlatformException.details].
int? parseNativeOsStatus(Object? details) {
  if (details is int) return details;
  if (details is num) return details.toInt();
  if (details is String) return int.tryParse(details.trim());
  if (details is Map) {
    final Object? raw = details['osStatus'] ?? details['nativeOsStatus'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim());
  }
  return null;
}

/// Abstract shared host bridge mirroring [CoreHostApi] (zero platform inference coupling).
abstract class NativeHostBridge {
  Future<RuntimePaths> getRuntimePaths();
  Future<List<int>> pickMediaSources({
    bool allowMultiple = true,
    MediaPickKind kind = MediaPickKind.any,
  });
  Future<List<int>> consumePendingIntakeHandles();
  Future<int?> importImageFromClipboard();
  Future<int?> capturePaperDocumentInMemory();
  Future<bool> authenticateForVaultReveal({required String reason});
  Future<MediaHeader> probeMediaHeader(int sourceHandle);
  Future<void> disposeSourceHandle(int sourceHandle);

  Future<FrameInfoDto> decodeInferenceFrame(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2240,
    int cropTop = -1,
    int cropHeight = -1,
  });
  Future<ProxyRgbImage?> extractFrameProxyRgb(
    int frameHandle, {
    int maxWidth = 240,
  });
  Future<void> releaseFrame(int frameHandle);

  Future<Uint8List> decodePreviewTile(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2048,
    int cropTop = -1,
    int cropHeight = -1,
  });

  Future<void> commitImageBurnIn({
    required int sourceHandle,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required String outPath,
    required int maxLongEdge,
    required int jpegQuality,
    required bool asPng,
  });

  Future<Uint8List> renderBurnedTileRgb({
    required int sourceHandle,
    required int cropTop,
    required int cropHeight,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
  });

  Future<PageJpegResult> renderPdfPageJpegWithMasks({
    required int sourceHandle,
    required int pageIndex,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required int maxDpi,
    required int jpegQuality,
  });

  Future<String?> loadEncryptedVaultJson();
  Future<void> saveEncryptedVaultJson(String plainJson);
  Future<void> resetEncryptedVault();

  Future<String> sealVaultBackup(String plainJson, String passphrase);
  Future<String> openVaultBackup(String envelopeJson, String passphrase);
  Future<String?> pickAndReadVaultBackupEnvelope();
  Future<ProvisioningStatusDto?> getProvisioningStatus();

  Future<void> shareExportFiles(List<String> paths, String mimeType);
  Future<void> copyImageSensitive(String path);
  Future<String> saveToPublicStorage(String path, String mimeType);
  Future<CacheStats> sweepExpiredCache({
    String? activeSessionId,
    bool forceAll = false,
  });
}

class PigeonNativeHostBridge implements NativeHostBridge {
  PigeonNativeHostBridge([CoreHostApi? api]) : _api = api ?? CoreHostApi();

  final CoreHostApi _api;

  Future<T> _guard<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on PlatformException catch (e) {
      throw RedactionException(
        ErrorCode.fromNativeCode(e.code),
        nativeOsStatus: parseNativeOsStatus(e.details),
      );
    }
  }

  @override
  Future<RuntimePaths> getRuntimePaths() => _guard(() async {
    final RuntimePathsDto dto = await _api.getRuntimePaths();
    return RuntimePaths(
      modelsDir: dto.modelsDir,
      dataDir: dto.dataDir,
      cacheDir: dto.cacheDir,
    );
  });

  @override
  Future<List<int>> pickMediaSources({
    bool allowMultiple = true,
    MediaPickKind kind = MediaPickKind.any,
  }) => _guard(() => _api.pickMediaSources(allowMultiple, kind));

  @override
  Future<List<int>> consumePendingIntakeHandles() =>
      _guard(() => _api.consumePendingIntakeHandles());

  @override
  Future<int?> importImageFromClipboard() =>
      _guard(() => _api.importImageFromClipboard());

  @override
  Future<int?> capturePaperDocumentInMemory() =>
      _guard(() => _api.capturePaperDocumentInMemory());

  @override
  Future<bool> authenticateForVaultReveal({required String reason}) =>
      _guard(() => _api.authenticateForVaultReveal(reason));

  @override
  Future<MediaHeader> probeMediaHeader(int sourceHandle) => _guard(() async {
    final MediaHeaderDto dto = await _api.probeMediaHeader(sourceHandle);
    return MediaHeader(
      sourceHandle: dto.sourceHandle,
      mimeType: dto.mimeType,
      fileBytes: dto.fileBytes,
      width: dto.width,
      height: dto.height,
      pageCount: dto.pageCount,
      isPdf: dto.isPdf,
      isAnimated: dto.isAnimated,
      hasCameraExif: dto.hasCameraExif,
      errorCode: dto.errorCode == null
          ? null
          : ErrorCode.fromNativeCode(dto.errorCode),
    );
  });

  @override
  Future<void> disposeSourceHandle(int sourceHandle) =>
      _guard(() => _api.disposeSourceHandle(sourceHandle));

  @override
  Future<FrameInfoDto> decodeInferenceFrame(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2240,
    int cropTop = -1,
    int cropHeight = -1,
  }) => _guard(
    () => _api.decodeInferenceFrame(
      sourceHandle,
      FrameDecodeSpecDto(
        pageIndex: pageIndex,
        maxLongEdge: maxLongEdge,
        cropTop: cropTop,
        cropHeight: cropHeight,
      ),
    ),
  );

  @override
  Future<ProxyRgbImage?> extractFrameProxyRgb(
    int frameHandle, {
    int maxWidth = 240,
  }) => _guard(() async {
    final ProxyRgbDto? dto = await _api.extractFrameProxyRgb(
      frameHandle,
      maxWidth,
    );
    if (dto == null) return null;
    return ProxyRgbImage(
      width: dto.width,
      height: dto.height,
      rgbBytes: dto.rgbBytes,
    );
  });

  @override
  Future<void> releaseFrame(int frameHandle) =>
      _guard(() => _api.releaseFrame(frameHandle));

  @override
  Future<Uint8List> decodePreviewTile(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2048,
    int cropTop = -1,
    int cropHeight = -1,
  }) => _guard(
    () => _api.decodePreviewTile(
      sourceHandle,
      FrameDecodeSpecDto(
        pageIndex: pageIndex,
        maxLongEdge: maxLongEdge,
        cropTop: cropTop,
        cropHeight: cropHeight,
      ),
    ),
  );

  static List<NormalizedBoxDto> _toBoxDtos(
    List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
  ) {
    return List<NormalizedBoxDto>.generate(masks.length, (int i) {
      final NormalizedRect m = masks[i];
      final List<NormalizedPoint>? poly =
          (polygons != null && i < polygons.length) ? polygons[i] : null;
      Float64List? polyPts;
      if (poly != null && poly.length == 4) {
        polyPts = Float64List.fromList(<double>[
          poly[0].x,
          poly[0].y,
          poly[1].x,
          poly[1].y,
          poly[2].x,
          poly[2].y,
          poly[3].x,
          poly[3].y,
        ]);
      }
      return NormalizedBoxDto(
        x0: m.x0,
        y0: m.y0,
        x1: m.x1,
        y1: m.y1,
        polygonPoints: polyPts,
      );
    }, growable: false);
  }

  @override
  Future<void> commitImageBurnIn({
    required int sourceHandle,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required String outPath,
    required int maxLongEdge,
    required int jpegQuality,
    required bool asPng,
  }) => _guard(
    () => _api.commitImageBurnIn(
      sourceHandle,
      _toBoxDtos(masks, polygons),
      outPath,
      maxLongEdge,
      jpegQuality,
      asPng,
    ),
  );

  @override
  Future<Uint8List> renderBurnedTileRgb({
    required int sourceHandle,
    required int cropTop,
    required int cropHeight,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
  }) => _guard(
    () => _api.renderBurnedTileRgb(
      sourceHandle,
      cropTop,
      cropHeight,
      _toBoxDtos(masks, polygons),
    ),
  );

  @override
  Future<PageJpegResult> renderPdfPageJpegWithMasks({
    required int sourceHandle,
    required int pageIndex,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required int maxDpi,
    required int jpegQuality,
  }) => _guard(() async {
    final PageJpegResultDto dto = await _api.renderPdfPageJpegWithMasks(
      sourceHandle,
      pageIndex,
      _toBoxDtos(masks, polygons),
      maxDpi,
      jpegQuality,
    );
    return PageJpegResult(
      jpegBytes: dto.jpegBytes,
      pageWidthPt: dto.pageWidthPt,
      pageHeightPt: dto.pageHeightPt,
    );
  });

  @override
  Future<String?> loadEncryptedVaultJson() =>
      _guard(() => _api.loadEncryptedVaultJson());

  @override
  Future<void> saveEncryptedVaultJson(String plainJson) =>
      _guard(() => _api.saveEncryptedVaultJson(plainJson));

  @override
  Future<void> resetEncryptedVault() =>
      _guard(() => _api.resetEncryptedVault());

  @override
  Future<String> sealVaultBackup(String plainJson, String passphrase) =>
      _guard(() => _api.sealVaultBackup(plainJson, passphrase));

  @override
  Future<String> openVaultBackup(String envelopeJson, String passphrase) =>
      _guard(() => _api.openVaultBackup(envelopeJson, passphrase));

  @override
  Future<String?> pickAndReadVaultBackupEnvelope() =>
      _guard(() => _api.pickAndReadVaultBackupEnvelope());

  @override
  Future<ProvisioningStatusDto?> getProvisioningStatus() =>
      _guard(() => _api.getProvisioningStatus());

  @override
  Future<void> shareExportFiles(List<String> paths, String mimeType) =>
      _guard(() => _api.shareExportFiles(paths, mimeType));

  @override
  Future<void> copyImageSensitive(String path) =>
      _guard(() => _api.copyImageSensitive(path));

  @override
  Future<String> saveToPublicStorage(String path, String mimeType) =>
      _guard(() => _api.saveToPublicStorage(path, mimeType));

  @override
  Future<CacheStats> sweepExpiredCache({
    String? activeSessionId,
    bool forceAll = false,
  }) => _guard(() async {
    final CacheStatsDto dto = await _api.sweepExpiredCache(
      activeSessionId,
      forceAll,
    );
    return CacheStats(
      fileCount: dto.fileCount,
      totalBytes: dto.totalBytes,
      inboxRemainingCount: dto.inboxRemainingCount,
    );
  });
}

/// Deterministic in-memory test double for Tier A unit & Widget tests.
class FakeNativeHostBridge implements NativeHostBridge {
  FakeNativeHostBridge({
    this.runtimePaths = const RuntimePaths(
      modelsDir: '/tmp/models',
      dataDir: '/tmp/data',
      cacheDir: '/tmp/cache',
    ),
  });

  final RuntimePaths runtimePaths;
  String? storedVaultJson;
  bool failVaultDecrypt = false;
  bool failBackupAuth = false;
  String? nextBackupEnvelopeToPick;
  ProvisioningStatusDto? provisioningStatus;
  int inboxRemainingCount = 0;
  final Map<int, MediaHeader> headers = <int, MediaHeader>{};
  final Set<int> disposedHandles = <int>{};
  final List<String> sharedPaths = <String>[];
  final List<String> copiedPaths = <String>[];
  final List<String> savedPaths = <String>[];
  int sweepCount = 0;
  List<int> nextPickedHandles = <int>[];
  MediaPickKind? lastPickKind;
  List<int> pendingIntakeHandles = <int>[];
  int? nextClipboardHandle;
  int? nextCameraHandle;
  bool nextBiometricAuthResult = true;
  int biometricAuthCalls = 0;
  int? lastPdfDpi;
  int? lastPdfQuality;

  @override
  Future<RuntimePaths> getRuntimePaths() async => runtimePaths;

  @override
  Future<List<int>> pickMediaSources({
    bool allowMultiple = true,
    MediaPickKind kind = MediaPickKind.any,
  }) async {
    lastPickKind = kind;
    return List<int>.from(nextPickedHandles);
  }

  @override
  Future<int?> importImageFromClipboard() async => nextClipboardHandle;

  @override
  Future<int?> capturePaperDocumentInMemory() async => nextCameraHandle;

  @override
  Future<bool> authenticateForVaultReveal({required String reason}) async {
    biometricAuthCalls++;
    return nextBiometricAuthResult;
  }

  @override
  Future<List<int>> consumePendingIntakeHandles() async {
    final List<int> out = List<int>.from(pendingIntakeHandles);
    pendingIntakeHandles = <int>[];
    return out;
  }

  @override
  Future<MediaHeader> probeMediaHeader(int sourceHandle) async {
    final MediaHeader? h = headers[sourceHandle];
    if (h == null) {
      throw const RedactionException(ErrorCode.errMediaCorrupt);
    }
    return h;
  }

  @override
  Future<void> disposeSourceHandle(int sourceHandle) async {
    disposedHandles.add(sourceHandle);
  }

  @override
  Future<FrameInfoDto> decodeInferenceFrame(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2240,
    int cropTop = -1,
    int cropHeight = -1,
  }) async {
    final MediaHeader? h = headers[sourceHandle];
    return FrameInfoDto(
      frameHandle: sourceHandle * 100 + pageIndex + 1,
      width: h?.width ?? 1000,
      height: h?.height ?? 1400,
    );
  }

  @override
  Future<ProxyRgbImage?> extractFrameProxyRgb(
    int frameHandle, {
    int maxWidth = 240,
  }) async => null;

  @override
  Future<void> releaseFrame(int frameHandle) async {}

  @override
  Future<Uint8List> decodePreviewTile(
    int sourceHandle, {
    int pageIndex = 0,
    int maxLongEdge = 2048,
    int cropTop = -1,
    int cropHeight = -1,
  }) async => Uint8List(0);

  @override
  Future<void> commitImageBurnIn({
    required int sourceHandle,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required String outPath,
    required int maxLongEdge,
    required int jpegQuality,
    required bool asPng,
  }) async {}

  @override
  Future<Uint8List> renderBurnedTileRgb({
    required int sourceHandle,
    required int cropTop,
    required int cropHeight,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
  }) async => Uint8List(0);

  @override
  Future<PageJpegResult> renderPdfPageJpegWithMasks({
    required int sourceHandle,
    required int pageIndex,
    required List<NormalizedRect> masks,
    List<List<NormalizedPoint>?>? polygons,
    required int maxDpi,
    required int jpegQuality,
  }) async {
    lastPdfDpi = maxDpi;
    lastPdfQuality = jpegQuality;
    return PageJpegResult(
      jpegBytes: Uint8List.fromList(<int>[
        0xFF, 0xD8, // SOI
        0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x01, 0x00, 0x01,
        0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01, // SOF0 1x1
        0xFF, 0xD9, // EOI
      ]),
      pageWidthPt: 595.0,
      pageHeightPt: 842.0,
    );
  }

  @override
  Future<String?> loadEncryptedVaultJson() async {
    if (failVaultDecrypt) {
      throw const RedactionException(ErrorCode.errVaultDecryptFailed);
    }
    return storedVaultJson;
  }

  @override
  Future<void> saveEncryptedVaultJson(String plainJson) async {
    storedVaultJson = plainJson;
  }

  @override
  Future<void> resetEncryptedVault() async {
    failVaultDecrypt = false;
    storedVaultJson = null;
  }

  @override
  Future<String> sealVaultBackup(String plainJson, String passphrase) async {
    return jsonEncode(<String, Object?>{
      'format': 'piivault',
      'schema_version': 1,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': 600000,
      'passphrase_check': passphrase,
      'plain_json': plainJson,
    });
  }

  @override
  Future<String> openVaultBackup(String envelopeJson, String passphrase) async {
    if (failBackupAuth) {
      throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
    }
    try {
      final Object? decoded = jsonDecode(envelopeJson);
      if (decoded is! Map<String, dynamic>) {
        throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
      }
      if (decoded['format'] != 'piivault' ||
          decoded['schema_version'] != 1 ||
          decoded['passphrase_check'] != passphrase ||
          decoded['plain_json'] is! String) {
        throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
      }
      return decoded['plain_json'] as String;
    } on RedactionException {
      rethrow;
    } catch (_) {
      throw const RedactionException(ErrorCode.errVaultBackupAuthFailed);
    }
  }

  @override
  Future<String?> pickAndReadVaultBackupEnvelope() async =>
      nextBackupEnvelopeToPick;

  @override
  Future<ProvisioningStatusDto?> getProvisioningStatus() async =>
      provisioningStatus;

  @override
  Future<void> shareExportFiles(List<String> paths, String mimeType) async {
    sharedPaths.addAll(paths);
  }

  @override
  Future<void> copyImageSensitive(String path) async {
    copiedPaths.add(path);
  }

  @override
  Future<String> saveToPublicStorage(String path, String mimeType) async {
    savedPaths.add(path);
    return path;
  }

  @override
  Future<CacheStats> sweepExpiredCache({
    String? activeSessionId,
    bool forceAll = false,
  }) async {
    sweepCount++;
    return CacheStats(
      fileCount: 0,
      totalBytes: 0,
      inboxRemainingCount: inboxRemainingCount,
    );
  }
}
