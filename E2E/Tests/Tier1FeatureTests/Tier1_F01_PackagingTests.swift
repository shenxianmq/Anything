import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F01_PackagingTests: XCTestCase {
    func testPackageManifestDeclaresTargetsAndZeroExternalDeps() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let packageURL = repoRoot.appendingPathComponent("Package.swift")
        XCTAssertTrue(FileManager.default.fileExists(atPath: packageURL.path), "Missing Package.swift at \(packageURL.path)")

        let manifest = try String(contentsOf: packageURL, encoding: .utf8)
        XCTAssertTrue(manifest.contains(".macOS(.v14)"), "Package.swift must target .macOS(.v14)")
        XCTAssertTrue(manifest.contains(".library(name: \"AnythingCore\""), "Missing AnythingCore library product")
        XCTAssertTrue(manifest.contains(".library(name: \"AnythingUI\""), "Missing AnythingUI library product")
        XCTAssertTrue(manifest.contains(".executable(name: \"Anything\""), "Missing Anything executable product")
        XCTAssertFalse(manifest.contains(".package(url:"), "Zero external SwiftPM dependencies allowed")
    }

    func testBuiltAppBundleStructureAtRepoRoot() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: appURL.path, isDirectory: &isDir) && isDir.boolValue, "Missing Anything.app at \(appURL.path)")

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/Anything")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executableURL.path), "Bundle executable missing or not executable")

        let icnsURL = appURL.appendingPathComponent("Contents/Resources/Anything.icns")
        XCTAssertTrue(FileManager.default.fileExists(atPath: icnsURL.path), "Bundle icon missing at Contents/Resources/Anything.icns")

        let pkgInfoURL = appURL.appendingPathComponent("Contents/PkgInfo")
        let pkgInfo = try String(contentsOf: pkgInfoURL, encoding: .utf8)
        XCTAssertEqual(pkgInfo, "APPL????")
    }

    func testInfoPlistMenuBarConfiguration() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
        let plistPath = appURL.appendingPathComponent("Contents/Info.plist").path

        let lint = try BundleProcessRunner.runTool("/usr/bin/plutil", arguments: ["-lint", plistPath])
        XCTAssertEqual(lint.exitCode, 0, "plutil -lint failed: \(lint.stderr)")

        let plist = try BundleProcessRunner.loadInfoPlist(appURL: appURL)
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "Anything")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.shenxian.Anything")
        XCTAssertEqual(plist["CFBundlePackageType"] as? String, "APPL")
        XCTAssertEqual(plist["CFBundleIconFile"] as? String, "Anything")
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertEqual(plist["LSMinimumSystemVersion"] as? String, "14.0")
    }

    func testCodesignStrictVerificationPasses() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
        let result = try BundleProcessRunner.runTool(
            "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        XCTAssertEqual(result.exitCode, 0, "codesign --verify failed: \(result.stderr)")
    }

    func testBinaryLinksOnlySystemFrameworksWithoutCoreSpotlight() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let executableURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
            .appendingPathComponent("Contents/MacOS/Anything")
        let result = try BundleProcessRunner.runTool("/usr/bin/otool", arguments: ["-L", executableURL.path])
        XCTAssertEqual(result.exitCode, 0, "otool -L failed: \(result.stderr)")

        let lines = result.stdout
            .components(separatedBy: .newlines)
            .dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        XCTAssertFalse(lines.isEmpty, "Expected linked system libraries from otool -L")
        for line in lines {
            XCTAssertTrue(
                line.hasPrefix("/System/Library/") || line.hasPrefix("/usr/lib/"),
                "Unexpected non-system dynamic library: \(line)"
            )
            XCTAssertFalse(line.contains("CoreSpotlight"), "CoreSpotlight must not be linked: \(line)")
        }
    }
}
