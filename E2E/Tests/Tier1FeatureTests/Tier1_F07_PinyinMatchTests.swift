import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F07_PinyinMatchTests: XCTestCase {
    func testFullChinesePinyinInitialsMatch() async throws {
        let ws = try FixtureWorkspace(name: "f07-full")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("CN")
        try ws.writeText("CN/项目需求文档.md", content: "doc")
        try ws.writeText("CN/无关文件.txt", content: "other")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "xmxqwd"))
        XCTAssertEqual(hits.map(\.entry.name), ["项目需求文档.md"])
    }

    func testPartialPinyinPrefixMatches() async throws {
        let ws = try FixtureWorkspace(name: "f07-prefix")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("CN")
        try ws.writeText("CN/年度财务报表.xlsx", content: "xlsx")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "ndcw"))
        XCTAssertEqual(hits.map(\.entry.name), ["年度财务报表.xlsx"])
    }

    func testMixedEnglishAndChineseFilenameMatches() async throws {
        let ws = try FixtureWorkspace(name: "f07-mixed")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("CN")
        try ws.writeText("CN/Anything设计规范.md", content: "spec")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let mixedHits = await engine.search(SearchQuery(rawText: "asjgf"))
        let suffixHits = await engine.search(SearchQuery(rawText: "sjgf"))
        XCTAssertEqual(mixedHits.map(\.entry.name), ["Anything设计规范.md"])
        XCTAssertEqual(suffixHits.map(\.entry.name), ["Anything设计规范.md"])
    }

    func testStandardASCIIFilenameAndPathMatching() async throws {
        let ws = try FixtureWorkspace(name: "f07-ascii")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Repo")
        try ws.writeText("Repo/Sources/Network/APIClient.swift", content: "swift")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let nameHits = await engine.search(SearchQuery(rawText: "apiclient"))
        let pathHits = await engine.search(SearchQuery(rawText: "network/api"))
        XCTAssertEqual(nameHits.map(\.entry.name), ["APIClient.swift"])
        XCTAssertEqual(pathHits.map(\.entry.name), ["APIClient.swift"])
    }

    func testExactFilenameMatchRanksAbovePathOnlyMatch() async throws {
        let ws = try FixtureWorkspace(name: "f07-rank")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Rank")
        try ws.writeText("Rank/alpha/readme.md", content: "readme")
        try ws.writeText("Rank/notes/alpha.md", content: "alpha")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "alpha"))
        let fileHits = hits.filter { !$0.entry.isDirectory }
        XCTAssertGreaterThanOrEqual(fileHits.count, 2)
        XCTAssertEqual(fileHits.first?.entry.name, "alpha.md")
    }
}
