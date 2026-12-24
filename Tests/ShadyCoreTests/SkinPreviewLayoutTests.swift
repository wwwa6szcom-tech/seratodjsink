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
    func testPlatterAspectFillAndZoom() throws {
        let baseline = try XCTUnwrap(SkinPreviewLayout.platterPlacement(
            sourceWidth: 600, sourceHeight: 1200, diameter: 200, zoom: 1,
            horizontal: 0, vertical: 0))
        XCTAssertEqual(baseline.width, 200, accuracy: 0.00001)
        XCTAssertEqual(baseline.height, 400, accuracy: 0.00001)
        XCTAssertEqual(baseline.midX, 100, accuracy: 0.00001)
        XCTAssertEqual(baseline.midY, 100, accuracy: 0.00001)
        let scaled = try XCTUnwrap(SkinPreviewLayout.platterPlacement(
            sourceWidth: 600, sourceHeight: 1200, diameter: 200, zoom: 0.5,
            horizontal: 0, vertical: 0))
        XCTAssertEqual(scaled.width, 100, accuracy: 0.00001)
        XCTAssertEqual(scaled.height, 200, accuracy: 0.00001)
    }

    func testPlatterNormalizedPanMatchesExportScale() throws {
        let preview = try XCTUnwrap(SkinPreviewLayout.platterPlacement(
            sourceWidth: 800, sourceHeight: 800, diameter: 170, zoom: 2,
            horizontal: 0.4, vertical: -0.6))
        let output = try XCTUnwrap(SkinPreviewLayout.platterPlacement(
            sourceWidth: 800, sourceHeight: 800, diameter: 800, zoom: 2,
            horizontal: 0.4, vertical: -0.6))
        XCTAssertEqual(preview.midX / 170, output.midX / 800, accuracy: 0.00001)
        XCTAssertEqual(preview.midY / 170, output.midY / 800, accuracy: 0.00001)
        XCTAssertEqual(preview.width / 170, output.width / 800, accuracy: 0.00001)
        XCTAssertEqual(preview.midX / 170, 0.7, accuracy: 0.00001)
        XCTAssertEqual(preview.midY / 170, 0.2, accuracy: 0.00001)
    }

    func testRejectsInvalidPlatterTransform() {
        XCTAssertNil(SkinPreviewLayout.platterPlacement(sourceWidth: 800, sourceHeight: 800,
            diameter: 170, zoom: .infinity, horizontal: 0, vertical: 0))
        XCTAssertNil(SkinPreviewLayout.platterPlacement(sourceWidth: 800, sourceHeight: 800,
            diameter: 170, zoom: 1, horizontal: 2, vertical: 0))
    }
}
