/// Core domain models, enums, and session hierarchy for pii-redactor-mobile.
library;

import 'dart:math' as math;
import 'dart:typed_data';

class NormalizedPoint {
  const NormalizedPoint(this.x, this.y);

  final double x;
  final double y;
}

class NormalizedRect {
  const NormalizedRect({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;

  double get width => math.max(0.0, x1 - x0);
  double get height => math.max(0.0, y1 - y0);
  double get area => width * height;
  double get centerX => (x0 + x1) * 0.5;
  double get centerY => (y0 + y1) * 0.5;

  NormalizedRect clampUnit() {
    final double nx0 = x0.clamp(0.0, 1.0);
    final double ny0 = y0.clamp(0.0, 1.0);
    final double nx1 = x1.clamp(nx0, 1.0);
    final double ny1 = y1.clamp(ny0, 1.0);
    return NormalizedRect(x0: nx0, y0: ny0, x1: nx1, y1: ny1);
  }

  double iou(NormalizedRect other) {
    final double ix0 = math.max(x0, other.x0);
    final double iy0 = math.max(y0, other.y0);
    final double ix1 = math.min(x1, other.x1);
    final double iy1 = math.min(y1, other.y1);
    final double inter = math.max(0.0, ix1 - ix0) * math.max(0.0, iy1 - iy0);
    if (inter <= 0.0) return 0.0;
    final double union = area + other.area - inter;
    return union <= 0.0 ? 0.0 : inter / union;
  }

  bool containsPoint(double px, double py, {double pad = 0.0}) {
    return px >= x0 - pad && px <= x1 + pad && py >= y0 - pad && py <= y1 + pad;
  }
}

enum MaskSource {
  regex,
  wordlist,
  formAnchor,
  chatUi,
  face,
  barcode,
  manual;

  bool get isTextBased =>
      this == MaskSource.regex ||
      this == MaskSource.wordlist ||
      this == MaskSource.formAnchor;

  String get labelZh => switch (this) {
    MaskSource.regex => '证件/号',
    MaskSource.wordlist => '词库',
    MaskSource.formAnchor => '表单',
    MaskSource.chatUi => '聊天',
    MaskSource.face => '人脸',
    MaskSource.barcode => '码',
    MaskSource.manual => '手动',
  };
}

class MaskRegion {
  const MaskRegion({
    required this.id,
    required this.rect,
    required this.source,
    this.category = '',
    this.matchedText,
    this.removed = false,
    this.polygon,
  });

  final String id;
  final NormalizedRect rect;
  final MaskSource source;
  final String category;

  /// Only kept in volatile session memory while editing (for "Add to Allowlist"),
  /// cleared immediately on session dispose and NEVER logged.
  final String? matchedText;
  final bool removed;

  /// Optional 4-vertex normalized OBB polygon for tilted text (> 5 deg).
  final List<NormalizedPoint>? polygon;

  bool containsPoint(double px, double py, {double pad = 0.0}) {
    final List<NormalizedPoint>? poly = polygon;
    if (poly == null || poly.length < 3) {
      return rect.containsPoint(px, py, pad: pad);
    }
    if (!rect.containsPoint(px, py, pad: pad)) return false;
    // Ray-casting point-in-polygon test
    bool inside = false;
    for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final double xi = poly[i].x;
      final double yi = poly[i].y;
      final double xj = poly[j].x;
      final double yj = poly[j].y;
      final bool intersect =
          ((yi > py) != (yj > py)) &&
          (px <
              (xj - xi) * (py - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  MaskRegion copyWith({
    NormalizedRect? rect,
    bool? removed,
    String? matchedText,
    bool clearMatchedText = false,
    List<NormalizedPoint>? polygon,
  }) {
    return MaskRegion(
      id: id,
      rect: rect ?? this.rect,
      source: source,
      category: category,
      matchedText: clearMatchedText ? null : (matchedText ?? this.matchedText),
      removed: removed ?? this.removed,
      polygon: polygon ?? this.polygon,
    );
  }
}

enum ReviewReason {
  docZeroContent,
  headerOrPageLowOcrConf,
  anchorWithoutRedaction,
  chatUiSuspectedUnrouted;

  String get titleZh => switch (this) {
    ReviewReason.docZeroContent => '页面疑似无可读文字，建议人工核对',
    ReviewReason.headerOrPageLowOcrConf => '表头或整页识别清晰度偏低',
    ReviewReason.anchorWithoutRedaction => '发现强表单标签但右侧未遮罩',
    ReviewReason.chatUiSuspectedUnrouted => '疑似聊天截图，建议开启聊天模式',
  };
}

class SuspectRegion {
  const SuspectRegion({
    required this.id,
    required this.reason,
    this.rect,
    this.reviewed = false,
  });

  final String id;
  final ReviewReason reason;
  final NormalizedRect? rect;
  final bool reviewed;

  SuspectRegion copyWith({bool? reviewed}) {
    return SuspectRegion(
      id: id,
      reason: reason,
      rect: rect,
      reviewed: reviewed ?? this.reviewed,
    );
  }
}

enum RedactionMode {
  auto,
  chat,
  document;

  String get labelZh => switch (this) {
    RedactionMode.auto => '自动',
    RedactionMode.chat => '聊天',
    RedactionMode.document => '文档',
  };
}

enum ErrorCode {
  errPdfEncrypted,
  errPdfPageLimit,
  errBatchLimit,
  errFileTooLarge,
  errImageTooLarge,
  errAnimatedUnsupported,
  errMediaCorrupt,
  errUnsupportedMime,
  errVaultDecryptFailed,
  errExportWriteFailed,
  errICloudNotDownloaded,
  errClipboardEmptyOrDenied,
  errPhotoSaveDenied,
  errVisionInferenceFailed,
  errVaultBackupAuthFailed,
  errUnknownNative;

  String get code => switch (this) {
    ErrorCode.errPdfEncrypted => 'ERR_PDF_ENCRYPTED',
    ErrorCode.errPdfPageLimit => 'ERR_PDF_PAGE_LIMIT',
    ErrorCode.errBatchLimit => 'ERR_BATCH_LIMIT',
    ErrorCode.errFileTooLarge => 'ERR_FILE_TOO_LARGE',
    ErrorCode.errImageTooLarge => 'ERR_IMAGE_TOO_LARGE',
    ErrorCode.errAnimatedUnsupported => 'ERR_ANIMATED_UNSUPPORTED',
    ErrorCode.errMediaCorrupt => 'ERR_MEDIA_CORRUPT',
    ErrorCode.errUnsupportedMime => 'ERR_UNSUPPORTED_MIME',
    ErrorCode.errVaultDecryptFailed => 'ERR_VAULT_DECRYPT_FAILED',
    ErrorCode.errExportWriteFailed => 'ERR_EXPORT_WRITE_FAILED',
    ErrorCode.errICloudNotDownloaded => 'ERR_ICLOUD_NOT_DOWNLOADED',
    ErrorCode.errClipboardEmptyOrDenied => 'ERR_CLIPBOARD_EMPTY_OR_DENIED',
    ErrorCode.errPhotoSaveDenied => 'ERR_PHOTO_SAVE_DENIED',
    ErrorCode.errVisionInferenceFailed => 'ERR_VISION_INFERENCE_FAILED',
    ErrorCode.errVaultBackupAuthFailed => 'ERR_VAULT_BACKUP_AUTH_FAILED',
    ErrorCode.errUnknownNative => 'ERR_UNKNOWN_NATIVE',
  };

  /// Preset zero-plaintext user message (never includes original filename or URI).
  String get messageZh => switch (this) {
    ErrorCode.errPdfEncrypted => '该 PDF 已加密，出于安全原则已拦截，请先解除密码后再导入。',
    ErrorCode.errPdfPageLimit => '单份 PDF 超出 30 页上限，请拆分后导入。',
    ErrorCode.errBatchLimit => '单次批量导入最多支持 9 份文件。',
    ErrorCode.errFileTooLarge => '单文件体积超过 50 MB 上限，无法处理。',
    ErrorCode.errImageTooLarge => '图片总像素或单边超出安全上限（64 MP / 32000 px）。',
    ErrorCode.errAnimatedUnsupported => '暂不支持动态图（GIF / 动态 WebP）脱敏。',
    ErrorCode.errMediaCorrupt => '文件已损坏或无法解码，已安全拦截。',
    ErrorCode.errUnsupportedMime => '不支持的文件类型，仅支持常见图片与 PDF。',
    ErrorCode.errVaultDecryptFailed => '本地加密词库校验失败，为防止漏涂已暂停自动脱敏。',
    ErrorCode.errExportWriteFailed => '导出文件写入失败，请检查设备剩余空间后重试。',
    ErrorCode.errICloudNotDownloaded =>
      '该文件仍在 iCloud 云端，请先在「文件」App 中下载到本地后再导入。',
    ErrorCode.errClipboardEmptyOrDenied => '剪贴板暂无可用图片，或系统未允许本次粘贴读取。',
    ErrorCode.errPhotoSaveDenied => '未获得相册写入权限，请在系统设置中允许「仅添加照片」后重试。',
    ErrorCode.errVisionInferenceFailed => '本地文字与视觉识别引擎执行失败，请重试或换一张图片。',
    ErrorCode.errVaultBackupAuthFailed => '备份口令错误或备份文件已损坏，已安全中止导入，现有词库未改动。',
    ErrorCode.errUnknownNative => '本地处理发生未知系统错误，请重试。',
  };

  static ErrorCode fromNativeCode(String? raw) {
    for (final ErrorCode value in ErrorCode.values) {
      if (value.code == raw) return value;
    }
    return ErrorCode.errUnknownNative;
  }
}

class RedactionException implements Exception {
  const RedactionException(this.errorCode, {this.nativeOsStatus});

  final ErrorCode errorCode;
  final int? nativeOsStatus;

  @override
  String toString() => nativeOsStatus == null
      ? 'RedactionException(${errorCode.code})'
      : 'RedactionException(${errorCode.code}, osStatus=$nativeOsStatus)';
}

enum SessionState {
  idle,
  ingesting,
  detecting,
  editing,
  committing,
  exported,
  failed,
  disposed,
}

class CharSpanPx {
  const CharSpanPx({
    required this.char,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final String char;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
}

class OcrTextToken {
  const OcrTextToken({
    required this.text,
    required this.confidence,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    this.charBoxes = const <CharSpanPx>[],
  });

  final String text;
  final double confidence;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final List<CharSpanPx> charBoxes;

  double get width => math.max(0.0, x1 - x0);
  double get height => math.max(0.0, y1 - y0);
  double get centerY => (y0 + y1) * 0.5;
}

class RawDetectionBox {
  const RawDetectionBox({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.source,
    this.category = '',
    this.matchedText,
    this.quadPx,
  });

  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final MaskSource source;
  final String category;
  final String? matchedText;

  /// Optional 4-vertex pixel-space OBB quad [TL, TR, BR, BL] from DBNet.
  final List<NormalizedPoint>? quadPx;
}

class MediaHeader {
  const MediaHeader({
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
  final ErrorCode? errorCode;

  bool get isLongImage => !isPdf && width > 0 && (height / width) > 2.5;
}

class ProxyRgbImage {
  const ProxyRgbImage({
    required this.width,
    required this.height,
    required this.rgbBytes,
  });

  final int width;
  final int height;
  final Uint8List rgbBytes;
}

class PageEntry {
  PageEntry({
    required this.pageIndex,
    required this.width,
    required this.height,
    this.isReady = false,
    this.isBlank = false,
    this.tokens = const <OcrTextToken>[],
    this.faceBoxes = const <NormalizedRect>[],
    this.barcodeBoxes = const <NormalizedRect>[],
    this.masks = const <MaskRegion>[],
    this.suspects = const <SuspectRegion>[],
    this.effectiveMode = RedactionMode.document,
    this.autoActivatedChat = false,
    this.removedAutoKeys = const <String>{},
    this.excludedFromExport = false,
    this.chatProxyRgb,
  });

  final int pageIndex;
  int width;
  int height;
  bool isReady;
  bool isBlank;
  List<OcrTextToken> tokens;
  List<NormalizedRect> faceBoxes;
  List<NormalizedRect> barcodeBoxes;
  List<MaskRegion> masks;
  List<SuspectRegion> suspects;
  RedactionMode effectiveMode;
  bool autoActivatedChat;
  Set<String> removedAutoKeys;
  bool excludedFromExport;
  ProxyRgbImage? chatProxyRgb;

  List<MaskRegion> get activeMasks =>
      masks.where((m) => !m.removed).toList(growable: false);

  List<MaskRegion> activeMasksFiltered(Set<MaskSource> disabledSources) => masks
      .where(
        (m) =>
            !m.removed &&
            (m.source == MaskSource.manual ||
                !disabledSources.contains(m.source)),
      )
      .toList(growable: false);

  List<SuspectRegion> get unreviewedSuspects =>
      suspects.where((s) => !s.reviewed).toList(growable: false);

  /// Clears volatile OCR plaintext tokens and matched text references.
  void scrubPlaintext() {
    tokens = const <OcrTextToken>[];
    chatProxyRgb = null;
    masks = masks
        .map((m) => m.copyWith(clearMatchedText: true))
        .toList(growable: false);
  }
}

class DocumentEntry {
  DocumentEntry({
    required this.id,
    required this.sourceHandle,
    required this.header,
    required this.pages,
    this.errorCode,
    this.mode = RedactionMode.auto,
    this.exportedPath,
  });

  final String id;
  final int sourceHandle;
  final MediaHeader? header;
  final List<PageEntry> pages;
  final ErrorCode? errorCode;
  RedactionMode mode;
  String? exportedPath;

  bool get hasFailed => errorCode != null;
  bool get isPdf => header?.isPdf ?? false;
}
