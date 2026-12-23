import XCTest
import CoreGraphics
@testable import ShadyCore

final class SkinPreviewLayoutTests: XCTestCase {
    func testReferenceCanvasAndLibraryStart() {
        XCTAssertEqual(SkinPreviewLayout.performanceFraction, 628.0/1080.0, accuracy: 0.00001)
        XCTAssertEqual(SkinPreviewLayout.nominalWidth / SkinPreviewLayout.nominalHeight, 5.0/3.0, accuracy: 0.00001)
    }

    func testPortraitImageUsesOneContinuousCenteredAspectFill() throws {
        let placement = try XCTUnwrap(SkinPreviewLayout.aspectFill(sourceWidth: 800, sourceHeight: 1600, width: 1800, height: 1080))
        XCTAssertEqual(placement.width, 1800, accuracy: 0.00001)
        XCTAssertEqual(placement.height, 3600, accuracy: 0.00001)
        XCTAssertEqual(placement.midX, 900, accuracy: 0.00001)
        XCTAssertEqual(placement.midY, 540, accuracy: 0.00001)
        XCTAssertTrue(placement.contains(CGPoint(x: 900, y: CGFloat(SkinPreviewLayout.libraryTop))))
    }

    func testLandscapeImageUsesOneCenteredCropAcrossRegions() throws {
        let placement = try XCTUnwrap(SkinPreviewLayout.aspectFill(sourceWidth: 3200, sourceHeight: 800, width: 1800, height: 1080))
        XCTAssertEqual(placement.width, 4320, accuracy: 0.00001)
        XCTAssertEqual(placement.height, 1080, accuracy: 0.00001)
        XCTAssertEqual(placement.midX, 900, accuracy: 0.00001)
        XCTAssertEqual(placement.midY, 540, accuracy: 0.00001)
    }

    func testRejectsInvalidGeometry() {
        XCTAssertNil(SkinPreviewLayout.aspectFill(sourceWidth: 0, sourceHeight: 100, width: 1800, height: 1080))
        XCTAssertNil(SkinPreviewLayout.aspectFill(sourceWidth: .infinity, sourceHeight: 100, width: 1800, height: 1080))
    }
}
