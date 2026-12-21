import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/bridge/native_bridge.g.dart',
    dartOptions: DartOptions(),
    kotlinOut:
        'android/app/src/main/kotlin/io/piiredactor/mobile/NativeBridge.g.kt',
    kotlinOptions: KotlinOptions(
      package: 'io.piiredactor.mobile',
    ),
    dartPackageName: 'pii_redactor_mobile',
  ),
)
class RuntimePathsDto {
  RuntimePathsDto({
    required this.modelsDir,
    required this.dataDir,
    required this.cacheDir,
  });

  final String modelsDir;
  final String dataDir;
  final String cacheDir;
}

class MediaHeaderDto {
  MediaHeaderDto({
    required this.sourceHandle,
    required this.mimeType,
    required this.fileBytes,
    required this.width,
    required this.height,
    required this.pageCount,
    required this.isPdf,
    required this.isAnimated,
    required this.hasCameraExif,
    this.errorCode,
  });

  final int sourceHandle;
  final String mimeType;
  final int fileBytes;
  final int width;
  final int height;
  final int pageCount;
  final bool isPdf;
  final bool isAnimated;
  final bool hasCameraExif;
  final String? errorCode;
}

class FrameDecodeSpecDto {
  FrameDecodeSpecDto({
    required this.pageIndex,
    required this.maxLongEdge,
    required this.cropTop,
    required this.cropHeight,
  });

  final int pageIndex;
  final int maxLongEdge;

  /// -1 means full image height (no tile crop).
  final int cropTop;
  final int cropHeight;
}

class FrameInfoDto {
  FrameInfoDto({
    required this.frameHandle,
    required this.width,
    required this.height,
  });

  final int frameHandle;
  final int width;
  final int height;
}

class ProxyRgbDto {
  ProxyRgbDto({
    required this.width,
    required this.height,
    required this.rgbBytes,
  });

  final int width;
  final int height;
  final Uint8List rgbBytes;
}

class DetProbMapDto {
  DetProbMapDto({
    required this.width,
    required this.height,
    required this.srcWidth,
    required this.srcHeight,
    required this.resizedWidth,
    required this.resizedHeight,
    required this.probMap,
  });

  final int width;
  final int height;
  final int srcWidth;
  final int srcHeight;
  final int resizedWidth;
  final int resizedHeight;
  final Uint8List probMap;
}

class QuadDto {
  QuadDto({required this.points});

  /// Flattened [x0, y0, x1, y1, x2, y2, x3, y3] in frame pixel coordinates.
  final Float64List points;
}

class RecTokenRawDto {
  RecTokenRawDto({
    required this.quadIndex,
    required this.tokenIds,
    required this.maxProbs,
    required this.timeSteps,
  });

  final int quadIndex;
  final Int32List tokenIds;
  final Float64List maxProbs;
  final int timeSteps;
}

class YunetRawOutputDto {
  YunetRawOutputDto({
    required this.inputWidth,
    required this.inputHeight,
    required this.srcWidth,
    required this.srcHeight,
    required this.tensorsBytes,
  });

  final int inputWidth;
  final int inputHeight;
  final int srcWidth;
  final int srcHeight;
  final List<Uint8List> tensorsBytes;
}

class NormalizedBoxDto {
  NormalizedBoxDto({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    this.polygonPoints,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;

  /// Optional 4-vertex OBB polygon [x0,y0,x1,y1,x2,y2,x3,y3] in [0,1] coords for tilted text (> 5 deg).
  final Float64List? polygonPoints;
}

class PageJpegResultDto {
  PageJpegResultDto({
    required this.jpegBytes,
    required this.pageWidthPt,
    required this.pageHeightPt,
  });

  final Uint8List jpegBytes;
  final double pageWidthPt;
  final double pageHeightPt;
}

class CacheStatsDto {
  CacheStatsDto({
    required this.fileCount,
    required this.totalBytes,
  });

  final int fileCount;
  final int totalBytes;
}

@HostApi()
abstract class NativeHostApi {
  @async
  RuntimePathsDto getRuntimePaths();

  @async
  List<int> pickMediaSources(bool allowMultiple);

  @async
  List<int> consumePendingShareHandles();

  @async
  int? importImageFromClipboard();

  @async
  int? capturePaperDocumentInMemory();

  @async
  bool authenticateForVaultReveal(String reason);

  @async
  MediaHeaderDto probeMediaHeader(int sourceHandle);

  @async
  void disposeSourceHandle(int sourceHandle);

  @async
  FrameInfoDto decodeInferenceFrame(int sourceHandle, FrameDecodeSpecDto spec);

  @async
  DetProbMapDto runOcrDet(int frameHandle);

  @async
  List<RecTokenRawDto> cropAndRunOcrClsRec(
    int frameHandle,
    List<QuadDto> quads,
  );

  @async
  YunetRawOutputDto runYunetFace(int frameHandle);

  @async
  List<NormalizedBoxDto> scanBarcodes(int frameHandle);

  @async
  ProxyRgbDto? extractFrameProxyRgb(int frameHandle, int maxWidth);

  @async
  void releaseFrame(int frameHandle);

  @async
  Uint8List decodePreviewTile(int sourceHandle, FrameDecodeSpecDto spec);

  @async
  void commitImageBurnIn(
    int sourceHandle,
    List<NormalizedBoxDto> masks,
    String outPath,
    int maxLongEdge,
    int jpegQuality,
    bool asPng,
  );

  @async
  Uint8List renderBurnedTileRgb(
    int sourceHandle,
    int cropTop,
    int cropHeight,
    List<NormalizedBoxDto> masks,
  );

  @async
  PageJpegResultDto renderPdfPageJpegWithMasks(
    int sourceHandle,
    int pageIndex,
    List<NormalizedBoxDto> masks,
    int maxDpi,
    int jpegQuality,
  );

  @async
  String? loadEncryptedVaultJson();

  @async
  void saveEncryptedVaultJson(String plainJson);

  @async
  void resetEncryptedVault();

  @async
  void shareExportFiles(List<String> paths, String mimeType);

  @async
  void copyImageSensitive(String path);

  @async
  String saveToPublicStorage(String path, String mimeType);

  @async
  CacheStatsDto sweepExpiredCache(String? activeSessionId, bool forceAll);
}
