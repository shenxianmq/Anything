import Darwin
import Foundation
import XCTest
@testable import AnythingCore

final class DirectoryScannerTests: XCTestCase {
    private var tempDirectory: URL!
    private var protectedDirectoriesToRestore: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingScannerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for dir in protectedDirectoriesToRestore {
            chmod(dir.path, 0o755)
        }
        protectedDirectoriesToRestore.removeAll()
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testEmptyNonexistentAndWhitespacePathsReturnEmpty() {
        let scanner = DirectoryScanner()
        XCTAssertTrue(scanner.scanFolder(tempDirectory.path).isEmpty)
        XCTAssertTrue(scanner.scanFolder(tempDirectory.appendingPathComponent("missing").path).isEmpty)
        XCTAssertTrue(scanner.scanFolder("").isEmpty)
        XCTAssertTrue(scanner.scanFolder("   \n\t  ").isEmpty)
    }

    func testMetadataHiddenPropagationAndExclusionPruning() throws {
        let visibleFile = tempDirectory.appendingPathComponent("项目需求文档_v2.md")
        try Data("hello world".utf8).write(to: visibleFile)

        let dotFile = tempDirectory.appendingPathComponent(".env")
        try Data("SECRET=1".utf8).write(to: dotFile)

        let ufHiddenFile = tempDirectory.appendingPathComponent("flagged_hidden.txt")
        try Data("hidden flag".utf8).write(to: ufHiddenFile)
        XCTAssertEqual(chflags(ufHiddenFile.path, UInt32(UF_HIDDEN)), 0)

        let hiddenDir = tempDirectory.appendingPathComponent(".hidden_dir", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        let innerFile = hiddenDir.appendingPathComponent("inner.txt")
        try Data("inside hidden dir".utf8).write(to: innerFile)

        let excludedDir = tempDirectory.appendingPathComponent("node_modules", isDirectory: true)
        try FileManager.default.createDirectory(at: excludedDir, withIntermediateDirectories: true)
        let excludedChild = excludedDir.appendingPathComponent("lib.js")
        try Data("console.log(1)".utf8).write(to: excludedChild)

        let scanner = DirectoryScanner()
        let entries = scanner.scanFolder(
            tempDirectory.path,
            exclusions: ExclusionRules(excludedFolders: ["node_modules"])
        )

        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

        XCTAssertNil(byName["node_modules"])
        XCTAssertNil(byName["lib.js"])

        let docEntry = try XCTUnwrap(byName["项目需求文档_v2.md"])
        XCTAssertFalse(docEntry.isDirectory)
        XCTAssertFalse(docEntry.isHidden)
        XCTAssertEqual(docEntry.extLower, "md")
        XCTAssertEqual(docEntry.size, 11)
        XCTAssertGreaterThan(docEntry.modifiedAt, 0)
        XCTAssertEqual(docEntry.pinyinInitials, "xmxqwdv2m")
        XCTAssertEqual(docEntry.pinyinFull, "xiangmuxuqiuwendangv2md")

        // Pure ASCII entries skip redundant pinyin storage in DirectoryScanner
        XCTAssertEqual(byName["inner.txt"]?.pinyinInitials, "")
        XCTAssertEqual(byName["inner.txt"]?.pinyinFull, "")
        XCTAssertEqual(byName[".env"]?.pinyinInitials, "")
        XCTAssertEqual(byName[".env"]?.pinyinFull, "")

        XCTAssertEqual(byName[".env"]?.isHidden, true)
        XCTAssertEqual(byName["flagged_hidden.txt"]?.isHidden, true)
        XCTAssertEqual(byName[".hidden_dir"]?.isHidden, true)
        XCTAssertEqual(byName["inner.txt"]?.isHidden, true)
    }

    func testUnreadableDirectoryAndSymlinkLoopDoNotHangOrFailSiblingScan() throws {
        let lockedDir = tempDirectory.appendingPathComponent("locked_dir", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try Data("cant read".utf8).write(to: lockedDir.appendingPathComponent("secret.txt"))
        chmod(lockedDir.path, 0o000)
        protectedDirectoriesToRestore.append(lockedDir)

        let siblingDir = tempDirectory.appendingPathComponent("sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingDir, withIntermediateDirectories: true)
        let goodFile = siblingDir.appendingPathComponent("ok.swift")
        try Data("let x = 1".utf8).write(to: goodFile)

        let loopLink = siblingDir.appendingPathComponent("loop_to_root")
        try FileManager.default.createSymbolicLink(atPath: loopLink.path, withDestinationPath: tempDirectory.path)

        let brokenLink = siblingDir.appendingPathComponent("broken_link")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "/nonexistent/target/file")

        let scanner = DirectoryScanner()
        let entries = scanner.scanFolder(tempDirectory.path)
        let names = Set(entries.map(\.name))

        XCTAssertTrue(names.contains("ok.swift"))
        XCTAssertTrue(names.contains("loop_to_root"))
        XCTAssertTrue(names.contains("broken_link"))
        XCTAssertFalse(names.contains("secret.txt"))

        let loopEntry = entries.first(where: { $0.name == "loop_to_root" })
        XCTAssertEqual(loopEntry?.isDirectory, false)
    }

    func testSymlinkLoopAndBrokenSymlinkDoNotSkipSiblingFiles() throws {
        let sub = tempDirectory.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        try Data("first".utf8).write(to: sub.appendingPathComponent("aaa_first.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: sub.appendingPathComponent("loop_to_parent").path,
            withDestinationPath: tempDirectory.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: sub.appendingPathComponent("broken_link").path,
            withDestinationPath: "/nonexistent/anything/target"
        )
        try Data("middle".utf8).write(to: sub.appendingPathComponent("mmm_middle.txt"))
        try Data("healthy".utf8).write(to: sub.appendingPathComponent("zzz_healthy.txt"))

        let subAfter = sub.appendingPathComponent("sub_after", isDirectory: true)
        try FileManager.default.createDirectory(at: subAfter, withIntermediateDirectories: true)
        try Data("after".utf8).write(to: subAfter.appendingPathComponent("after.txt"))

        let scanner = DirectoryScanner()
        let entries = scanner.scanFolder(tempDirectory.path)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })

        XCTAssertNotNil(byName["aaa_first.txt"])
        XCTAssertNotNil(byName["mmm_middle.txt"])
        XCTAssertNotNil(byName["zzz_healthy.txt"])
        XCTAssertNotNil(byName["sub_after"])
        XCTAssertNotNil(byName["after.txt"])
        XCTAssertEqual(byName["loop_to_parent"]?.isDirectory, false)
        XCTAssertEqual(byName["broken_link"]?.isDirectory, false)
    }

    func testDatalessDetectionAndNFDPrecomposition() throws {
        XCTAssertTrue(DirectoryScanner.detectDataless(stFlags: UInt32(bitPattern: SF_DATALESS), downloadingStatus: nil))
        XCTAssertTrue(DirectoryScanner.detectDataless(stFlags: 0, downloadingStatus: .notDownloaded))
        XCTAssertFalse(DirectoryScanner.detectDataless(stFlags: 0, downloadingStatus: .current))
        XCTAssertFalse(DirectoryScanner.detectDataless(stFlags: 0, downloadingStatus: nil))

        let cloudFile = tempDirectory.appendingPathComponent("cloud_doc.pdf")
        try Data("stub".utf8).write(to: cloudFile)

        let nfdName = "cafe\u{0301}.txt"
        let nfdFile = tempDirectory.appendingPathComponent(nfdName)
        try Data("nfd".utf8).write(to: nfdFile)

        let scanner = DirectoryScanner { path in
            if path.hasSuffix("/cloud_doc.pdf") {
                return UInt32(bitPattern: SF_DATALESS)
            }
            return 0
        }

        let entries = scanner.scanFolder(tempDirectory.path)
        let cloudEntry = entries.first(where: { $0.name == "cloud_doc.pdf" })
        XCTAssertEqual(cloudEntry?.isDataless, true)

        let nfdEntry = entries.first(where: { $0.name.hasSuffix(".txt") })
        XCTAssertEqual(nfdEntry?.isDataless, false)
        XCTAssertEqual(nfdEntry?.nameLower, "caf\u{00E9}.txt")
    }

    func testPureSwiftPathExtensionLowerMatchesNSStringEdgeCases() {
        let cases: [(String, String)] = [
            ("", ""),
            (".", ""),
            ("..", ""),
            (".env", ""),
            (".gitignore", ""),
            (".hidden.txt", "txt"),
            (".hidden.", ""),
            ("foo.", ""),
            ("readme", ""),
            ("a.tar.gz", "gz"),
            ("file..txt", "txt"),
            ("..foo", ""),
            ("项目需求文档_v2.md", "md"),
            ("caf\u{00E9}.swift", "swift")
        ]

        for (input, expected) in cases {
            let actual = DirectoryScanner.pathExtensionLower(from: input)
            XCTAssertEqual(actual, expected, "Mismatch for \(input)")
            let nsExpected = StringNormalization.precomposedLower((input as NSString).pathExtension)
            XCTAssertEqual(actual, nsExpected, "NSString parity mismatch for \(input)")
        }
    }

    func testIncrementalHelpersHandleHiddenAncestorsSubtreesAndExclusions() throws {
        let canonicalRoot = ExclusionMatcher.canonicalPath(tempDirectory.path)
        let hiddenDir = tempDirectory.appendingPathComponent(".secret_dir", isDirectory: true)
        let flaggedDir = tempDirectory.appendingPathComponent("flagged_dir", isDirectory: true)
        let nestedSub = flaggedDir.appendingPathComponent("nested", isDirectory: true)
        let visibleDir = tempDirectory.appendingPathComponent("visible", isDirectory: true)
        let excludedDir = visibleDir.appendingPathComponent("node_modules", isDirectory: true)

        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excludedDir, withIntermediateDirectories: true)
        XCTAssertEqual(chflags(flaggedDir.path, UInt32(UF_HIDDEN)), 0)

        let dotChild = hiddenDir.appendingPathComponent("a.txt")
        let flaggedChild = nestedSub.appendingPathComponent("b.txt")
        let visibleChild = visibleDir.appendingPathComponent("ok.swift")
        let excludedChild = excludedDir.appendingPathComponent("pkg.js")
        try Data("a".utf8).write(to: dotChild)
        try Data("bb".utf8).write(to: flaggedChild)
        try Data("ccc".utf8).write(to: visibleChild)
        try Data("ddd".utf8).write(to: excludedChild)

        let scanner = DirectoryScanner()
        let matcher = ExclusionMatcher(rules: ExclusionRules(excludedFolders: ["node_modules"]))

        let dotChildCanonical = ExclusionMatcher.canonicalPath(dotChild.path)
        let flaggedChildCanonical = ExclusionMatcher.canonicalPath(flaggedChild.path)
        let visibleChildCanonical = ExclusionMatcher.canonicalPath(visibleChild.path)
        let visibleDirCanonical = ExclusionMatcher.canonicalPath(visibleDir.path)

        XCTAssertTrue(scanner.isAncestorHidden(of: dotChildCanonical, underCanonicalRoot: canonicalRoot))
        XCTAssertTrue(scanner.isAncestorHidden(of: flaggedChildCanonical, underCanonicalRoot: canonicalRoot))
        XCTAssertFalse(scanner.isAncestorHidden(of: visibleChildCanonical, underCanonicalRoot: canonicalRoot))

        let singleFlagged = scanner.scanSingleEntry(
            at: flaggedChildCanonical,
            underCanonicalRoot: canonicalRoot,
            exclusions: matcher,
            parentIsHidden: true
        )
        XCTAssertEqual(singleFlagged?.name, "b.txt")
        XCTAssertEqual(singleFlagged?.isHidden, true)
        XCTAssertEqual(singleFlagged?.size, 2)

        let subtree = scanner.scanSubtree(
            at: visibleDirCanonical,
            underCanonicalRoot: canonicalRoot,
            exclusions: matcher,
            parentIsHidden: false
        )
        let subtreeNames = Set(subtree.map(\.name))
        XCTAssertEqual(subtreeNames, ["visible", "ok.swift"])
        XCTAssertFalse(subtreeNames.contains("node_modules"))
        XCTAssertFalse(subtreeNames.contains("pkg.js"))
    }
}
