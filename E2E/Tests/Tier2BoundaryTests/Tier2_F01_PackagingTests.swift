import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F01_PackagingTests: XCTestCase {
    func testAppBundleIsAtRepoRootNotOnlyDist() {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let rootApp = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootApp.path, isDirectory: &isDir) && isDir.boolValue)
    }

    func testInfoPlistLSUIElementIsBooleanTrue() throws {
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
        let plist = try BundleProcessRunner.loadInfoPlist(appURL: appURL)
        let rawValue = plist["LSUIElement"]
        XCTAssertTrue(rawValue is Bool, "LSUIElement must be a CFBoolean")
        XCTAssertEqual(rawValue as? Bool, true)
    }

    func testPkgInfoExact8ByteSignature() throws {
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
        let data = try Data(contentsOf: appURL.appendingPathComponent("Contents/PkgInfo"))
        XCTAssertEqual(data.count, 8)
        XCTAssertEqual(String(data: data, encoding: .utf8), "APPL????")
    }

    func testInfoPlistContainsNoBloatUsageDescriptions() throws {
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
        let plist = try BundleProcessRunner.loadInfoPlist(appURL: appURL)
        let bannedKeys = [
            "NSCameraUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSLocationUsageDescription",
            "NSContactsUsageDescription",
            "NSCalendarsUsageDescription",
            "MDImporterBundle"
        ]
        for key in bannedKeys {
            XCTAssertNil(plist[key], "Unexpected unrelated Info.plist key: \(key)")
        }
    }

    func testBundleResourceHasNoLeftoverIconsetTempDirs() throws {
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())
        let resourcesURL = appURL.appendingPathComponent("Contents/Resources")
        let items = try FileManager.default.contentsOfDirectory(atPath: resourcesURL.path)
        for item in items {
            XCTAssertFalse(item.hasSuffix(".iconset"), "Leftover .iconset inside Resources: \(item)")
            XCTAssertFalse(item.hasSuffix(".tmp"), "Leftover .tmp inside Resources: \(item)")
            XCTAssertNotEqual(item, ".DS_Store", "Leftover .DS_Store inside Resources")
        }
    }
}
