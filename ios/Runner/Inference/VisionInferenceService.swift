import CoreGraphics
import Flutter
import Foundation
import Vision
import os

/// iOS 18+ Apple Vision inference service implementing [VisionInferenceHostApi].
/// - Unstructured 10.0s timeout escape with once-resume guard + process-wide `inFlightHungAccurateCount >= 2` circuit breaker.
/// - Sequential OCR (zh-Hans + en-US, no language correction), Face (top +15%, sides/bottom +5%), and Barcode detection.
/// - Exact UTF-16 1:1 `charBoxesFlat` (length == 4 * text.utf16.count) in top-left frame pixel coordinates.
final class VisionInferenceService: VisionInferenceHostApi, @unchecked Sendable {
  private static let hungAccurateCount = OSAllocatedUnfairLock(initialState: 0)
  private static let perPassTimeoutSeconds: TimeInterval = 10.0
  private static let wholeFrameTimeoutSeconds: TimeInterval = 25.0

  private struct TimeoutGuardState {
    var settled = false
    var timedOut = false
  }

  private let registry: IosSourceRegistry

  init(registry: IosSourceRegistry) {
    self.registry = registry
  }

  static var currentHungAccurateCount: Int {
    return hungAccurateCount.withLock { $0 }
  }

  func detectFrameWithVision(
    frameHandle: Int64,
    forceFast: Bool,
    completion: @escaping (Result<VisionFrameResultDto, Error>) -> Void
  ) {
    // Grab strong CGImage reference under registry lock and immediately unlock.
    guard let cgImage = registry.frameImage(for: frameHandle) else {
      DispatchQueue.main.async {
        completion(.failure(IosBridgeError.make("ERR_MEDIA_CORRUPT", "Invalid frameHandle")))
      }
      return
    }

    Task.detached(priority: .userInitiated) {
      do {
        let dto = try await self.detectOnImage(cgImage, forceFast: forceFast)
        DispatchQueue.main.async {
          completion(.success(dto))
        }
      } catch let err as PigeonError {
        DispatchQueue.main.async {
          completion(.failure(err))
        }
      } catch {
        DispatchQueue.main.async {
          completion(.failure(IosBridgeError.make("ERR_VISION_INFERENCE_FAILED", "Vision inference failed")))
        }
      }
    }
  }

  /// Internal entry point shared by Pigeon bridge and headless Swift XCTest.
  func detectOnImage(_ cgImage: CGImage, forceFast: Bool) async throws -> VisionFrameResultDto {
    let startNs = DispatchTime.now().uptimeNanoseconds
    let frameDeadline = DispatchTime.now() + Self.wholeFrameTimeoutSeconds

    let hungNow = Self.hungAccurateCount.withLock { $0 }
    var useFast = forceFast || (hungNow >= 2)
    var usedFastFallback = useFast

    let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
    let textObservations: [RecognizedTextObservation]

    if useFast {
      textObservations = try await runTextPassWithTimeout(
        cgImage: cgImage,
        level: .fast,
        timeoutSeconds: Self.perPassTimeoutSeconds
      )
    } else {
      do {
        textObservations = try await runTextPassWithTimeout(
          cgImage: cgImage,
          level: .accurate,
          timeoutSeconds: Self.perPassTimeoutSeconds
        )
      } catch {
        // Fallback to .fast once on timeout or Vision error (normal empty [] never throws).
        useFast = true
        usedFastFallback = true
        let remaining = Self.remainingSeconds(until: frameDeadline)
        guard remaining > 0.5 else {
          throw IosBridgeError.make("ERR_VISION_INFERENCE_FAILED", "Vision frame budget exhausted")
        }
        do {
          textObservations = try await runTextPassWithTimeout(
            cgImage: cgImage,
            level: .fast,
            timeoutSeconds: min(Self.perPassTimeoutSeconds, remaining)
          )
        } catch {
          throw IosBridgeError.make("ERR_VISION_INFERENCE_FAILED", "Vision fast fallback failed")
        }
      }
    }

    let tokens = Self.unpackTextTokens(observations: textObservations, imageSize: imageSize)

    // Sequential face detection (top +15%, left/right/bottom +5%, clamped [0, 1]).
    var faceBoxes: [NormalizedBoxDto] = []
    let faceRemaining = Self.remainingSeconds(until: frameDeadline)
    if faceRemaining > 0.5 {
      if let faces = try? await runWithUnstructuredTimeout(
        seconds: min(Self.perPassTimeoutSeconds, faceRemaining),
        trackHungAccurate: false,
        operation: {
          let req = DetectFaceRectanglesRequest()
          return try await req.perform(on: cgImage)
        }
      ) {
        faceBoxes = faces.map { obs in
          let rect = obs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
          let w = max(1.0, Double(imageSize.width))
          let h = max(1.0, Double(imageSize.height))
          let bx0 = Double(rect.minX) / w
          let by0 = Double(rect.minY) / h
          let bx1 = Double(rect.maxX) / w
          let by1 = Double(rect.maxY) / h
          let bw = max(0.0, bx1 - bx0)
          let bh = max(0.0, by1 - by0)
          return NormalizedBoxDto(
            x0: max(0.0, min(1.0, bx0 - 0.05 * bw)),
            y0: max(0.0, min(1.0, by0 - 0.15 * bh)),
            x1: max(0.0, min(1.0, bx1 + 0.05 * bw)),
            y1: max(0.0, min(1.0, by1 + 0.05 * bh)),
            polygonPoints: nil
          )
        }
      }
    }

    // Sequential barcode detection.
    var barcodeBoxes: [NormalizedBoxDto] = []
    let bcRemaining = Self.remainingSeconds(until: frameDeadline)
    if bcRemaining > 0.5 {
      if let barcodes = try? await runWithUnstructuredTimeout(
        seconds: min(Self.perPassTimeoutSeconds, bcRemaining),
        trackHungAccurate: false,
        operation: {
          let req = DetectBarcodesRequest()
          return try await req.perform(on: cgImage)
        }
      ) {
        barcodeBoxes = barcodes.map { obs in
          let rect = obs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
          let w = max(1.0, Double(imageSize.width))
          let h = max(1.0, Double(imageSize.height))
          return NormalizedBoxDto(
            x0: max(0.0, min(1.0, Double(rect.minX) / w)),
            y0: max(0.0, min(1.0, Double(rect.minY) / h)),
            x1: max(0.0, min(1.0, Double(rect.maxX) / w)),
            y1: max(0.0, min(1.0, Double(rect.maxY) / h)),
            polygonPoints: nil
          )
        }
      }
    }

    let elapsedMs = Int64((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
    return VisionFrameResultDto(
      tokens: tokens,
      faceBoxes: faceBoxes,
      barcodeBoxes: barcodeBoxes,
      usedFastFallback: usedFastFallback,
      elapsedMs: elapsedMs
    )
  }

  private func runTextPassWithTimeout(
    cgImage: CGImage,
    level: RecognizeTextRequest.RecognitionLevel,
    timeoutSeconds: TimeInterval
  ) async throws -> [RecognizedTextObservation] {
    return try await runWithUnstructuredTimeout(
      seconds: timeoutSeconds,
      trackHungAccurate: level == .accurate
    ) {
      var req = RecognizeTextRequest()
      req.recognitionLevel = level
      req.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
      req.automaticallyDetectsLanguage = true
      req.usesLanguageCorrection = false
      return try await req.perform(on: cgImage)
    }
  }

  /// Unstructured timeout race with OSAllocatedUnfairLock once-resume guard and DispatchSourceTimer.
  private func runWithUnstructuredTimeout<T: Sendable>(
    seconds: TimeInterval,
    trackHungAccurate: Bool,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    return try await withCheckedThrowingContinuation { continuation in
      let guardLock = OSAllocatedUnfairLock(initialState: TimeoutGuardState())
      let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))

      timer.schedule(deadline: .now() + seconds)
      timer.setEventHandler {
        let shouldResume = guardLock.withLock { st -> Bool in
          if st.settled { return false }
          st.settled = true
          st.timedOut = true
          return true
        }
        timer.cancel()
        if shouldResume {
          if trackHungAccurate {
            Self.hungAccurateCount.withLock { $0 += 1 }
          }
          continuation.resume(
            throwing: IosBridgeError.make("ERR_VISION_INFERENCE_FAILED", "Vision pass timed out")
          )
        }
      }
      timer.resume()

      Task.detached(priority: .userInitiated) {
        let result: Result<T, Error>
        do {
          result = .success(try await operation())
        } catch {
          result = .failure(error)
        }

        let outcome = guardLock.withLock { st -> (shouldResume: Bool, wasTimedOut: Bool) in
          if st.settled {
            return (false, st.timedOut)
          }
          st.settled = true
          return (true, false)
        }
        timer.cancel()

        if outcome.shouldResume {
          continuation.resume(with: result)
        } else if outcome.wasTimedOut && trackHungAccurate {
          Self.hungAccurateCount.withLock { $0 = max(0, $0 - 1) }
        }
      }
    }
  }

  private static func remainingSeconds(until deadline: DispatchTime) -> TimeInterval {
    let now = DispatchTime.now().uptimeNanoseconds
    let target = deadline.uptimeNanoseconds
    if target <= now { return 0 }
    return Double(target - now) / 1_000_000_000.0
  }

  // MARK: - Geometry & UTF-16 charBoxesFlat Unpacking

  static func unpackTextTokens(
    observations: [RecognizedTextObservation],
    imageSize: CGSize
  ) -> [VisionTextTokenDto] {
    var tokens: [VisionTextTokenDto] = []
    tokens.reserveCapacity(observations.count)

    for obs in observations {
      guard let candidate = obs.topCandidates(1).first else { continue }
      let text = candidate.string
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }

      let lineRect = obs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
      let flat = buildUtf16CharBoxesFlat(
        candidate: candidate,
        text: text,
        lineRect: lineRect,
        imageSize: imageSize
      )

      let flatData = flat.withUnsafeBufferPointer { buf in
        Data(buffer: buf)
      }
      tokens.append(
        VisionTextTokenDto(
          text: text,
          confidence: Double(candidate.confidence),
          x0: Double(lineRect.minX),
          y0: Double(lineRect.minY),
          x1: Double(lineRect.maxX),
          y1: Double(lineRect.maxY),
          charBoxesFlat: FlutterStandardTypedData(float64: flatData)
        )
      )
    }

    return tokens
  }

  /// Guarantees `result.count == 4 * text.utf16.count` by mapping each extended grapheme cluster
  /// via `candidate.boundingBox(for:)` (unwrapping `RectangleObservation.boundingBox`),
  /// subdividing horizontally across its UTF-16 code units, and linearly interpolating nil/zero-width clusters.
  static func buildUtf16CharBoxesFlat(
    candidate: RecognizedText,
    text: String,
    lineRect: CGRect,
    imageSize: CGSize
  ) -> [Double] {
    let totalUtf16 = text.utf16.count
    guard totalUtf16 > 0 else { return [] }

    struct ClusterSpan {
      let utf16Count: Int
      var rect: CGRect?
    }

    var clusters: [ClusterSpan] = []
    var idx = text.startIndex
    while idx < text.endIndex {
      let next = text.index(after: idx)
      let range = idx..<next
      let u16Count = text[range].utf16.count
      var box: CGRect? = nil
      if let rectObs = try? candidate.boundingBox(for: range) {
        let px = rectObs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
        if px.width > 0.01 && px.height > 0.01 {
          box = px
        }
      }
      clusters.append(ClusterSpan(utf16Count: u16Count, rect: box))
      idx = next
    }

    // Fill nil clusters by linear interpolation between neighboring known clusters (or lineRect bounds).
    var i = 0
    while i < clusters.count {
      if clusters[i].rect != nil {
        i += 1
        continue
      }
      let gapStart = i
      while i < clusters.count && clusters[i].rect == nil {
        i += 1
      }
      let gapEnd = i // exclusive
      let leftX = (gapStart > 0 ? clusters[gapStart - 1].rect!.maxX : lineRect.minX)
      let rightX = (gapEnd < clusters.count ? clusters[gapEnd].rect!.minX : lineRect.maxX)
      let spanW = max(1.0, rightX - leftX)
      let gapUtf16 = max(1, (gapStart..<gapEnd).reduce(0) { $0 + clusters[$1].utf16Count })
      var cursorX = leftX
      for k in gapStart..<gapEnd {
        let w = spanW * CGFloat(clusters[k].utf16Count) / CGFloat(gapUtf16)
        clusters[k].rect = CGRect(x: cursorX, y: lineRect.minY, width: w, height: lineRect.height)
        cursorX += w
      }
    }

    var flat: [Double] = []
    flat.reserveCapacity(totalUtf16 * 4)
    for c in clusters {
      let r = c.rect ?? lineRect
      let count = max(1, c.utf16Count)
      let unitW = r.width / CGFloat(count)
      for u in 0..<count {
        let ux0 = r.minX + unitW * CGFloat(u)
        let ux1 = r.minX + unitW * CGFloat(u + 1)
        flat.append(Double(ux0))
        flat.append(Double(r.minY))
        flat.append(Double(ux1))
        flat.append(Double(r.maxY))
      }
    }
    return flat
  }
}
