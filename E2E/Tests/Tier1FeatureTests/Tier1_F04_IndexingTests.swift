import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F04_IndexingTests: XCTestCase {
    func testStaticSourcesZeroSpotlightAPIs() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let findings = try StaticGuardrailScanner.scanForSpotlightAPIs(repoRoot: repoRoot)
        XCTAssertTrue(findings.isEmpty, "Forbidden Spotlight API/CLI references found: \(findings)")
    }

    func testIndexPopulatedFolderFindsNestedFilesAndDirs() async throws {
        let ws = try FixtureWorkspace(name: "f04-nested")
        defer { ws.cleanup() }

        try ws.writeText("root_alpha.txt", content: "root")
        try ws.writeText("sub/deep/nested_alpha_target.swift", content: "let x = 1")
        try ws.makeDirectory("sub/alpha_dir")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: ws.rootURL.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let fileHits = await engine.search(SearchQuery(rawText: "nested_alpha_target"))
        XCTAssertEqual(fileHits.count, 1)
        XCTAssertFalse(fileHits[0].entry.isDirectory)
        XCTAssertTrue(fileHits[0].entry.path.hasSuffix("/sub/deep/nested_alpha_target.swift"))

        let dirHits = await engine.search(SearchQuery(rawText: "alpha_dir"))
        XCTAssertTrue(dirHits.contains { $0.entry.isDirectory && $0.entry.name == "alpha_dir" })
    }

    func testRemovingFolderFromScopeExcludesItsEntries() async throws {
        let ws = try FixtureWorkspace(name: "f04-remove")
        defer { ws.cleanup() }

        let dirA = try ws.makeDirectory("FolderA")
        let dirB = try ws.makeDirectory("FolderB")
        try ws.writeText("FolderA/alpha_report.txt", content: "A")
        try ws.writeText("FolderB/beta_report.txt", content: "B")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: dirA.path), IndexedFolder(path: dirB.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let initialA = await engine.search(SearchQuery(rawText: "alpha_report"))
        XCTAssertEqual(initialA.count, 1)

        await engine.updateConfiguration(folders: [IndexedFolder(path: dirB.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let afterA = await engine.search(SearchQuery(rawText: "alpha_report"))
        let afterB = await engine.search(SearchQuery(rawText: "beta_report"))
        XCTAssertTrue(afterA.isEmpty, "Removed folder entries must be excluded")
        XCTAssertEqual(afterB.count, 1)
    }

    func testLiveFSEventsDetectsNewlyCreatedFile() async throws {
        let ws = try FixtureWorkspace(name: "f04-fsevents")
        defer { ws.cleanup() }

        let watchDir = try ws.makeDirectory("Watched")
        try ws.writeText("Watched/initial.txt", content: "init")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: watchDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        try ws.writeText("Watched/live_created_note.txt", content: "live")

        let found = await FixtureWorkspace.waitUntil(timeout: 3.5, pollInterval: 0.1) {
            let results = await engine.search(SearchQuery(rawText: "live_created_note"))
            return results.contains { $0.entry.name == "live_created_note.txt" }
        }
        XCTAssertTrue(found, "FSEvents live update did not surface live_created_note.txt within timeout")
    }

    func testIndexSnapshotPersistsAndReloadsFromOverridePath() async throws {
        let ws = try FixtureWorkspace(name: "f04-snapshot")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("Data")
        try ws.writeText("Data/snapshot_anchor.md", content: "anchor")
        let snapshotURL = ws.fileURL("custom_snapshot.json")

        let previous = ProcessInfo.processInfo.environment["ANYTHING_INDEX_SNAPSHOT_PATH"]
        setenv("ANYTHING_INDEX_SNAPSHOT_PATH", snapshotURL.path, 1)
        defer {
            if let previous {
                setenv("ANYTHING_INDEX_SNAPSHOT_PATH", previous, 1)
            } else {
                unsetenv("ANYTHING_INDEX_SNAPSHOT_PATH")
            }
        }

        let engine1 = FileIndexEngine()
        await engine1.updateConfiguration(folders: [IndexedFolder(path: corpusDir.path)], exclusions: ExclusionRules())
        await engine1.rebuildIndex()
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotURL.path), "Snapshot file should persist at override path")

        let engine2 = FileIndexEngine()
        let hits = await engine2.search(SearchQuery(rawText: "snapshot_anchor"))
        XCTAssertEqual(hits.count, 1, "Fresh engine should immediately serve queries from persisted snapshot")
    }
}
