import CoreGraphics
import UIKit
import XCTest
@testable import Runner

final class VisionGeometryAndUtf16Tests: XCTestCase {
  func testRecognizeTextCoordinatesAndUtf16CharBoxes() async throws {
    let width = 900
    let height = 900
    let cgImage = renderSyntheticTestImage(width: width, height: height)

    let result = try await Phase0VisionService.shared.detect(cgImage: cgImage, forceFast: false)
    XCTAssertGreaterThanOrEqual(result.tokens.count, 2, "Expected Vision to recognize synthesized text lines")

    var foundTopLeft = false
    var foundBottomRight = false

    for token in result.tokens {
      // Core UTF-16 1:1 charBoxes invariant
      XCTAssertEqual(
        token.charBoxesFlat.count,
        4 * token.text.utf16.count,
        "charBoxesFlat length must equal 4 * text.utf16.count"
      )
      XCTAssertLessThanOrEqual(token.x0, token.x1)
      XCTAssertLessThanOrEqual(token.y0, token.y1)

      let upper = token.text.uppercased()
      if upper.contains("ALPHA") {
        foundTopLeft = true
        XCTAssertLessThan(token.y0, Double(height) * 0.35, "Top-left text must map to upperLeft origin")
        XCTAssertLessThan(token.x0, Double(width) * 0.50)
      }
      if upper.contains("OMEGA") {
        foundBottomRight = true
        XCTAssertGreaterThan(token.y0, Double(height) * 0.60, "Bottom-right text must map to upperLeft origin")
        XCTAssertGreaterThan(token.x1, Double(width) * 0.45)
      }
    }

    XCTAssertTrue(foundTopLeft, "Expected to find top-left ALPHA line")
    XCTAssertTrue(foundBottomRight, "Expected to find bottom-right OMEGA line")
  }

  private func renderSyntheticTestImage(width: Int, height: Int) -> CGImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
    let uiImage = renderer.image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

      let attrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.monospacedSystemFont(ofSize: 42, weight: .bold),
        .foregroundColor: UIColor.black,
      ]
      NSString(string: "ALPHA 12345").draw(at: CGPoint(x: 40, y: 60), withAttributes: attrs)
      NSString(string: "🇺🇸 +1 415-555-0199").draw(at: CGPoint(x: 40, y: 400), withAttributes: attrs)
      NSString(string: "OMEGA 67890").draw(at: CGPoint(x: 460, y: 760), withAttributes: attrs)
    }
    return uiImage.cgImage!
  }
}
