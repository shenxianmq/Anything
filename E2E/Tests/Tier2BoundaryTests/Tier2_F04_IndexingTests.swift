import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F04_IndexingTests: XCTestCase {
    func testIndexingEmptyFolderProducesZeroEntries() async throws {
        let ws = try FixtureWorkspace(name: "t2-f04-empty")
        defer { ws.cleanup() }

        let emptyDir = try ws.makeDirectory("Empty")
        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: emptyDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let count = await engine.entryCount()
        XCTAssertEqual(count, 0)
        let hits = await engine.search(SearchQuery(rawText: "anything"))
        XCTAssertTrue(hits.isEmpty)
    }

    func testMissingNonExistentFolderHandledGracefully() async throws {
        let ws = try FixtureWorkspace(name: "t2-f04-missing")
        defer { ws.cleanup() }

        let validDir = try ws.makeDirectory("Valid")
        try ws.writeText("Valid/present.txt", content: "ok")
        let missingPath = ws.fileURL("does_not_exist_xyz").path

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: missingPath), IndexedFolder(path: validDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "present"))
        XCTAssertEqual(hits.map(\.entry.name), ["present.txt"])
    }

    func testUnreadableChmod000DirectorySkippedGracefully() async throws {
        let ws = try FixtureWorkspace(name: "t2-f04-chmod")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("PermTest")
        try ws.writeText("PermTest/locked_dir/secret.txt", content: "locked")
        try ws.writeText("PermTest/open_dir/ok.txt", content: "ok")
        try ws.setPOSIXPermissions("PermTest/locked_dir", mode: 0o000)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let okHits = await engine.search(SearchQuery(rawText: "ok.txt"))
        XCTAssertEqual(okHits.map(\.entry.name), ["ok.txt"])
        let secretHits = await engine.search(SearchQuery(rawText: "secret"))
        XCTAssertTrue(secretHits.isEmpty, "Files inside chmod 000 directory must not be indexed")
    }

    func testSymlinkLoopAndBrokenSymlinkDoNotHang() async throws {
        let ws = try FixtureWorkspace(name: "t2-f04-symlink")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Sym")
        let sub = try ws.makeDirectory("Sym/sub")
        try ws.writeText("Sym/sub/healthy.txt", content: "healthy")
        try ws.createSymlink(at: "Sym/sub/loop_to_parent", destinationPath: root.path)
        try ws.createSymlink(at: "Sym/broken_link", destinationPath: "/nonexistent/target/file.txt")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: sub.deletingLastPathComponent().path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "healthy"))
        XCTAssertEqual(hits.map(\.entry.name), ["healthy.txt"])
    }

    func testDeletedFileRemovedByFSEventsOrRefresh() async throws {
        let ws = try FixtureWorkspace(name: "t2-f04-delete")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("WatchDel")
        let targetURL = try ws.writeText("WatchDel/ephemeral.txt", content: "temp")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let before = await engine.search(SearchQuery(rawText: "ephemeral"))
        XCTAssertEqual(before.count, 1)

        try FileManager.default.removeItem(at: targetURL)
        let gone = await FixtureWorkspace.waitUntil(timeout: 3.5, pollInterval: 0.1) {
            let hits = await engine.search(SearchQuery(rawText: "ephemeral"))
            return hits.isEmpty
        }
        XCTAssertTrue(gone, "Deleted file should be removed from index by FSEvents")
    }
}
