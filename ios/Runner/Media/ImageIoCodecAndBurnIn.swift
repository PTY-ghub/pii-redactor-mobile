import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Synchronous ImageIO / CoreGraphics decoder, long-image band rasterizer,
/// proxy RGB extractor, and zero-metadata pixel burn-in encoder.
/// All synchronous CoreGraphics/ImageIO calls are wrapped in `autoreleasepool {}`.
final class ImageIoCodecAndBurnIn {
  private let registry: IosSourceRegistry

  init(registry: IosSourceRegistry) {
    self.registry = registry
  }

  // MARK: - Header Probe

  func probeImageHeader(entry: SourceEntry) throws -> MediaHeaderDto {
    return try autoreleasepool {
      guard let provider = CGDataProvider(data: entry.payload.data as CFData),
            let source = CGImageSourceCreateWithDataProvider(provider, nil) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid image data")
      }

      let frameCount = CGImageSourceGetCount(source)
      if frameCount <= 0 {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Image has zero frames")
      }
      let isAnimated = frameCount > 1

      guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Missing image properties")
      }

      var rawW = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
      var rawH = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
      let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
      // EXIF orientations 5, 6, 7, 8 swap width and height after upright transform.
      if orientation >= 5 && orientation <= 8 {
        swap(&rawW, &rawH)
      }

      let exifDict = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
      let tiffDict = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
      let hasCameraExif = (exifDict?[kCGImagePropertyExifLensModel] != nil)
        || (exifDict?[kCGImagePropertyExifDateTimeOriginal] != nil)
        || (tiffDict?[kCGImagePropertyTIFFMake] != nil)

      var errorCode: String? = nil
      if isAnimated {
        errorCode = "ERR_ANIMATED_UNSUPPORTED"
      } else if rawW <= 0 || rawH <= 0 {
        errorCode = "ERR_MEDIA_CORRUPT"
      } else if Int64(rawW) * Int64(rawH) > Int64(IosSourceRegistry.maxImagePixels)
        || max(rawW, rawH) > IosSourceRegistry.maxLongEdgePx {
        errorCode = "ERR_IMAGE_TOO_LARGE"
      }

      let header = MediaHeaderDto(
        sourceHandle: entry.handle,
        mimeType: entry.mimeType,
        fileBytes: Int64(entry.payload.byteCount),
        width: Int64(rawW),
        height: Int64(rawH),
        pageCount: 1,
        isPdf: false,
        isAnimated: isAnimated,
        hasCameraExif: hasCameraExif,
        errorCode: errorCode
      )
      registry.setHeader(header, for: entry.handle)
      return header
    }
  }

  // MARK: - Inference & Preview Decode

  func decodeImageFrame(entry: SourceEntry, spec: FrameDecodeSpecDto) throws -> CGImage {
    let header = try entry.header ?? probeImageHeader(entry: entry)
    let fullH = Int(header.height)
    let cropTop = Int(spec.cropTop)
    let cropHeight = Int(spec.cropHeight)
    let maxLongEdge = max(32, Int(spec.maxLongEdge))

    // Fast path: full-frame thumbnail request (including 1600px longProxy after long-image tiling).
    if cropTop < 0 && maxLongEdge <= 2240 {
      return try decodeThumbnail(data: entry.payload.data, maxLongEdge: maxLongEdge)
    }

    // Long-image or cropped-tile path: lazily build single anonymous mapped RGBA8888 upright raster.
    if cropTop >= 0 || fullH > 4096 {
      let backing = try ensureLongRasterBacking(entry: entry, header: header)
      let safeTop = max(0, min(backing.height - 1, cropTop >= 0 ? cropTop : 0))
      let safeH = max(1, min(backing.height - safeTop, cropHeight > 0 ? cropHeight : backing.height - safeTop))
      return try sliceFromRasterBacking(backing: backing, cropTop: safeTop, cropHeight: safeH, maxLongEdge: maxLongEdge)
    }

    return try decodeThumbnail(data: entry.payload.data, maxLongEdge: maxLongEdge)
  }

  func decodeImagePreviewJpeg(entry: SourceEntry, spec: FrameDecodeSpecDto) throws -> Data {
    return try autoreleasepool {
      let cgImage = try decodeImageFrame(entry: entry, spec: spec)
      return try encodeJpegZeroMetadata(cgImage: cgImage, quality: 0.85)
    }
  }

  // MARK: - Proxy RGB Extraction

  func extractProxyRgb(from image: CGImage, maxWidth: Int) -> ProxyRgbDto? {
    return autoreleasepool {
      let srcW = image.width
      let srcH = image.height
      guard srcW > 0, srcH > 0 else { return nil }

      let targetW = min(max(32, maxWidth), srcW)
      let scale = Double(targetW) / Double(srcW)
      let targetH = max(32, min(2400, Int((Double(srcH) * scale).rounded())))

      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bytesPerRow = targetW * 4
      var rgba = [UInt8](repeating: 0, count: bytesPerRow * targetH)
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      guard let ctx = CGContext(
        data: &rgba,
        width: targetW,
        height: targetH,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        return nil
      }
      ctx.interpolationQuality = .low
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

      var rgb = Data(count: targetW * targetH * 3)
      rgb.withUnsafeMutableBytes { dstRaw in
        let dst = dstRaw.bindMemory(to: UInt8.self)
        var j = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
          dst[j] = rgba[i]
          dst[j + 1] = rgba[i + 1]
          dst[j + 2] = rgba[i + 2]
          j += 3
        }
      }

      return ProxyRgbDto(
        width: Int64(targetW),
        height: Int64(targetH),
        rgbBytes: FlutterStandardTypedData(bytes: rgb)
      )
    }
  }

  // MARK: - Burn-In (Standard Image & Tall Image Tile)

  func commitImageBurnIn(
    entry: SourceEntry,
    masks: [NormalizedBoxDto],
    outPath: String,
    maxLongEdge: Int,
    jpegQuality: Int,
    asPng: Bool
  ) throws {
    try autoreleasepool {
      let cgImage = try decodeThumbnail(data: entry.payload.data, maxLongEdge: max(64, maxLongEdge))
      let w = cgImage.width
      let h = cgImage.height
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
      guard let ctx = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to create burn-in context")
      }
      ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
      Self.drawNormalizedMasks(masks, in: ctx, fullWidth: CGFloat(w), fullHeight: CGFloat(h), cropTop: 0, cropHeight: CGFloat(h))

      guard let burned = ctx.makeImage() else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to snapshot burned image")
      }
      let outData = asPng
        ? try encodePngZeroMetadata(cgImage: burned)
        : try encodeJpegZeroMetadata(cgImage: burned, quality: Double(jpegQuality) / 100.0)

      let targetURL = URL(fileURLWithPath: outPath)
      let tmpURL = URL(fileURLWithPath: outPath + ".tmp")
      try FileManager.default.createDirectory(
        at: targetURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try outData.write(to: tmpURL, options: .atomic)
      if FileManager.default.fileExists(atPath: targetURL.path) {
        try FileManager.default.removeItem(at: targetURL)
      }
      try FileManager.default.moveItem(at: tmpURL, to: targetURL)
    }
  }

  func renderBurnedTileRgb(
    entry: SourceEntry,
    cropTop: Int,
    cropHeight: Int,
    masks: [NormalizedBoxDto]
  ) throws -> Data {
    return try autoreleasepool {
      let header = try entry.header ?? probeImageHeader(entry: entry)
      let backing = try ensureLongRasterBacking(entry: entry, header: header)
      let safeTop = max(0, min(backing.height - 1, cropTop))
      let safeH = max(1, min(backing.height - safeTop, cropHeight))
      let w = backing.width

      let tileImage = try sliceFromRasterBacking(
        backing: backing,
        cropTop: safeTop,
        cropHeight: safeH,
        maxLongEdge: max(w, safeH)
      )

      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bytesPerRow = w * 4
      var rgba = [UInt8](repeating: 0, count: bytesPerRow * safeH)
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
      guard let ctx = CGContext(
        data: &rgba,
        width: w,
        height: safeH,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to create tile burn-in context")
      }

      ctx.draw(tileImage, in: CGRect(x: 0, y: 0, width: w, height: safeH))
      Self.drawNormalizedMasks(
        masks,
        in: ctx,
        fullWidth: CGFloat(w),
        fullHeight: CGFloat(backing.height),
        cropTop: CGFloat(safeTop),
        cropHeight: CGFloat(safeH)
      )

      var rgb = Data(count: w * safeH * 3)
      rgb.withUnsafeMutableBytes { dstRaw in
        let dst = dstRaw.bindMemory(to: UInt8.self)
        var j = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
          dst[j] = rgba[i]
          dst[j + 1] = rgba[i + 1]
          dst[j + 2] = rgba[i + 2]
          j += 3
        }
      }
      return rgb
    }
  }

  // MARK: - Shared Mask Drawing (Top-Left Normalized -> CGContext Bottom-Left)

  static func drawNormalizedMasks(
    _ masks: [NormalizedBoxDto],
    in ctx: CGContext,
    fullWidth: CGFloat,
    fullHeight: CGFloat,
    cropTop: CGFloat,
    cropHeight: CGFloat
  ) {
    ctx.saveGState()
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    for m in masks {
      if let polyData = m.polygonPoints, polyData.data.count >= 8 * MemoryLayout<Double>.size {
        let pts: [Double] = polyData.data.withUnsafeBytes { raw in
          let buf = raw.bindMemory(to: Double.self)
          return Array(buf.prefix(8))
        }
        ctx.beginPath()
        for idx in 0..<4 {
          let px = CGFloat(pts[idx * 2]) * fullWidth
          let pyTop = CGFloat(pts[idx * 2 + 1]) * fullHeight - cropTop
          let pyCG = cropHeight - pyTop
          if idx == 0 {
            ctx.move(to: CGPoint(x: px, y: pyCG))
          } else {
            ctx.addLine(to: CGPoint(x: px, y: pyCG))
          }
        }
        ctx.closePath()
        ctx.fillPath()
      } else {
        let x0 = CGFloat(m.x0) * fullWidth
        let x1 = CGFloat(m.x1) * fullWidth
        let y0Top = CGFloat(m.y0) * fullHeight
        let y1Top = CGFloat(m.y1) * fullHeight
        if y1Top <= cropTop || y0Top >= cropTop + cropHeight { continue }
        let localY0 = max(0, y0Top - cropTop)
        let localY1 = min(cropHeight, y1Top - cropTop)
        let rect = CGRect(
          x: x0,
          y: cropHeight - localY1,
          width: max(0, x1 - x0),
          height: max(0, localY1 - localY0)
        )
        ctx.fill(rect)
      }
    }
    ctx.restoreGState()
  }

  // MARK: - Long-Image Banded Upright Rasterization (Zero Full-Image CGBitmapContext)

  private func ensureLongRasterBacking(entry: SourceEntry, header: MediaHeaderDto) throws -> MappedRasterBacking {
    if let existing = registry.rasterBacking(for: entry.handle) {
      return existing
    }

    let backing = try autoreleasepool { () throws -> MappedRasterBacking in
      guard let provider = CGDataProvider(data: entry.payload.data as CFData),
            let source = CGImageSourceCreateWithDataProvider(provider, nil) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid image source")
      }

      let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
      let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1

      // Decode upright CGImage once (ImageIO handles orientation transform when using thumbnail at full max edge,
      // or direct decode when orientation == 1).
      let fullCG: CGImage
      if orientation == 1 {
        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: false]
        guard let img = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else {
          throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to decode full image")
        }
        fullCG = img
      } else {
        let maxSide = max(Int(header.width), Int(header.height))
        let opts: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: maxSide,
          kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
          throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to decode oriented image")
        }
        fullCG = img
      }

      let w = fullCG.width
      let h = fullCG.height
      let bytesPerRow = w * 4
      let bandMaxH = 2048
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)

      // Reusable small band buffer (~10 MB for 1290x2048 RGBA) — NEVER allocate full-image CGBitmapContext!
      var bandBuffer = Data(count: bytesPerRow * min(bandMaxH, h))

      let blob = try AnonymousMappedBlob { writeHandle in
        var totalWritten = 0
        var top = 0
        while top < h {
          let curH = min(bandMaxH, h - top)
          let bandBytes = bytesPerRow * curH
          try autoreleasepool {
            guard let cropped = fullCG.cropping(to: CGRect(x: 0, y: top, width: w, height: curH)) else {
              throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to crop raster band")
            }
            try bandBuffer.withUnsafeMutableBytes { rawPtr in
              guard let base = rawPtr.baseAddress,
                    let ctx = CGContext(
                      data: base,
                      width: w,
                      height: curH,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                    ) else {
                throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to create band context")
              }
              ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: curH))
            }
            let slice = bandBuffer.prefix(bandBytes)
            try writeHandle.write(contentsOf: slice)
            totalWritten += bandBytes
          }
          top += curH
        }
        return totalWritten
      }

      return MappedRasterBacking(width: w, height: h, bytesPerRow: bytesPerRow, blob: blob)
    }

    registry.setRasterBacking(backing, for: entry.handle)
    return backing
  }

  private func sliceFromRasterBacking(
    backing: MappedRasterBacking,
    cropTop: Int,
    cropHeight: Int,
    maxLongEdge: Int
  ) throws -> CGImage {
    return try autoreleasepool {
      let startOffset = cropTop * backing.bytesPerRow
      let byteLen = cropHeight * backing.bytesPerRow
      guard startOffset >= 0, startOffset + byteLen <= backing.blob.mappedData.count else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Raster slice out of bounds")
      }

      // Zero-copy slice over the anonymous mapped Data.
      let sliceData = backing.blob.mappedData.subdata(in: startOffset..<(startOffset + byteLen))
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
      guard let provider = CGDataProvider(data: sliceData as CFData),
            let tileImg = CGImage(
              width: backing.width,
              height: cropHeight,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: backing.bytesPerRow,
              space: colorSpace,
              bitmapInfo: bitmapInfo,
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
            ) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to build CGImage from mapped raster")
      }

      let curMax = max(backing.width, cropHeight)
      if curMax <= maxLongEdge {
        return tileImg
      }

      let scale = Double(maxLongEdge) / Double(curMax)
      let dstW = max(1, Int((Double(backing.width) * scale).rounded()))
      let dstH = max(1, Int((Double(cropHeight) * scale).rounded()))
      guard let ctx = CGContext(
        data: nil,
        width: dstW,
        height: dstH,
        bitsPerComponent: 8,
        bytesPerRow: dstW * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
      ) else {
        return tileImg
      }
      ctx.interpolationQuality = .high
      ctx.draw(tileImg, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
      return ctx.makeImage() ?? tileImg
    }
  }

  // MARK: - Low-Level ImageIO Helpers

  private func decodeThumbnail(data: Data, maxLongEdge: Int) throws -> CGImage {
    return try autoreleasepool {
      guard let provider = CGDataProvider(data: data as CFData),
            let source = CGImageSourceCreateWithDataProvider(provider, nil) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid image data")
      }
      let opts: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      guard let img = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
        throw IosBridgeError.make("ERR_MEDIA_CORRUPT", "Failed to decode thumbnail")
      }
      return img
    }
  }

  func encodePngZeroMetadata(cgImage: CGImage) throws -> Data {
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
      throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to create PNG destination")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
      throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to finalize PNG")
    }
    return out as Data
  }

  func encodeJpegZeroMetadata(cgImage: CGImage, quality: Double) throws -> Data {
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
      throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to create JPEG destination")
    }
    let opts: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: max(0.1, min(1.0, quality)),
    ]
    CGImageDestinationAddImage(dest, cgImage, opts as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
      throw IosBridgeError.make("ERR_EXPORT_WRITE_FAILED", "Failed to finalize JPEG")
    }
    return out as Data
  }
}
