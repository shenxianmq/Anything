import AppKit
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F02_IconTests: XCTestCase {
    private func bundledIconURL() -> URL {
        BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
            .appendingPathComponent("Contents/Resources/Anything.icns")
    }

    func testBundledIconMatchesGeneratedPackagingIcon() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let packagingIcon = repoRoot.appendingPathComponent("Packaging/Anything.icns")
        let appIcon = bundledIconURL()

        let packagingData = try Data(contentsOf: packagingIcon)
        let appData = try Data(contentsOf: appIcon)
        XCTAssertFalse(packagingData.isEmpty)
        XCTAssertEqual(packagingData, appData, "Bundled .icns must be byte-identical to Packaging/Anything.icns")
    }

    func testIcon1024CanvasDimensionsAndColorSpace() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertEqual(report.width, 1024)
        XCTAssertEqual(report.height, 1024)
        XCTAssertTrue(report.hasAlpha, "Icon 1024x1024 canvas must have alpha channel for safe transparent margin")
    }

    func testIconVisiblePlateSafeMargin9To12Percent() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        for (name, inset) in [
            ("left", report.leftInset),
            ("right", report.rightInset),
            ("top", report.topInset),
            ("bottom", report.bottomInset)
        ] {
            XCTAssertGreaterThanOrEqual(inset, 92, "\(name) inset \(inset) < 9% (92px)")
            XCTAssertLessThanOrEqual(inset, 122, "\(name) inset \(inset) > 12% (122px)")
        }
        XCTAssertTrue((780...840).contains(report.visibleWidth), "Visible width \(report.visibleWidth) outside 780...840")
        XCTAssertTrue((780...840).contains(report.visibleHeight), "Visible height \(report.visibleHeight) outside 780...840")
    }

    func testIconsetContainsAllTenRequiredSizes() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertEqual(report.repCount, 10)
        for (fileName, expected) in IconGeometryInspector.requiredIconsetFilenames {
            let actual = report.iconsetFileDimensions[fileName]
            XCTAssertNotNil(actual, "Missing \(fileName) in extracted iconset")
            XCTAssertEqual(actual?.width, expected.0, "Width mismatch for \(fileName)")
            XCTAssertEqual(actual?.height, expected.1, "Height mismatch for \(fileName)")
        }
    }

    func testIconContainsNonTrivialForegroundArtwork() throws {
        let report = try IconGeometryInspector.inspect(icnsURL: bundledIconURL())
        XCTAssertGreaterThanOrEqual(report.distinctCenterColors, 3, "Icon artwork appears blank or solid-color")
    }
}
