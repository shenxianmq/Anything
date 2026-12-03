import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F06_ExclusionsHiddenTests: XCTestCase {
    func testExcludedFolderOmitsSubtree() async throws {
        let ws = try FixtureWorkspace(name: "f06-exfolder")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Repo")
        try ws.writeText("Repo/node_modules/pkg/index.js", content: "module")
        try ws.writeText("Repo/src/index.js", content: "app")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: scope.path)],
            exclusions: ExclusionRules(excludedFolders: ["node_modules"])
        )
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "index"))
        XCTAssertEqual(hits.map(\.entry.name), ["index.js"])
        XCTAssertTrue(hits.allSatisfy { !$0.entry.path.contains("node_modules") })
    }

    func testExcludedFilenameOmitsMatchingFiles() async throws {
        let ws = try FixtureWorkspace(name: "f06-exfile")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Repo")
        try ws.writeData("Repo/.DS_Store", data: Data([0x01, 0x02]))
        try ws.writeData("Repo/Thumbs.db", data: Data([0x03, 0x04]))
        try ws.writeText("Repo/readme.md", content: "hi")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: scope.path)],
            exclusions: ExclusionRules(excludedFilenames: [".DS_Store", "Thumbs.db"])
        )
        await engine.rebuildIndex()

        let thumbs = await engine.search(SearchQuery(rawText: "Thumbs", includeHidden: true))
        let ds = await engine.search(SearchQuery(rawText: "DS_Store", includeHidden: true))
        let readme = await engine.search(SearchQuery(rawText: "readme"))
        XCTAssertTrue(thumbs.isEmpty)
        XCTAssertTrue(ds.isEmpty)
        XCTAssertEqual(readme.count, 1)
    }

    func testExcludedKeywordOmitsMatchingPaths() async throws {
        let ws = try FixtureWorkspace(name: "f06-exkw")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Docs")
        try ws.writeText("Docs/my_secret_plan.md", content: "secret")
        try ws.writeText("Docs/public_plan.md", content: "public")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: scope.path)],
            exclusions: ExclusionRules(excludedKeywords: ["secret"])
        )
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "plan"))
        XCTAssertEqual(hits.map(\.entry.name), ["public_plan.md"])
    }

    func testHiddenDotfilesOmittedByDefault() async throws {
        let ws = try FixtureWorkspace(name: "f06-hiddendefault")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("App")
        try ws.writeText("App/.env", content: "KEY=VAL")
        try ws.writeText("App/env.example", content: "KEY=")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "env", includeHidden: false))
        XCTAssertEqual(hits.map(\.entry.name), ["env.example"])
    }

    func testHiddenFilesShownWhenToggleEnabled() async throws {
        let ws = try FixtureWorkspace(name: "f06-hiddenshown")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("App")
        try ws.writeText("App/.env", content: "KEY=VAL")
        try ws.writeText("App/env.example", content: "KEY=")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "env", includeHidden: true))
        let names = Set(hits.map(\.entry.name))
        XCTAssertEqual(names, [".env", "env.example"])
        let dotEnv = hits.first { $0.entry.name == ".env" }
        XCTAssertEqual(dotEnv?.entry.isHidden, true)
    }

    func testTogglingHiddenRequiresNoManualFolderReAdd() async throws {
        let ws = try FixtureWorkspace(name: "f06-toggle")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("App")
        try ws.writeText("App/.env", content: "KEY=VAL")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hiddenOff = await engine.search(SearchQuery(rawText: "env", includeHidden: false))
        XCTAssertTrue(hiddenOff.isEmpty)

        let hiddenOn = await engine.search(SearchQuery(rawText: "env", includeHidden: true))
        XCTAssertEqual(hiddenOn.map(\.entry.name), [".env"])
    }
}
