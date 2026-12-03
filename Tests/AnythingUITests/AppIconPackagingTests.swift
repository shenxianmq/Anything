import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AnythingUI

@Suite("App Icon, Packaging & Spotlight-Free Tests")
struct AppIconPackagingTests {
    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AnythingUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Anything repo root
    }

    private func runProcess(executable: String, arguments: [String], workingDirectory: URL? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let out = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, out, err)
    }

    private func inspect1024IconGeometry(icnsURL: URL) throws {
        let data = try Data(contentsOf: icnsURL)
        let reps = NSBitmapImageRep.imageReps(with: data).compactMap { $0 as? NSBitmapImageRep }
        let rep1024 = try #require(reps.first { $0.pixelsWide == 1024 && $0.pixelsHigh == 1024 })
        #expect(rep1024.samplesPerPixel == 4)
        #expect(rep1024.bitsPerPixel == 32)
        #expect(rep1024.hasAlpha)

        let cgImage = try #require(rep1024.cgImage)
        let width = 1024
        let height = 1024
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        let drawn = rgba.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let ctx = CGContext(
                data: rawBuffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        #expect(drawn)

        func alphaAt(_ x: Int, _ y: Int) -> UInt8 {
            rgba[(y * width + x) * 4 + 3]
        }

        var minVisibleX = width
        var maxVisibleX = -1
        var minVisibleY = height
        var maxVisibleY = -1

        var overflowCount = 0
        for y in 0..<height {
            for x in 0..<width {
                let alpha = alphaAt(x, y)
                if alpha > 16 {
                    if x < minVisibleX { minVisibleX = x }
                    if x > maxVisibleX { maxVisibleX = x }
                    if y < minVisibleY { minVisibleY = y }
                    if y > maxVisibleY { maxVisibleY = y }
                }
                if alpha > 0 && (x < 94 || x > 929 || y < 94 || y > 929) {
                    overflowCount += 1
                }
            }
        }

        #expect(overflowCount == 0, "Expected zero overflow pixels outside [94, 929], found \(overflowCount)")

        let leftInset = minVisibleX
        let rightInset = (width - 1) - maxVisibleX
        let topInset = minVisibleY
        let bottomInset = (height - 1) - maxVisibleY

        #expect(leftInset >= 93 && leftInset <= 123)
        #expect(rightInset >= 93 && rightInset <= 123)
        #expect(topInset >= 93 && topInset <= 123)
        #expect(bottomInset >= 93 && bottomInset <= 123)

        #expect(minVisibleX == 94)
        #expect(maxVisibleX == 929)
        #expect(minVisibleY == 94)
        #expect(maxVisibleY == 929)

        let cornerAndMarginPoints: [(Int, Int)] = [
            (0, 0),
            (32, 32),
            (94, 94),
            (1023, 0),
            (0, 1023),
            (1023, 1023),
            (929, 929),
            (32, 512),
            (991, 512)
        ]
        for (x, y) in cornerAndMarginPoints {
            #expect(alphaAt(x, y) == 0, "Expected alpha == 0 at (\(x), \(y)), got \(alphaAt(x, y))")
        }
    }

    @Test("Packaging/Info.plist has expected LSUIElement keys and passes plutil")
    func packagingInfoPlistHasExpectedKeysAndPassesPlutil() throws {
        let plistURL = repoRootURL()
            .appendingPathComponent("Packaging", isDirectory: true)
            .appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["CFBundleIdentifier"] as? String == "com.shenxian.Anything")
        #expect(plist["CFBundleIconFile"] as? String == "Anything")
        #expect(plist["CFBundleExecutable"] as? String == "Anything")
        #expect(plist["CFBundleName"] as? String == "Anything")
        #expect(plist["CFBundleDisplayName"] as? String == "Anything")
        #expect(plist["CFBundlePackageType"] as? String == "APPL")
        #expect(plist["LSMinimumSystemVersion"] as? String == "14.0")
        #expect(plist["NSHighResolutionCapable"] as? Bool == true)

        let tccKeys = plist.keys.filter { $0.hasPrefix("NS") && $0.hasSuffix("UsageDescription") }
        #expect(tccKeys.isEmpty)

        let lint = try runProcess(executable: "/usr/bin/plutil", arguments: ["-lint", plistURL.path])
        #expect(lint.status == 0, "plutil -lint failed: \(lint.stderr)")
    }

    @Test("Generated icon satisfies 1024x1024 geometry, 10 iconset PNGs, safe inset and zero overflow")
    func generatedIconHasValidCanvasInsetRoundedCornersAndZeroOverflow() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingIconTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let tempICNS = tempRoot.appendingPathComponent("Anything.icns")
        let scriptURL = repoRootURL()
            .appendingPathComponent("Packaging", isDirectory: true)
            .appendingPathComponent("generate_icon.swift")

        let gen = try runProcess(
            executable: "/usr/bin/swift",
            arguments: [scriptURL.path, tempICNS.path],
            workingDirectory: repoRootURL()
        )
        #expect(gen.status == 0, "generate_icon.swift failed: \(gen.stderr)")
        #expect(FileManager.default.fileExists(atPath: tempICNS.path))

        try inspect1024IconGeometry(icnsURL: tempICNS)

        let extractedIconset = tempRoot.appendingPathComponent("Extracted.iconset", isDirectory: true)
        let extract = try runProcess(
            executable: "/usr/bin/iconutil",
            arguments: ["-c", "iconset", tempICNS.path, "-o", extractedIconset.path]
        )
        #expect(extract.status == 0, "iconutil extraction failed: \(extract.stderr)")

        let expectedSpecs: [(String, Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024)
        ]

        for (filename, expectedPixels) in expectedSpecs {
            let fileURL = extractedIconset.appendingPathComponent(filename)
            #expect(FileManager.default.fileExists(atPath: fileURL.path), "Missing \(filename)")
            let pngData = try Data(contentsOf: fileURL)
            let rep = try #require(NSBitmapImageRep(data: pngData))
            #expect(rep.pixelsWide == expectedPixels)
            #expect(rep.pixelsHigh == expectedPixels)
        }
    }

    @Test("Packaged Anything.app is a valid, signed LSUIElement bundle")
    func packagedAppBundleIsValidSignedLSUIElementBundle() throws {
        let appURL = repoRootURL().appendingPathComponent("Anything.app", isDirectory: true)
        try #require(
            FileManager.default.fileExists(atPath: appURL.path),
            "Anything.app not found at \(appURL.path); run ./scripts/build-app.sh before running swift test"
        )

        let executableURL = appURL.appendingPathComponent("Contents/MacOS/Anything")
        #expect(FileManager.default.isExecutableFile(atPath: executableURL.path))

        let bundleIconURL = appURL.appendingPathComponent("Contents/Resources/Anything.icns")
        #expect(FileManager.default.fileExists(atPath: bundleIconURL.path))
        try inspect1024IconGeometry(icnsURL: bundleIconURL)

        let bundlePlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let lint = try runProcess(executable: "/usr/bin/plutil", arguments: ["-lint", bundlePlistURL.path])
        #expect(lint.status == 0, "Bundle Info.plist plutil failed: \(lint.stderr)")

        let plistData = try Data(contentsOf: bundlePlistURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["CFBundleIconFile"] as? String == "Anything")
        #expect(plist["CFBundleIdentifier"] as? String == "com.shenxian.Anything")

        let verify = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", appURL.path]
        )
        #expect(verify.status == 0, "codesign verify failed: \(verify.stderr)")
    }

    @Test("Sources contain zero Spotlight APIs and AnythingCore has zero UI imports")
    func sourcesContainZeroSpotlightAPIsAndCheckScriptPasses() throws {
        let root = repoRootURL()
        let sourcesURL = root.appendingPathComponent("Sources", isDirectory: true)
        let coreURL = sourcesURL.appendingPathComponent("AnythingCore", isDirectory: true)

        let spotlightRegex = try NSRegularExpression(
            pattern: "\\b(mdfind|NSMetadataQuery|CoreSpotlight|CSearchableIndex|MDItem|MDQuery)\\b"
        )
        let uiImportRegex = try NSRegularExpression(
            pattern: "(?m)^\\s*import\\s+(AppKit|SwiftUI|Carbon)\\b"
        )

        let enumerator = FileManager.default.enumerator(
            at: sourcesURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        )

        var spotlightViolations: [String] = []
        var coreImportViolations: [String] = []

        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(contents.startIndex..<contents.endIndex, in: contents)

            if spotlightRegex.firstMatch(in: contents, range: range) != nil {
                spotlightViolations.append(fileURL.path)
            }
            if fileURL.path.hasPrefix(coreURL.path), uiImportRegex.firstMatch(in: contents, range: range) != nil {
                coreImportViolations.append(fileURL.path)
            }
        }

        #expect(spotlightViolations.isEmpty, "Spotlight references found: \(spotlightViolations)")
        #expect(coreImportViolations.isEmpty, "UI imports in AnythingCore: \(coreImportViolations)")

        let checkScriptURL = root.appendingPathComponent("scripts/check-no-spotlight.sh")
        let result = try runProcess(
            executable: "/usr/bin/env",
            arguments: ["bash", checkScriptURL.path],
            workingDirectory: root
        )
        #expect(result.status == 0, "check-no-spotlight.sh failed: \(result.stderr)")
    }
}
