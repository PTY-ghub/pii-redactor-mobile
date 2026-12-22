import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// CGPDFDocument-based PDF prober, unified .cropBox renderer, and mask burn-in exporter.
/// Zero PDFKit dependency; zero text layer retention on export.
final class PdfPageRenderer {
  static let maxPageSide: Double = 4096.0
  static let maxPagePixels: Double = 12_000_000.0

  private let registry: IosSourceRegistry
  private let imageCodec: ImageIoCodecAndBurnIn

  init(registry: IosSourceRegistry, imageCodec: ImageIoCodecAndBurnIn) {
    self.registry = registry
    self.imageCodec = imageCodec
  }

  // MARK: - Shared PDF Opening & Visual Geometry

  static func openPdfDocument(data: Data) throws -> CGPDFDocument {
    guard let provider = CGDataProvider(data: data as CFData),
          let doc = CGPDFDocument(provider) else {
      throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid PDF document")
    }
    if doc.isEncrypted || !doc.isUnlocked {
      throw IosBridgeError.make("ERR_PDF_ENCRYPTED", "Encrypted PDF rejected Fail-Closed")
    }
    return doc
  }

  /// Returns visual width/height in PDF points after accounting for /Rotate (90/270 swaps W & H).
  static func visualPageSizePt(for page: CGPDFPage) -> CGSize {
    let crop = page.getBoxRect(.cropBox)
    let rot = ((page.rotationAngle % 360) + 360) % 360
    if rot == 90 || rot == 270 {
      return CGSize(width: abs(crop.height), height: abs(crop.width))
    }
    return CGSize(width: abs(crop.width), height: abs(crop.height))
  }

  /// Single shared synchronous .cropBox drawer used by inference, preview, and burn-in export.
  static func drawCropBox(_ page: CGPDFPage, in ctx: CGContext, targetSize: CGSize) {
    autoreleasepool {
      let targetRect = CGRect(origin: .zero, size: targetSize)
      ctx.saveGState()
      ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      ctx.fill(targetRect)
      let transform = page.getDrawingTransform(
        .cropBox,
        rect: targetRect,
        rotate: 0,
        preserveAspectRatio: true
      )
      ctx.concatenate(transform)
      ctx.drawPDFPage(page)
      ctx.restoreGState()
    }
  }

  static func clampedTargetSizePx(visualPt: CGSize, maxDpi: Double) -> (width: Int, height: Int) {
    let rawW = max(1.0, (Double(visualPt.width) * maxDpi / 72.0).rounded())
    let rawH = max(1.0, (Double(visualPt.height) * maxDpi / 72.0).rounded())

    var scale = 1.0
    let longest = max(rawW, rawH)
    if longest > maxPageSide {
      scale = min(scale, maxPageSide / longest)
    }
    let pixels = rawW * rawH * scale * scale
    if pixels > maxPagePixels {
      scale *= sqrt(maxPagePixels / pixels)
    }
    let finalW = max(1, Int((rawW * scale).rounded()))
    let finalH = max(1, Int((rawH * scale).rounded()))
    return (finalW, finalH)
  }

  static func clampedTargetSizeForLongEdge(visualPt: CGSize, maxLongEdge: Int) -> (width: Int, height: Int) {
    let longestPt = max(1.0, Double(max(visualPt.width, visualPt.height)))
    let scale = Double(max(32, maxLongEdge)) / longestPt
    let w = max(1, Int((Double(visualPt.width) * scale).rounded()))
    let h = max(1, Int((Double(visualPt.height) * scale).rounded()))
    return (w, h)
  }

  // MARK: - Public Operations

  func probePdfHeader(entry: SourceEntry) throws -> MediaHeaderDto {
    return try autoreleasepool {
      let doc = try Self.openPdfDocument(data: entry.payload.data)
      let count = doc.numberOfPages
      var errorCode: String? = nil
      if count <= 0 {
        errorCode = "ERR_MEDIA_CORRUPT"
      } else if count > IosSourceRegistry.maxPdfPages {
        errorCode = "ERR_PDF_PAGE_LIMIT"
      }

      var w: Int64 = 595
      var h: Int64 = 842
      if let first = doc.page(at: 1) {
        let sz = Self.visualPageSizePt(for: first)
        w = Int64(sz.width.rounded())
        h = Int64(sz.height.rounded())
      }

      let header = MediaHeaderDto(
        sourceHandle: entry.handle,
        mimeType: "application/pdf",
        fileBytes: Int64(entry.payload.byteCount),
        width: w,
        height: h,
        pageCount: Int64(count),
        isPdf: true,
        isAnimated: false,
        hasCameraExif: false,
        errorCode: errorCode
      )
      registry.setHeader(header, for: entry.handle)
      return header
    }
  }

  func decodePdfPageImage(entry: SourceEntry, pageIndex: Int, maxLongEdge: Int) throws -> CGImage {
    return try autoreleasepool {
      let doc = try Self.openPdfDocument(data: entry.payload.data)
      guard let page = doc.page(at: pageIndex + 1) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid PDF page index")
      }
      let visualPt = Self.visualPageSizePt(for: page)
      let sz = Self.clampedTargetSizeForLongEdge(visualPt: visualPt, maxLongEdge: maxLongEdge)

      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
      guard let ctx = CGContext(
        data: nil,
        width: sz.width,
        height: sz.height,
        bitsPerComponent: 8,
        bytesPerRow: sz.width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to create PDF render context")
      }
      Self.drawCropBox(page, in: ctx, targetSize: CGSize(width: sz.width, height: sz.height))
      guard let img = ctx.makeImage() else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to render PDF page")
      }
      return img
    }
  }

  func decodePdfPreviewJpeg(entry: SourceEntry, pageIndex: Int, maxLongEdge: Int) throws -> Data {
    return try autoreleasepool {
      let img = try decodePdfPageImage(entry: entry, pageIndex: pageIndex, maxLongEdge: maxLongEdge)
      return try imageCodec.encodeJpegZeroMetadata(cgImage: img, quality: 0.85)
    }
  }

  func renderPdfPageJpegWithMasks(
    entry: SourceEntry,
    pageIndex: Int,
    masks: [NormalizedBoxDto],
    maxDpi: Int,
    jpegQuality: Int
  ) throws -> PageJpegResultDto {
    return try autoreleasepool {
      let doc = try Self.openPdfDocument(data: entry.payload.data)
      guard let page = doc.page(at: pageIndex + 1) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid PDF page index")
      }
      let visualPt = Self.visualPageSizePt(for: page)
      let sz = Self.clampedTargetSizePx(visualPt: visualPt, maxDpi: Double(max(72, maxDpi)))

      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
      guard let ctx = CGContext(
        data: nil,
        width: sz.width,
        height: sz.height,
        bitsPerComponent: 8,
        bytesPerRow: sz.width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to create PDF export context")
      }

      Self.drawCropBox(page, in: ctx, targetSize: CGSize(width: sz.width, height: sz.height))
      ImageIoCodecAndBurnIn.drawNormalizedMasks(
        masks,
        in: ctx,
        fullWidth: CGFloat(sz.width),
        fullHeight: CGFloat(sz.height),
        cropTop: 0,
        cropHeight: CGFloat(sz.height)
      )

      guard let burned = ctx.makeImage() else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to finalize burned PDF page")
      }
      let jpeg = try imageCodec.encodeJpegZeroMetadata(
        cgImage: burned,
        quality: Double(jpegQuality) / 100.0
      )

      return PageJpegResultDto(
        jpegBytes: FlutterStandardTypedData(bytes: jpeg),
        pageWidthPt: Double(visualPt.width),
        pageHeightPt: Double(visualPt.height)
      )
    }
  }
}
