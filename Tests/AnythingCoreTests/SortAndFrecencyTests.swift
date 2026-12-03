import Foundation
import XCTest
@testable import AnythingCore

final class SortAndFrecencyTests: XCTestCase {
    private var tempDirectory: URL!
    private let scorer = SearchScorer()

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingSortFrecencyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    private func makeEntry(
        path: String,
        name: String? = nil,
        isDirectory: Bool = false,
        size: UInt64 = 0,
        modifiedAt: TimeInterval = 0
    ) -> FileEntry {
        let resolvedName = name ?? URL(fileURLWithPath: path).lastPathComponent
        return FileEntry(
            path: path,
            name: resolvedName,
            isDirectory: isDirectory,
            size: size,
            modifiedAt: modifiedAt
        )
    }

    func testSearchSortModeDisplayTitles() {
        XCTAssertEqual(SearchSortMode.allCases, [.relevance, .modifiedDate, .fileSize])
        XCTAssertEqual(SearchSortMode.relevance.displayTitle, "相关度")
        XCTAssertEqual(SearchSortMode.modifiedDate.displayTitle, "最近修改")
        XCTAssertEqual(SearchSortMode.fileSize.displayTitle, "文件大小")
    }

    func testSortModesAndFoldersOnTopInScorerAndCompareResults() {
        let exactOldSmall = makeEntry(
            path: "/ws/alpha",
            name: "alpha",
            isDirectory: false,
            size: 100,
            modifiedAt: 100
        )
        let prefixNewMedium = makeEntry(
            path: "/ws/alpha_new.txt",
            name: "alpha_new.txt",
            isDirectory: false,
            size: 500,
            modifiedAt: 300
        )
        let substrMidLarge = makeEntry(
            path: "/ws/big_alpha.bin",
            name: "big_alpha.bin",
            isDirectory: false,
            size: 5_000,
            modifiedAt: 200
        )
        let folderZero = makeEntry(
            path: "/ws/my_alpha_dir",
            name: "my_alpha_dir",
            isDirectory: true,
            size: 0,
            modifiedAt: 50
        )
        let zeroByteFile = makeEntry(
            path: "/ws/z_alpha_empty.txt",
            name: "z_alpha_empty.txt",
            isDirectory: false,
            size: 0,
            modifiedAt: 50
        )

        let entries = [exactOldSmall, prefixNewMedium, substrMidLarge, folderZero, zeroByteFile]

        // 1. Relevance (default)
        let byRelevance = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .relevance, foldersOnTop: false)
        )
        XCTAssertEqual(byRelevance.first?.entry.name, "alpha")

        // 2. Relevance + foldersOnTop
        let byRelevanceFoldersFirst = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .relevance, foldersOnTop: true)
        )
        XCTAssertEqual(byRelevanceFoldersFirst.first?.entry.name, "my_alpha_dir")
        XCTAssertEqual(byRelevanceFoldersFirst[1].entry.name, "alpha")

        // 3. ModifiedDate (newest first, tie broken by score)
        let byModified = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .modifiedDate, foldersOnTop: false)
        )
        XCTAssertEqual(byModified.prefix(3).map(\.entry.name), [
            "alpha_new.txt",
            "big_alpha.bin",
            "alpha"
        ])

        // 4. ModifiedDate + foldersOnTop
        let byModifiedFoldersFirst = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .modifiedDate, foldersOnTop: true)
        )
        XCTAssertEqual(byModifiedFoldersFirst.first?.entry.name, "my_alpha_dir")
        XCTAssertEqual(byModifiedFoldersFirst[1].entry.name, "alpha_new.txt")

        // 5. FileSize without foldersOnTop: files before directories even for 0B file
        let bySize = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .fileSize, foldersOnTop: false)
        )
        XCTAssertEqual(bySize.map(\.entry.name), [
            "big_alpha.bin",
            "alpha_new.txt",
            "alpha",
            "z_alpha_empty.txt",
            "my_alpha_dir"
        ])

        // 6. FileSize with foldersOnTop: directories first, then files by size desc
        let bySizeFoldersFirst = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "alpha", sortMode: .fileSize, foldersOnTop: true)
        )
        XCTAssertEqual(bySizeFoldersFirst.map(\.entry.name), [
            "my_alpha_dir",
            "big_alpha.bin",
            "alpha_new.txt",
            "alpha",
            "z_alpha_empty.txt"
        ])

        // Verify SearchScorer.compareResults produces identical order
        let shuffled = bySize.reversed()
        let resorted = shuffled.sorted {
            SearchScorer.compareResults($0, $1, sortMode: .fileSize, foldersOnTop: false)
        }
        XCTAssertEqual(resorted.map(\.entry.path), bySize.map(\.entry.path))
    }

    func testParallelChunkPruningPreservesTopItemsForModifiedDateFileSizeAndFoldersOnTop() {
        var entries: [FileEntry] = []
        entries.reserveCapacity(1_500)

        for i in 0..<1_500 {
            let isNewest = (i == 1_450)
            let isLargest = (i == 1_480)
            let isSpecialDir = (i == 1_490)

            let name: String
            if isSpecialDir {
                name = "zzz_item_folder_\(i)"
            } else if isNewest {
                name = "zzz_item_newest_\(i).txt"
            } else if isLargest {
                name = "zzz_item_largest_\(i).txt"
            } else {
                // Early entries have higher relevance (prefix match) so relevance pruning would drop tail items
                name = String(format: "item_%04d.txt", i)
            }

            entries.append(
                makeEntry(
                    path: "/bulk/\(name)",
                    name: name,
                    isDirectory: isSpecialDir,
                    size: isLargest ? 9_999_999 : UInt64(100 + (i % 50)),
                    modifiedAt: isNewest ? 9_999_999 : TimeInterval(1_000 + (i % 500))
                )
            )
        }

        // ModifiedDate across >1024 entries with tight maxResults
        let modifiedResults = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "item", maxResults: 5, sortMode: .modifiedDate, foldersOnTop: false)
        )
        XCTAssertEqual(modifiedResults.count, 5)
        XCTAssertEqual(modifiedResults.first?.entry.name, "zzz_item_newest_1450.txt")

        // FileSize across >1024 entries
        let sizeResults = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "item", maxResults: 5, sortMode: .fileSize, foldersOnTop: false)
        )
        XCTAssertEqual(sizeResults.count, 5)
        XCTAssertEqual(sizeResults.first?.entry.name, "zzz_item_largest_1480.txt")

        // FoldersOnTop across >1024 entries
        let folderResults = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "item", maxResults: 5, sortMode: .relevance, foldersOnTop: true)
        )
        XCTAssertEqual(folderResults.count, 5)
        XCTAssertEqual(folderResults.first?.entry.name, "zzz_item_folder_1490")

        // Extension-only query across >1024 entries sorted by modifiedDate
        let extModifiedResults = scorer.score(
            entries: entries,
            query: SearchQuery(rawText: "ext:txt", maxResults: 5, sortMode: .modifiedDate, foldersOnTop: false)
        )
        XCTAssertEqual(extModifiedResults.count, 5)
        XCTAssertEqual(extModifiedResults.first?.entry.name, "zzz_item_newest_1450.txt")
    }

    func testFrecencyStorePersistenceDecayCapEvictionAndClear() throws {
        let frecencyURL = tempDirectory.appendingPathComponent("frecency.json")
        let store = JSONFrecencyStore(fileURL: frecencyURL)
        let t0: TimeInterval = 1_000_000

        // Path normalization merges trailing slash and relative segments
        store.recordOpen(path: "/workspace/docs/../docs/guide.md", at: t0)
        store.recordOpen(path: "/workspace/docs/guide.md", at: t0 + 10)

        // openCount == 2, age == 0 -> 45 * log2(3) * 1.0
        let expectedAtNow = 45.0 * log2(3.0)
        XCTAssertEqual(store.bonus(for: "/workspace/docs/guide.md", now: t0 + 10), expectedAtNow, accuracy: 0.001)

        // Half-life decay after 14 days: decay = 0.5 -> factor = 0.25 + 0.75 * 0.5 = 0.625
        let after14Days = t0 + 10 + 14.0 * 86_400.0
        let expectedAfter14Days = 45.0 * log2(3.0) * (0.25 + 0.75 * 0.5)
        XCTAssertEqual(store.bonus(for: "/workspace/docs/guide.md", now: after14Days), expectedAfter14Days, accuracy: 0.001)

        // Persistence round-trip
        let reloaded = JSONFrecencyStore(fileURL: frecencyURL)
        XCTAssertEqual(reloaded.bonus(for: "/workspace/docs/guide.md", now: t0 + 10), expectedAtNow, accuracy: 0.001)

        // Cap at 180.0 even with huge openCount
        for i in 0..<50 {
            reloaded.recordOpen(path: "/workspace/hot.swift", at: t0 + Double(i))
        }
        XCTAssertEqual(reloaded.bonus(for: "/workspace/hot.swift", now: t0 + 50), 180.0, accuracy: 0.001)

        // Eviction above 500 records removes oldest lastOpenedAt entries
        let evictURL = tempDirectory.appendingPathComponent("evict.json")
        let evictStore = JSONFrecencyStore(fileURL: evictURL)
        for i in 0..<510 {
            evictStore.recordOpen(path: "/files/file_\(i).txt", at: t0 + Double(i))
        }
        let snapshot = evictStore.bonusSnapshot(now: t0 + 600)
        XCTAssertEqual(snapshot.count, 500)
        XCTAssertNil(snapshot["/files/file_0.txt"])
        XCTAssertNil(snapshot["/files/file_9.txt"])
        XCTAssertNotNil(snapshot["/files/file_10.txt"])
        XCTAssertNotNil(snapshot["/files/file_509.txt"])

        // Clear removes all records from memory and disk
        evictStore.clear()
        XCTAssertTrue(evictStore.bonusSnapshot(now: t0 + 600).isEmpty)
        let reloadedAfterClear = JSONFrecencyStore(fileURL: evictURL)
        XCTAssertTrue(reloadedAfterClear.bonusSnapshot(now: t0 + 600).isEmpty)
    }

    func testFrecencyBonusBoostsRelevanceAndExtensionOnlyWithoutBreakingExactMatchTier() {
        let exact = makeEntry(path: "/ws/report", name: "report")
        let subA = makeEntry(path: "/ws/my_report_a.md", name: "my_report_a.md")
        let subB = makeEntry(path: "/ws/my_report_b.md", name: "my_report_b.md")

        let bonuses: [String: Double] = [
            subB.path: 120.0
        ]

        // Relevance: subB overtakes subA thanks to frecency, but exact still ranks #1 (1000 vs ~780)
        let results = scorer.score(
            entries: [exact, subA, subB],
            query: SearchQuery(rawText: "report"),
            frecencyBonuses: bonuses
        )
        XCTAssertEqual(results.map(\.entry.name), ["report", "my_report_b.md", "my_report_a.md"])

        // Extension-only: subB gets bonus over subA
        let extResults = scorer.score(
            entries: [subA, subB],
            query: SearchQuery(rawText: "ext:md"),
            frecencyBonuses: bonuses
        )
        XCTAssertEqual(extResults.map(\.entry.name), ["my_report_b.md", "my_report_a.md"])
        XCTAssertGreaterThan(extResults[0].score, extResults[1].score)
    }

    func testContentScannerAndFileIndexEngineSortAndFrecencyIntegration() async throws {
        let workspace = tempDirectory.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        let olderSmallerURL = workspace.appendingPathComponent("note_a.txt")
        let newerLargerURL = workspace.appendingPathComponent("note_b.txt")

        try Data("alpha needle on line 1\n".utf8).write(to: olderSmallerURL)
        try Data(("header\nheader\nalpha needle on line 3\n" + String(repeating: "x", count: 2_048)).utf8)
            .write(to: newerLargerURL)

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_500_000)
        try FileManager.default.setAttributes([.modificationDate: olderDate], ofItemAtPath: olderSmallerURL.path)
        try FileManager.default.setAttributes([.modificationDate: newerDate], ofItemAtPath: newerLargerURL.path)

        let snapshotURL = tempDirectory.appendingPathComponent("snapshot.json")
        let frecencyURL = tempDirectory.appendingPathComponent("engine-frecency.json")
        let frecencyStore = JSONFrecencyStore(fileURL: frecencyURL)

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: frecencyStore)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: workspace.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        // Content search sorted by fileSize puts larger file first
        let contentBySize = await engine.searchContent(
            SearchQuery(rawText: "alpha needle", sortMode: .fileSize)
        )
        XCTAssertEqual(contentBySize.map(\.entry.name), ["note_b.txt", "note_a.txt"])

        // Content search sorted by modifiedDate puts newer file first
        let contentByDate = await engine.searchContent(
            SearchQuery(rawText: "alpha needle", sortMode: .modifiedDate)
        )
        XCTAssertEqual(contentByDate.map(\.entry.name), ["note_b.txt", "note_a.txt"])

        // Default relevance for "note" puts note_a.txt before note_b.txt (same score, lexicographical tie-break)
        let beforeOpen = await engine.search(SearchQuery(rawText: "note"))
        XCTAssertEqual(beforeOpen.map(\.entry.name), ["note_a.txt", "note_b.txt"])

        // Recording opens for note_b.txt boosts it above note_a.txt in both filename & content relevance search
        await engine.recordFileOpen(path: newerLargerURL.path)
        await engine.recordFileOpen(path: newerLargerURL.path)
        await engine.recordFileOpen(path: newerLargerURL.path)

        let afterOpen = await engine.search(SearchQuery(rawText: "note"))
        XCTAssertEqual(afterOpen.map(\.entry.name), ["note_b.txt", "note_a.txt"])

        let contentAfterOpen = await engine.searchContent(
            SearchQuery(rawText: "alpha needle", sortMode: .relevance)
        )
        XCTAssertEqual(contentAfterOpen.first?.entry.name, "note_b.txt")
    }
}
