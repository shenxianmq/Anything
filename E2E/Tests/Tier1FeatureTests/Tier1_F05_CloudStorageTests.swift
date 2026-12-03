import AnythingCore
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F05_CloudStorageTests: XCTestCase {
    func testIndexesCloudStorageStructuredDirectory() async throws {
        let ws = try FixtureWorkspace(name: "f05-structure")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/ProviderA")
        try ws.writeText("Library/CloudStorage/ProviderA/Docs/plan.md", content: "# Cloud Plan")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "plan"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.entry.name, "plan.md")
    }

    func testEnumerationCapturesMetadataWithoutReadingContent() async throws {
        let ws = try FixtureWorkspace(name: "f05-metadata")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/ProviderB")
        let payload = "Metadata verification content payload 12345"
        try ws.writeText("Library/CloudStorage/ProviderB/report.txt", content: payload)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "report"))
        let entry = try XCTUnwrap(hits.first?.entry)
        XCTAssertEqual(entry.size, UInt64(payload.utf8.count))
        XCTAssertGreaterThan(entry.modifiedAt, 0)
        XCTAssertFalse(entry.isDirectory)
        XCTAssertFalse(entry.isHidden)
    }

    func testLocalFilesMarkedNonDataless() async throws {
        let ws = try FixtureWorkspace(name: "f05-nondataless")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/ProviderC")
        try ws.writeText("Library/CloudStorage/ProviderC/local_synced.md", content: "local")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "local_synced"))
        let entry = try XCTUnwrap(hits.first?.entry)
        XCTAssertFalse(entry.isDataless)
    }

    func testIcloudPlaceholderFilesHandledGracefully() async throws {
        let ws = try FixtureWorkspace(name: "f05-icloud")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/iCloudDrive")
        let placeholderURL = try ws.createIcloudPlaceholder(directory: "Library/CloudStorage/iCloudDrive", originalName: "SyncedReport.pdf")
        try ws.writeText("Library/CloudStorage/iCloudDrive/Notes.md", content: "Local notes")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let notesHits = await engine.search(SearchQuery(rawText: "Notes"))
        XCTAssertEqual(notesHits.count, 1)

        // Placeholder dotfile (.SyncedReport.pdf.icloud) must remain hidden when includeHidden is false
        let hiddenOffHits = await engine.search(SearchQuery(rawText: "SyncedReport", includeHidden: false))
        XCTAssertTrue(hiddenOffHits.isEmpty, ".SyncedReport.pdf.icloud must be hidden when includeHidden is false")

        // Placeholders must never be content-scanned directly or via FileIndexEngine.searchContent
        let placeholderEntry = FileEntry(
            path: placeholderURL.path,
            name: placeholderURL.lastPathComponent,
            isHidden: true,
            size: 128,
            modifiedAt: 1,
            isDataless: true
        )
        let scannerHits = await ContentScanner().scan(entries: [placeholderEntry], query: "NSURL", maxResults: 10)
        XCTAssertTrue(scannerHits.isEmpty, "ContentScanner must skip .icloud / dataless placeholders")

        let engineContentHits = await engine.searchContent(
            SearchQuery(rawText: "NSURL", includeHidden: true, searchContent: true, maxResults: 10)
        )
        XCTAssertTrue(engineContentHits.isEmpty, "FileIndexEngine.searchContent must skip .icloud placeholders")
    }

    func testAddAndRemoveCloudStorageFolderUpdatesResults() async throws {
        let ws = try FixtureWorkspace(name: "f05-toggle")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/OneDrive")
        try ws.writeText("Library/CloudStorage/OneDrive/quarter_budget.xlsx", content: "data")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let before = await engine.search(SearchQuery(rawText: "quarter_budget"))
        XCTAssertEqual(before.count, 1)

        await engine.updateConfiguration(folders: [], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let after = await engine.search(SearchQuery(rawText: "quarter_budget"))
        XCTAssertTrue(after.isEmpty)
    }
}
