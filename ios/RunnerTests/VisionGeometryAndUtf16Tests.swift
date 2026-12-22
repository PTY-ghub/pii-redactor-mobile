import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Runner

final class VisionGeometryAndUtf16Tests: XCTestCase {
  // MARK: - Synthetic Media Generators

  private func renderTextImage(
    size: CGSize,
    items: [(String, CGPoint, CGFloat)]
  ) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let uiImage = renderer.image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
      for (text, origin, fontSize) in items {
        let attrs: [NSAttributedString.Key: Any] = [
          .font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
          .foregroundColor: UIColor.black,
        ]
        (text as NSString).draw(at: origin, withAttributes: attrs)
      }
    }
    return uiImage.cgImage!
  }

  private func encodePng(_ cgImage: CGImage, orientation: Int? = nil) -> Data {
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    var props: [CFString: Any] = [:]
    if let ori = orientation {
      props[kCGImagePropertyOrientation] = ori
    }
    CGImageDestinationAddImage(dest, cgImage, props.isEmpty ? nil : props as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(dest))
    return out as Data
  }

  /// Creates a 1-page PDF with non-zero origin CropBox and 90° rotation.
  private func makeRotatedCropBoxPdf(text: String) -> Data {
    let out = NSMutableData()
    // MediaBox 0,0,600,800; CropBox offset at (50, 60, 400, 300) with /Rotate 90.
    let mediaBox = CGRect(x: 0, y: 0, width: 600, height: 800)
    guard let consumer = CGDataConsumer(data: out as CFMutableData),
          let pdfCtx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
      XCTFail("Failed to create PDF context")
      return Data()
    }

    var cropBox = CGRect(x: 50, y: 60, width: 400, height: 300)
    var mBox = mediaBox
    let pageInfo: [CFString: Any] = [
      kCGPDFContextMediaBox: Data(bytes: &mBox, count: MemoryLayout<CGRect>.size),
      kCGPDFContextCropBox: Data(bytes: &cropBox, count: MemoryLayout<CGRect>.size),
    ]
    pdfCtx.beginPDFPage(pageInfo as CFDictionary)
    pdfCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    pdfCtx.fill(mediaBox)

    // Draw high-contrast text inside CropBox region.
    UIGraphicsPushContext(pdfCtx)
    pdfCtx.saveGState()
    // Flip for UIKit string drawing inside CropBox
    pdfCtx.translateBy(x: 0, y: 800)
    pdfCtx.scaleBy(x: 1, y: -1)
    let attrs: [NSAttributedString.Key: Any] = [
      .font: UIFont.boldSystemFont(ofSize: 28),
      .foregroundColor: UIColor.black,
    ]
    // In flipped coords, y = 800 - (60 + 220) = 520 sits inside CropBox [60..360].
    (text as NSString).draw(at: CGPoint(x: 90, y: 520), withAttributes: attrs)
    pdfCtx.restoreGState()
    UIGraphicsPopContext()

    pdfCtx.endPDFPage()
    pdfCtx.closePDF()

    // Inject `/Rotate 90` into the page dictionary (pure ASCII PDF syntax patch for test).
    var pdfStr = String(data: out as Data, encoding: .isoLatin1)!
    if let range = pdfStr.range(of: "/Type /Page") {
      pdfStr.insert(contentsOf: " /Rotate 90", at: range.upperBound)
    }
    return pdfStr.data(using: .isoLatin1)!
  }

  private func verifyRegionIsPureBlack(_ cgImage: CGImage, rect: CGRect, inset: Int = 2) {
    let w = cgImage.width
    let h = cgImage.height
    var rgba = [UInt8](repeating: 255, count: w * h * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
      data: &rgba,
      width: w,
      height: h,
      bitsPerComponent: 8,
      bytesPerRow: w * 4,
      space: cs,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

    let x0 = max(0, Int(rect.minX.rounded()) + inset)
    let x1 = min(w - 1, Int(rect.maxX.rounded()) - inset)
    let y0 = max(0, Int(rect.minY.rounded()) + inset)
    let y1 = min(h - 1, Int(rect.maxY.rounded()) - inset)
    XCTAssertLessThan(x0, x1)
    XCTAssertLessThan(y0, y1)

    var total = 0
    var black = 0
    for y in y0...y1 {
      for x in x0...x1 {
        let off = (y * w + x) * 4
        total += 1
        if rgba[off] <= 5 && rgba[off + 1] <= 5 && rgba[off + 2] <= 5 {
          black += 1
        }
      }
    }
    XCTAssertGreaterThan(total, 0)
    XCTAssertEqual(black, total, "Burned mask region must have 100% #000000 coverage")
  }

  // MARK: - Tests

  func testFourQuadrantVisionGeometryAndUtf16EmojiCharBoxesAndBurnIn() async throws {
    let registry = IosSourceRegistry()
    let codec = ImageIoCodecAndBurnIn(registry: registry)
    let vision = VisionInferenceService(registry: registry)

    // Note: Keep sentinel string strictly inside assertions (never print it to stdout/logs!).
    let sentinel = ["SENTINEL", "PII", "13800138000"].joined(separator: "_")
    let img = renderTextImage(
      size: CGSize(width: 1200, height: 1000),
      items: [
        ("TOPLEFT", CGPoint(x: 80, y: 80), 42),
        ("TOPRIGHT", CGPoint(x: 820, y: 80), 42),
        ("BOTTOMLEFT", CGPoint(x: 80, y: 820), 42),
        ("🇺🇸\(sentinel)", CGPoint(x: 320, y: 460), 36),
      ]
    )

    let result = try await vision.detectOnImage(img, forceFast: false)
    XCTAssertFalse(result.tokens.isEmpty)

    var sawTopLeft = false
    var sawTopRight = false
    var sawBottomLeft = false
    var targetToken: VisionTextTokenDto?

    for tok in result.tokens {
      // Invariant: charBoxesFlat has exactly 4 * text.utf16.count Float64 values.
      let floatCount = tok.charBoxesFlat.data.count / MemoryLayout<Double>.size
      XCTAssertEqual(floatCount, 4 * tok.text.utf16.count)

      let cx = (tok.x0 + tok.x1) * 0.5
      let cy = (tok.y0 + tok.y1) * 0.5
      if tok.text.contains("TOPLEFT") {
        sawTopLeft = true
        XCTAssertLessThan(cx, 600)
        XCTAssertLessThan(cy, 500)
      }
      if tok.text.contains("TOPRIGHT") {
        sawTopRight = true
        XCTAssertGreaterThan(cx, 600)
        XCTAssertLessThan(cy, 500)
      }
      if tok.text.contains("BOTTOMLEFT") {
        sawBottomLeft = true
        XCTAssertLessThan(cx, 600)
        XCTAssertGreaterThan(cy, 500)
      }
      if tok.text.contains("13800138000") {
        targetToken = tok
      }
    }

    XCTAssertTrue(sawTopLeft)
    XCTAssertTrue(sawTopRight)
    XCTAssertTrue(sawBottomLeft)
    let hit = try XCTUnwrap(targetToken)

    // Burn in normalized box for the detected token and assert 100% #000000 pixel coverage.
    let pngData = encodePng(img)
    let handle = try registry.registerData(pngData, mimeHint: "image/png")
    let entry = try registry.sourceEntry(for: handle)
    let outPath = FileManager.default.temporaryDirectory
      .appendingPathComponent("burned_quad_\(UUID().uuidString).png").path
    defer { try? FileManager.default.removeItem(atPath: outPath) }

    let normBox = NormalizedBoxDto(
      x0: hit.x0 / 1200.0,
      y0: hit.y0 / 1000.0,
      x1: hit.x1 / 1200.0,
      y1: hit.y1 / 1000.0,
      polygonPoints: nil
    )
    try codec.commitImageBurnIn(
      entry: entry,
      masks: [normBox],
      outPath: outPath,
      maxLongEdge: 4096,
      jpegQuality: 90,
      asPng: true
    )

    let burnedData = try Data(contentsOf: URL(fileURLWithPath: outPath))
    let burnedSrc = CGImageSourceCreateWithData(burnedData as CFData, nil)!
    let burnedImg = CGImageSourceCreateImageAtIndex(burnedSrc, 0, nil)!
    verifyRegionIsPureBlack(
      burnedImg,
      rect: CGRect(x: hit.x0, y: hit.y0, width: hit.x1 - hit.x0, height: hit.y1 - hit.y0),
      inset: 2
    )
    registry.disposeSourceHandle(handle)
  }

  func testExifOrientation6RotatedImageAndLongImageMappedRasterSlicing() async throws {
    let registry = IosSourceRegistry()
    let codec = ImageIoCodecAndBurnIn(registry: registry)

    // 1. EXIF-6 (90° CW): raw 400x200 image must probe as upright 200x400.
    let rawImg = renderTextImage(size: CGSize(width: 400, height: 200), items: [("EXIF6", CGPoint(x: 40, y: 60), 36)])
    let exif6Data = encodePng(rawImg, orientation: 6)
    let h1 = try registry.registerData(exif6Data, mimeHint: "image/png")
    let e1 = try registry.sourceEntry(for: h1)
    let hdr1 = try codec.probeImageHeader(entry: e1)
    XCTAssertEqual(hdr1.width, 200)
    XCTAssertEqual(hdr1.height, 400)
    registry.disposeSourceHandle(h1)

    // 2. Long image (height > 4096) lazily creates single anonymous mapped raster backing and burns RGB tile.
    let tallImg = renderTextImage(
      size: CGSize(width: 400, height: 4600),
      items: [("TALL_TILE_TEXT", CGPoint(x: 40, y: 2400), 32)]
    )
    let tallData = encodePng(tallImg)
    let h2 = try registry.registerData(tallData, mimeHint: "image/png")
    let e2 = try registry.sourceEntry(for: h2)
    let hdr2 = try codec.probeImageHeader(entry: e2)
    XCTAssertEqual(hdr2.width, 400)
    XCTAssertEqual(hdr2.height, 4600)

    let tileFrame = try codec.decodeImageFrame(
      entry: e2,
      spec: FrameDecodeSpecDto(pageIndex: 0, maxLongEdge: 2048, cropTop: 2048, cropHeight: 2048)
    )
    XCTAssertEqual(tileFrame.width, 400)
    XCTAssertEqual(tileFrame.height, 2048)
    XCTAssertNotNil(registry.rasterBacking(for: h2))

    let rgb = try codec.renderBurnedTileRgb(
      entry: e2,
      cropTop: 2048,
      cropHeight: 512,
      masks: [NormalizedBoxDto(x0: 0.0, y0: 0.45, x1: 1.0, y1: 0.56, polygonPoints: nil)]
    )
    XCTAssertEqual(rgb.count, 400 * 512 * 3)
    // Top rows inside [0.45..0.56] * 4600 = [2070..2576], so row 100 (global y=2148) must be pure black (0,0,0).
    let sampleOff = (100 * 400 + 200) * 3
    XCTAssertEqual(rgb[sampleOff], 0)
    XCTAssertEqual(rgb[sampleOff + 1], 0)
    XCTAssertEqual(rgb[sampleOff + 2], 0)
    registry.disposeSourceHandle(h2)
  }

  func testRotatedNonZeroCropBoxPdfRenderAndBurnInZeroTextLayer() async throws {
    let registry = IosSourceRegistry()
    let codec = ImageIoCodecAndBurnIn(registry: registry)
    let pdfRenderer = PdfPageRenderer(registry: registry, imageCodec: codec)

    let pdfData = makeRotatedCropBoxPdf(text: "ROTATED_PDF_90")
    let handle = try registry.registerData(pdfData, mimeHint: "application/pdf")
    let entry = try registry.sourceEntry(for: handle)
    let header = try pdfRenderer.probePdfHeader(entry: entry)
    XCTAssertTrue(header.isPdf)
    XCTAssertEqual(header.pageCount, 1)
    // CropBox was 400x300 rotated 90° -> visual size must swap to 300x400.
    XCTAssertEqual(header.width, 300)
    XCTAssertEqual(header.height, 400)

    let fullMask = NormalizedBoxDto(x0: 0.1, y0: 0.1, x1: 0.9, y1: 0.9, polygonPoints: nil)
    let rendered = try pdfRenderer.renderPdfPageJpegWithMasks(
      entry: entry,
      pageIndex: 0,
      masks: [fullMask],
      maxDpi: 150,
      jpegQuality: 85
    )
    XCTAssertEqual(rendered.pageWidthPt, 300.0, accuracy: 0.5)
    XCTAssertEqual(rendered.pageHeightPt, 400.0, accuracy: 0.5)

    // Verify rendered JPEG is pure raster (zero PDF /Font or text operators) and burned region is #000000.
    let jpegData = rendered.jpegBytes.data
    XCTAssertGreaterThan(jpegData.count, 100)
    XCTAssertNil(jpegData.range(of: Data("/Font".utf8)))

    let src = CGImageSourceCreateWithData(jpegData as CFData, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    verifyRegionIsPureBlack(
      img,
      rect: CGRect(
        x: Double(img.width) * 0.2,
        y: Double(img.height) * 0.2,
        width: Double(img.width) * 0.6,
        height: Double(img.height) * 0.6
      ),
      inset: 2
    )
    registry.disposeSourceHandle(handle)
  }
}
