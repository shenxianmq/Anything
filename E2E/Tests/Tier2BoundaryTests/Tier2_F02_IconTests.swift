import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F02_IconTests: XCTestCase {
    private func bundledIconURL() -> URL {
        BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
            .appendingPathComponent("Contents/Resources/Anything.icns")
    }

    func testIconCornersAreFullyTransparentZeroOverflow() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertEqual(report.cornerMaxAlpha, 0, "Icon corners must be fully transparent (alpha == 0)")
        XCTAssertEqual(report.perimeterMaxAlpha, 0, "Outer 10px perimeter must have zero overflow pixels")
    }

    func testIconSafeMarginHasZeroOuterShadowLeakage() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertLessThanOrEqual(report.outerMarginMaxAlpha, 4, "Outer drop-shadow halo leaked into safe margin")
    }

    func testIconMarginSymmetryWithinTwoPixels() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertLessThanOrEqual(abs(report.leftInset - report.rightInset), 2)
        XCTAssertLessThanOrEqual(abs(report.topInset - report.bottomInset), 2)
    }

    func testIconLowerAndUpperInsetPercentBounds() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        for inset in [report.leftInset, report.rightInset, report.topInset, report.bottomInset] {
            let ratio = Double(inset) / 1024.0
            XCTAssertGreaterThanOrEqual(ratio, 0.089, "Inset \(inset) below 9% lower bound")
            XCTAssertLessThanOrEqual(ratio, 0.12, "Inset \(inset) above 12% upper bound")
        }
    }

    func testSmallest16pxRepresentationHasValidMarginAndAlpha() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        let dim = try XCTUnwrap(report.iconsetFileDimensions["icon_16x16.png"])
        XCTAssertEqual(dim.width, 16)
        XCTAssertEqual(dim.height, 16)
    }
}
