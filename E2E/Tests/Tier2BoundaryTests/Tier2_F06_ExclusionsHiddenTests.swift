import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F06_ExclusionsHiddenTests: XCTestCase {
    func testExcludedFolderAppliesAtNestedDepths() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-depth")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Project")
        try ws.writeText("Project/build/a.o", content: "obj")
        try ws.writeText("Project/sub/build/b.o", content: "obj")
        try ws.writeText("Project/src/main.swift", content: "main")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFolders: ["build"])
        )
        await engine.rebuildIndex()

        let objHits = await engine.search(SearchQuery(rawText: ".o"))
        let mainHits = await engine.search(SearchQuery(rawText: "main"))
        XCTAssertTrue(objHits.isEmpty)
        XCTAssertEqual(mainHits.map(\.entry.name), ["main.swift"])
    }

    func testExcludedFilenameCaseHandling() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-case")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Files")
        try ws.writeData("Files/Thumbs.db", data: Data([0x01]))
        try ws.writeText("Files/keep.txt", content: "keep")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFilenames: ["Thumbs.db"])
        )
        await engine.rebuildIndex()

        let excluded = await engine.search(SearchQuery(rawText: "Thumbs"))
        let kept = await engine.search(SearchQuery(rawText: "keep"))
        XCTAssertTrue(excluded.isEmpty)
        XCTAssertEqual(kept.map(\.entry.name), ["keep.txt"])
    }

    func testExcludedKeywordMatchesSubstringInFolderOrFile() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-kw")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Root")
        try ws.writeText("Root/db_backup_2026.sql", content: "sql")
        try ws.writeText("Root/auto_backup/notes.txt", content: "notes")
        try ws.writeText("Root/live/notes.txt", content: "live")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedKeywords: ["backup"])
        )
        await engine.rebuildIndex()

        let sqlHits = await engine.search(SearchQuery(rawText: "2026"))
        let noteHits = await engine.search(SearchQuery(rawText: "notes"))
        XCTAssertTrue(sqlHits.isEmpty)
        XCTAssertEqual(noteHits.count, 1)
        XCTAssertTrue(noteHits[0].entry.path.contains("/live/notes.txt"))
    }

    func testMacOSChflagsHiddenFileOmittedByDefault() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-chflags")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Flags")
        try ws.writeText("Flags/visible_name.txt", content: "hidden via chflags")
        try ws.setHiddenFlag("Flags/visible_name.txt", hidden: true)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hiddenOff = await engine.search(SearchQuery(rawText: "visible_name", includeHidden: false))
        let hiddenOn = await engine.search(SearchQuery(rawText: "visible_name", includeHidden: true))
        XCTAssertTrue(hiddenOff.isEmpty)
        XCTAssertEqual(hiddenOn.map(\.entry.name), ["visible_name.txt"])
    }

    func testNormalFileInsideHiddenFolderRespectsToggle() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-hiddendir")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Space")
        try ws.writeText("Space/.hidden_dir/inner.txt", content: "inside hidden")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hiddenOff = await engine.search(SearchQuery(rawText: "inner", includeHidden: false))
        let hiddenOn = await engine.search(SearchQuery(rawText: "inner", includeHidden: true))
        XCTAssertTrue(hiddenOff.isEmpty)
        XCTAssertEqual(hiddenOn.map(\.entry.name), ["inner.txt"])
    }

    func testEmptyExclusionStringsDoNotExcludeValidFiles() async throws {
        let ws = try FixtureWorkspace(name: "t2-f06-emptyex")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Clean")
        try ws.writeText("Clean/hello.txt", content: "hello")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFolders: [""], excludedFilenames: [""], excludedKeywords: [""])
        )
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "hello"))
        XCTAssertEqual(hits.map(\.entry.name), ["hello.txt"])
    }
}
