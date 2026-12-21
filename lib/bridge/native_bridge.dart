import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../core/runtime_paths.dart';
import '../core/types.dart';
import 'native_bridge.g.dart';

class CacheStats {
  const CacheStats({required this.fileCount, required this.totalBytes});

  final int fileCount;
  final int totalBytes;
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

/// Abstract host bridge allowing seamless unit/widget testing via [FakeNativeHostBridge].
abstract class NativeHostBridge {
  Future<RuntimePaths> getRuntimePaths();
  Future<List<int>> pickMediaSources({bool allowMultiple = true});
  Future<List<int>> consumePendingShareHandles();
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
  Future<DetProbMapDto> runOcrDet(int frameHandle);
  Future<List<RecTokenRawDto>> cropAndRunOcrClsRec(
    int frameHandle,
    List<QuadDto> quads,
  );
  Future<YunetRawOutputDto> runYunetFace(int frameHandle);
  Future<List<NormalizedRect>> scanBarcodes(int frameHandle);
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

  Future<void> shareExportFiles(List<String> paths, String mimeType);
  Future<void> copyImageSensitive(String path);
  Future<String> saveToPublicStorage(String path, String mimeType);
  Future<CacheStats> sweepExpiredCache({
    String? activeSessionId,
    bool forceAll = false,
  });
}

class PigeonNativeHostBridge implements NativeHostBridge {
  PigeonNativeHostBridge([NativeHostApi? api]) : _api = api ?? NativeHostApi();

  final NativeHostApi _api;

  Future<T> _guard<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on PlatformException catch (e) {
      throw RedactionException(ErrorCode.fromNativeCode(e.code));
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
  Future<List<int>> pickMediaSources({bool allowMultiple = true}) =>
      _guard(() => _api.pickMediaSources(allowMultiple));

  @override
  Future<List<int>> consumePendingShareHandles() =>
      _guard(() => _api.consumePendingShareHandles());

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
  Future<DetProbMapDto> runOcrDet(int frameHandle) =>
      _guard(() => _api.runOcrDet(frameHandle));

  @override
  Future<List<RecTokenRawDto>> cropAndRunOcrClsRec(
    int frameHandle,
    List<QuadDto> quads,
  ) => _guard(() => _api.cropAndRunOcrClsRec(frameHandle, quads));

  @override
  Future<YunetRawOutputDto> runYunetFace(int frameHandle) =>
      _guard(() => _api.runYunetFace(frameHandle));

  @override
  Future<List<NormalizedRect>> scanBarcodes(int frameHandle) => _guard(
    () async {
      final List<NormalizedBoxDto> boxes = await _api.scanBarcodes(frameHandle);
      return boxes
          .map((b) => NormalizedRect(x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1))
          .toList(growable: false);
    },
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
    return CacheStats(fileCount: dto.fileCount, totalBytes: dto.totalBytes);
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
  final Map<int, MediaHeader> headers = <int, MediaHeader>{};
  final Set<int> disposedHandles = <int>{};
  final List<String> sharedPaths = <String>[];
  final List<String> copiedPaths = <String>[];
  final List<String> savedPaths = <String>[];
  int sweepCount = 0;
  List<int> nextPickedHandles = <int>[];
  List<int> pendingShareHandles = <int>[];
  int? nextClipboardHandle;
  int? nextCameraHandle;
  bool nextBiometricAuthResult = true;
  int biometricAuthCalls = 0;
  int? lastPdfDpi;
  int? lastPdfQuality;

  @override
  Future<RuntimePaths> getRuntimePaths() async => runtimePaths;

  @override
  Future<List<int>> pickMediaSources({bool allowMultiple = true}) async =>
      List<int>.from(nextPickedHandles);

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
  Future<List<int>> consumePendingShareHandles() async {
    final List<int> out = List<int>.from(pendingShareHandles);
    pendingShareHandles = <int>[];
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
  Future<DetProbMapDto> runOcrDet(int frameHandle) async {
    return DetProbMapDto(
      width: 32,
      height: 32,
      srcWidth: 1000,
      srcHeight: 1400,
      resizedWidth: 32,
      resizedHeight: 32,
      probMap: Uint8List(32 * 32),
    );
  }

  @override
  Future<List<RecTokenRawDto>> cropAndRunOcrClsRec(
    int frameHandle,
    List<QuadDto> quads,
  ) async => const <RecTokenRawDto>[];

  @override
  Future<YunetRawOutputDto> runYunetFace(int frameHandle) async {
    return YunetRawOutputDto(
      inputWidth: 64,
      inputHeight: 64,
      srcWidth: 1000,
      srcHeight: 1400,
      tensorsBytes: List<Uint8List>.generate(12, (_) => Uint8List(0)),
    );
  }

  @override
  Future<List<NormalizedRect>> scanBarcodes(int frameHandle) async =>
      const <NormalizedRect>[];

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
    return const CacheStats(fileCount: 0, totalBytes: 0);
  }
}
