import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F05_CloudStorageTests: XCTestCase {
    func testDatalessFileEntrySkippedByContentScanner() async throws {
        let ws = try FixtureWorkspace(name: "t2-f05-dataless")
        defer { ws.cleanup() }

        let url = try ws.writeText("cloud_doc.txt", content: "secret_cloud_text")
        let datalessEntry = FileEntry(
            path: url.path,
            name: "cloud_doc.txt",
            size: 17,
            modifiedAt: 1,
            isDataless: true
        )

        let results = await ContentScanner().scan(entries: [datalessEntry], query: "secret_cloud_text", maxResults: 10)
        XCTAssertTrue(results.isEmpty, "ContentScanner must never read isDataless entries")
    }

    func testMixedMaterializedAndDatalessEntriesInSameFolder() async throws {
        let ws = try FixtureWorkspace(name: "t2-f05-mixed")
        defer { ws.cleanup() }

        let matURL = try ws.writeText("materialized.txt", content: "shared_cloud_token")
        let datURL = try ws.writeText("dataless_stub.txt", content: "shared_cloud_token")
        let entries = [
            FileEntry(path: matURL.path, name: "materialized.txt", size: 18, modifiedAt: 1, isDataless: false),
            FileEntry(path: datURL.path, name: "dataless_stub.txt", size: 18, modifiedAt: 1, isDataless: true)
        ]

        let results = await ContentScanner().scan(entries: entries, query: "shared_cloud_token", maxResults: 10)
        XCTAssertEqual(results.map(\.entry.name), ["materialized.txt"])
    }

    func testEmptyCloudStorageProviderRoot() async throws {
        let ws = try FixtureWorkspace(name: "t2-f05-empty")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/OneDrive")
        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let count = await engine.entryCount()
        XCTAssertEqual(count, 0)
    }

    func testDeeplyNestedCloudStorageHierarchy() async throws {
        let ws = try FixtureWorkspace(name: "t2-f05-deep")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/Drive")
        try ws.writeText("Library/CloudStorage/Drive/d1/d2/d3/d4/d5/d6/d7/d8/d9/d10/deep.md", content: "deep")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "deep"))
        XCTAssertEqual(hits.map(\.entry.name), ["deep.md"])
    }

    func testUnreadableCloudSubfolderDoesNotBlockSiblings() async throws {
        let ws = try FixtureWorkspace(name: "t2-f05-unreadable")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/Box")
        try ws.writeText("Library/CloudStorage/Box/locked/hidden_cloud.txt", content: "locked")
        try ws.writeText("Library/CloudStorage/Box/accessible/available_cloud.txt", content: "ok")
        try ws.setPOSIXPermissions("Library/CloudStorage/Box/locked", mode: 0o000)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "available_cloud"))
        XCTAssertEqual(hits.map(\.entry.name), ["available_cloud.txt"])
    }
}
