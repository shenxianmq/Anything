import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F07_PinyinMatchTests: XCTestCase {
    func testPolyphoneContextResolution() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-poly")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Poly")
        try ws.writeText("Poly/重庆银行账单.pdf", content: "cq")
        try ws.writeText("Poly/长沙银行.txt", content: "cs")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let cqHits = await engine.search(SearchQuery(rawText: "cqyhzd"))
        let csHits = await engine.search(SearchQuery(rawText: "csyh"))
        XCTAssertEqual(cqHits.map(\.entry.name), ["重庆银行账单.pdf"])
        XCTAssertEqual(csHits.map(\.entry.name), ["长沙银行.txt"])
    }

    func testChinesePunctuationAndDigitsIgnoredInInitials() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-punct")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Punct")
        try ws.writeText("Punct/2026【重要】项目—总结（终版）.docx", content: "doc")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "zyxmzjzb"))
        XCTAssertEqual(hits.map(\.entry.name), ["2026【重要】项目—总结（终版）.docx"])
    }

    func testPureASCIIFileHasSafeEmptyOrASCIIPinyin() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-ascii")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("ASCII")
        try ws.writeText("ASCII/README.md", content: "readme")
        try ws.writeText("ASCII/12345.log", content: "log")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "readme"))
        let falseHits = await engine.search(SearchQuery(rawText: "xyz"))
        XCTAssertEqual(hits.map(\.entry.name), ["README.md"])
        XCTAssertTrue(falseHits.isEmpty)
    }

    func testEmptyAndWhitespaceOnlyQueriesHandledSafely() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-blank")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Blank")
        for i in 0..<15 {
            try ws.writeText("Blank/file_\(i).txt", content: "\(i)")
        }

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let emptyHits = await engine.search(SearchQuery(rawText: "", maxResults: 5))
        let spaceHits = await engine.search(SearchQuery(rawText: "   \t\n  ", maxResults: 5))
        XCTAssertLessThanOrEqual(emptyHits.count, 5)
        XCTAssertLessThanOrEqual(spaceHits.count, 5)
    }

    func testUnicodeNFCvsNFDNormalizedMatching() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-unicode")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Unicode")
        let nfdName = "cafe\u{0301}_笔记.txt"
        try ws.writeText("Unicode/\(nfdName)", content: "unicode")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let pinyinHits = await engine.search(SearchQuery(rawText: "bj"))
        let asciiHits = await engine.search(SearchQuery(rawText: "cafe"))
        XCTAssertEqual(pinyinHits.count, 1)
        XCTAssertEqual(asciiHits.count, 1)
    }

    func testEmojiAndSymbolsInFilenameDoNotCrashPinyin() async throws {
        let ws = try FixtureWorkspace(name: "t2-f07-emoji")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Emoji")
        try ws.writeText("Emoji/🚀发布清单_v1.md", content: "release")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "fbqd"))
        XCTAssertEqual(hits.map(\.entry.name), ["🚀发布清单_v1.md"])
    }
}
