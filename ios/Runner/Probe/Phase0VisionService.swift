import CoreGraphics
import Foundation
import Vision
import os

struct Phase0TextToken {
  let text: String
  let confidence: Double
  let x0: Double
  let y0: Double
  let x1: Double
  let y1: Double
  let charBoxesFlat: [Double]
}

struct Phase0VisionResult {
  let tokens: [Phase0TextToken]
  let faceCount: Int
  let barcodeCount: Int
  let usedFastFallback: Bool
  let elapsedMs: Int
}

enum Phase0VisionError: Error {
  case timeout
  case failed(String)
}

final class Phase0VisionService {
  static let shared = Phase0VisionService()

  private let hungAccurateLock = OSAllocatedUnfairLock(initialState: 0)
  private let sliceTimeoutSec: Double = 10.0

  var inFlightHungAccurateCount: Int {
    hungAccurateLock.withLock { $0 }
  }

  func detect(cgImage: CGImage, forceFast: Bool = false) async throws -> Phase0VisionResult {
    let start = DispatchTime.now().uptimeNanoseconds
    let mustFast = forceFast || (inFlightHungAccurateCount >= 2)
    var usedFast = mustFast

    let observations: [RecognizedTextObservation]
    if mustFast {
      observations = try await runTextWithTimeout(cgImage: cgImage, useFast: true)
    } else {
      do {
        observations = try await runTextWithTimeout(cgImage: cgImage, useFast: false)
      } catch {
        usedFast = true
        observations = try await runTextWithTimeout(cgImage: cgImage, useFast: true)
      }
    }

    let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
    let tokens = buildTokens(from: observations, imageSize: imageSize)

    var faceCount = 0
    var barcodeCount = 0
    do {
      let faces = try await DetectFaceRectanglesRequest().perform(on: cgImage)
      faceCount = faces.count
    } catch {
      faceCount = 0
    }
    do {
      let barcodes = try await DetectBarcodesRequest().perform(on: cgImage)
      barcodeCount = barcodes.count
    } catch {
      barcodeCount = 0
    }

    let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    return Phase0VisionResult(
      tokens: tokens,
      faceCount: faceCount,
      barcodeCount: barcodeCount,
      usedFastFallback: usedFast,
      elapsedMs: elapsedMs
    )
  }

  private func runTextWithTimeout(
    cgImage: CGImage,
    useFast: Bool
  ) async throws -> [RecognizedTextObservation] {
    try await withCheckedThrowingContinuation { continuation in
      let resumedLock = OSAllocatedUnfairLock(initialState: false)
      let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
      let timedOutLock = OSAllocatedUnfairLock(initialState: false)

      let finishOnce: (Result<[RecognizedTextObservation], Error>) -> Void = { result in
        let shouldResume = resumedLock.withLock { done -> Bool in
          if done { return false }
          done = true
          return true
        }
        guard shouldResume else { return }
        timer.cancel()
        continuation.resume(with: result)
      }

      timer.schedule(deadline: .now() + sliceTimeoutSec)
      timer.setEventHandler { [weak self] in
        if !useFast {
          timedOutLock.withLock { $0 = true }
          self?.hungAccurateLock.withLock { $0 += 1 }
        }
        finishOnce(.failure(Phase0VisionError.timeout))
      }
      timer.resume()

      Task.detached(priority: .userInitiated) { [weak self] in
        defer {
          if !useFast {
            let wasTimedOut = timedOutLock.withLock { $0 }
            if wasTimedOut {
              self?.hungAccurateLock.withLock { $0 = max(0, $0 - 1) }
            }
          }
        }
        do {
          var request = RecognizeTextRequest()
          request.recognitionLanguages = [
            Locale.Language(identifier: "zh-Hans"),
            Locale.Language(identifier: "en-US"),
          ]
          request.automaticallyDetectsLanguage = true
          request.usesLanguageCorrection = false
          request.recognitionLevel = useFast ? .fast : .accurate
          let obs = try await request.perform(on: cgImage)
          finishOnce(.success(obs))
        } catch {
          finishOnce(.failure(Phase0VisionError.failed(String(describing: type(of: error)))))
        }
      }
    }
  }

  func buildTokens(
    from observations: [RecognizedTextObservation],
    imageSize: CGSize
  ) -> [Phase0TextToken] {
    var result: [Phase0TextToken] = []
    result.reserveCapacity(observations.count)

    for obs in observations {
      guard let candidate = obs.topCandidates(1).first else { continue }
      let text = candidate.string
      guard !text.isEmpty else { continue }

      let lineRect = obs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
      let charBoxesFlat = buildUtf16CharBoxes(
        candidate: candidate,
        text: text,
        lineRect: lineRect,
        imageSize: imageSize
      )

      result.append(
        Phase0TextToken(
          text: text,
          confidence: Double(candidate.confidence),
          x0: Double(lineRect.minX),
          y0: Double(lineRect.minY),
          x1: Double(lineRect.maxX),
          y1: Double(lineRect.maxY),
          charBoxesFlat: charBoxesFlat
        )
      )
    }
    return result
  }

  private func buildUtf16CharBoxes(
    candidate: RecognizedText,
    text: String,
    lineRect: CGRect,
    imageSize: CGSize
  ) -> [Double] {
    let totalUtf16 = text.utf16.count
    guard totalUtf16 > 0 else { return [] }

    struct ClusterSpan {
      let utf16Count: Int
      let rect: CGRect?
    }

    var spans: [ClusterSpan] = []
    var idx = text.startIndex
    while idx < text.endIndex {
      let next = text.index(after: idx)
      let range = idx..<next
      let utf16Len = text[range].utf16.count
      var resolved: CGRect? = nil
      if let rectObs = candidate.boundingBox(for: range) {
        let pxRect = rectObs.boundingBox.toImageCoordinates(imageSize, origin: .upperLeft)
        if pxRect.width > 0.5 && pxRect.height > 0.5 {
          resolved = pxRect
        }
      }
      spans.append(ClusterSpan(utf16Count: utf16Len, rect: resolved))
      idx = next
    }

    // Fill nil clusters by interpolating between neighboring valid boxes or lineRect.
    var resolvedRects: [CGRect] = Array(repeating: lineRect, count: spans.count)
    for i in 0..<spans.count {
      if let r = spans[i].rect {
        resolvedRects[i] = r
      } else {
        let prevX1 = (0..<i).reversed().compactMap { spans[$0].rect?.maxX }.first ?? lineRect.minX
        let nextX0 = ((i + 1)..<spans.count).compactMap { spans[$0].rect?.minX }.first ?? lineRect.maxX
        let x0 = min(prevX1, nextX0)
        let x1 = max(prevX1, nextX0)
        resolvedRects[i] = CGRect(
          x: x0,
          y: lineRect.minY,
          width: max(1.0, x1 - x0),
          height: max(1.0, lineRect.height)
        )
      }
    }

    var flat: [Double] = []
    flat.reserveCapacity(totalUtf16 * 4)
    for (i, span) in spans.enumerated() {
      let r = resolvedRects[i]
      let count = max(1, span.utf16Count)
      let sliceW = r.width / CGFloat(count)
      for k in 0..<count {
        let sx0 = r.minX + sliceW * CGFloat(k)
        let sx1 = (k == count - 1) ? r.maxX : (sx0 + sliceW)
        flat.append(Double(sx0))
        flat.append(Double(r.minY))
        flat.append(Double(sx1))
        flat.append(Double(r.maxY))
      }
    }
    return flat
  }
}
