import Foundation
import XCTest
@testable import AnythingCore

final class FileIndexEngineTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AnythingEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testFirstLaunchStartsEmptyAndSnapshotReloadsAcrossInstances() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("state/index-snapshot.json")
        let folderA = tempDirectory.appendingPathComponent("FolderA", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try Data("doc".utf8).write(to: folderA.appendingPathComponent("项目需求文档_v2.md"))
        try Data("hidden".utf8).write(to: folderA.appendingPathComponent(".secret.env"))

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let initialCount = await engine1.entryCount()
        XCTAssertEqual(initialCount, 0)
        let emptyResults = await engine1.search(SearchQuery(rawText: "xmxqwd"))
        XCTAssertTrue(emptyResults.isEmpty)

        await engine1.updateConfiguration(
            folders: [IndexedFolder(path: folderA.path)],
            exclusions: ExclusionRules()
        )
        await engine1.rebuildIndex()

        let countAfterRebuild = await engine1.entryCount()
        XCTAssertEqual(countAfterRebuild, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotURL.path))

        // Fresh engine instance loads snapshot immediately without calling rebuildIndex()
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let reloadedCount = await engine2.entryCount()
        XCTAssertEqual(reloadedCount, 2)

        let pinyinHits = await engine2.search(SearchQuery(rawText: "xmxqwd"))
        XCTAssertEqual(pinyinHits.first?.entry.name, "项目需求文档_v2.md")

        let contentHits = await engine2.searchContent(SearchQuery(rawText: "doc", searchContent: true))
        XCTAssertEqual(contentHits.count, 1)
        XCTAssertEqual(contentHits.first?.entry.name, "项目需求文档_v2.md")
        XCTAssertEqual(contentHits.first?.matchKind, .contentMatch)
        XCTAssertEqual(contentHits.first?.matchedSnippet, "doc")
        XCTAssertEqual(contentHits.first?.contentSnippet?.lineNumber, 1)

        let emptyContent = await engine2.searchContent(SearchQuery(rawText: "   ", searchContent: true))
        XCTAssertTrue(emptyContent.isEmpty)

        let missingContent = await engine2.searchContent(SearchQuery(rawText: "nonexistent_content_token", searchContent: true))
        XCTAssertTrue(missingContent.isEmpty)

        // Removing folder immediately clears stale entries
        await engine2.updateConfiguration(folders: [], exclusions: ExclusionRules())
        let clearedCount = await engine2.entryCount()
        XCTAssertEqual(clearedCount, 0)
        let clearedSearch = await engine2.search(SearchQuery(rawText: "xmxqwd"))
        XCTAssertTrue(clearedSearch.isEmpty)
    }

    func testRefreshFolderBothOverloadsAndCloudStorageStructure() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("snapshot.json")
        let localDir = tempDirectory.appendingPathComponent("Local", isDirectory: true)
        let cloudDir = tempDirectory
            .appendingPathComponent("Library/CloudStorage/MockCloud", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloudDir, withIntermediateDirectories: true)

        try Data("a".utf8).write(to: localDir.appendingPathComponent("local_one.txt"))
        try Data("b".utf8).write(to: cloudDir.appendingPathComponent("cloud_one.pdf"))

        let localFolder = IndexedFolder(path: localDir.path)
        let cloudFolder = IndexedFolder(path: cloudDir.path)
        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [localFolder, cloudFolder], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let countBefore = await engine.entryCount()
        XCTAssertEqual(countBefore, 2)

        // Add files to both and refresh individually using both overloads
        try Data("a2".utf8).write(to: localDir.appendingPathComponent("local_two.txt"))
        try Data("b2".utf8).write(to: cloudDir.appendingPathComponent("cloud_two.pdf"))

        await engine.refreshFolder(localFolder)
        let afterLocalRefresh = await engine.search(SearchQuery(rawText: "local_two"))
        XCTAssertEqual(afterLocalRefresh.count, 1)

        await engine.refreshFolder(cloudDir.path)
        let afterCloudRefresh = await engine.search(SearchQuery(rawText: "cloud_two"))
        XCTAssertEqual(afterCloudRefresh.count, 1)

        // Unconfigured folder refresh is a no-op
        let unconfigured = tempDirectory.appendingPathComponent("Unconfigured", isDirectory: true)
        try FileManager.default.createDirectory(at: unconfigured, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: unconfigured.appendingPathComponent("should_not_appear.txt"))
        await engine.refreshFolder(unconfigured.path)
        let unconfiguredSearch = await engine.search(SearchQuery(rawText: "should_not_appear"))
        XCTAssertTrue(unconfiguredSearch.isEmpty)
    }

    func testLiveFSEventsUpdatesIndexOnCreateAndDelete() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("live-snapshot.json")
        let watchedDir = tempDirectory.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        try Data("seed".utf8).write(to: watchedDir.appendingPathComponent("seed.txt"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let createdFile = watchedDir.appendingPathComponent("live_created.md")
        try Data("new file".utf8).write(to: createdFile)

        try await waitUntil(timeout: 4.5) {
            let results = await engine.search(SearchQuery(rawText: "live_created"))
            return results.count == 1
        }

        try FileManager.default.removeItem(at: createdFile)

        try await waitUntil(timeout: 4.5) {
            let results = await engine.search(SearchQuery(rawText: "live_created"))
            return results.isEmpty
        }
    }

    func testEmptyAndWhitespaceIndexedFoldersAreRejectedAndDoNotIndexCWD() async throws {
        XCTAssertEqual(IndexedFolder.normalizePath(""), "")
        XCTAssertEqual(IndexedFolder.normalizePath("   \n\t "), "")

        let emptyFolder = IndexedFolder(path: "")
        XCTAssertEqual(emptyFolder.path, "")
        XCTAssertEqual(emptyFolder.displayName, "")

        let whitespaceFolder = IndexedFolder(path: "   \n ")
        XCTAssertEqual(whitespaceFolder.path, "")
        XCTAssertEqual(whitespaceFolder.displayName, "")

        let decodedEmpty = try JSONDecoder().decode(IndexedFolder.self, from: Data(#"{"path":"   "}"#.utf8))
        XCTAssertEqual(decodedEmpty.path, "")
        XCTAssertEqual(decodedEmpty.displayName, "")

        let snapshotURL = tempDirectory.appendingPathComponent("empty-paths-snapshot.json")
        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [emptyFolder, whitespaceFolder],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let count = await engine.entryCount()
        XCTAssertEqual(count, 0)

        let reloadedSnapshot = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(reloadedSnapshot?.folders, [])
        XCTAssertEqual(reloadedSnapshot?.entries, [])
    }

    func testRemovingEmptyIndexedFolderPersistsAcrossRelaunch() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("empty-folder-removal-snapshot.json")
        let emptyDir = tempDirectory.appendingPathComponent("EmptyPersisted", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine1.updateConfiguration(
            folders: [IndexedFolder(path: emptyDir.path)],
            exclusions: ExclusionRules()
        )
        await engine1.rebuildIndex()

        let initialCount = await engine1.entryCount()
        XCTAssertEqual(initialCount, 0)
        let persistedAfterAdd = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(persistedAfterAdd?.folders.count, 1)

        // Simulate app relaunch with empty persisted folder
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine2.updateConfiguration(folders: [], exclusions: ExclusionRules())

        let persistedAfterRemove = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(persistedAfterRemove?.folders, [])

        // Simulate second relaunch to confirm removed empty folder stays gone
        let engine3 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine3.rebuildIndex()
        let finalCount = await engine3.entryCount()
        XCTAssertEqual(finalCount, 0)
        let persistedFinal = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(persistedFinal?.folders, [])
    }

    func testSearchContentSupportsExtensionFiltersAndHiddenToggle() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("content-integration-snapshot.json")
        let rootDir = tempDirectory.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)

        try Data("integration_needle in swift".utf8).write(to: rootDir.appendingPathComponent("Engine.swift"))
        try Data("integration_needle in markdown".utf8).write(to: rootDir.appendingPathComponent("Notes.md"))
        try Data("integration_needle in hidden".utf8).write(to: rootDir.appendingPathComponent(".secret.txt"))
        try Data("integration_needle in image".utf8).write(to: rootDir.appendingPathComponent("diagram.png"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: rootDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let swiftOnly = await engine.searchContent(
            SearchQuery(rawText: "integration_needle", extensionFilters: ["swift"], searchContent: true)
        )
        XCTAssertEqual(swiftOnly.map(\.entry.name), ["Engine.swift"])

        let inlineMdOnly = await engine.searchContent(
            SearchQuery(rawText: "ext:md integration_needle", searchContent: true)
        )
        XCTAssertEqual(inlineMdOnly.map(\.entry.name), ["Notes.md"])

        let withHidden = await engine.searchContent(
            SearchQuery(rawText: "integration_needle", includeHidden: true, searchContent: true)
        )
        XCTAssertEqual(
            Set(withHidden.map(\.entry.name)),
            ["Engine.swift", "Notes.md", ".secret.txt"]
        )

        // Folders-only kindFilter skips file content scanning completely
        let folderOnlyContent = await engine.searchContent(
            SearchQuery(rawText: "integration_needle", includeHidden: true, searchContent: true, kindFilter: .folders)
        )
        XCTAssertTrue(folderOnlyContent.isEmpty)

        let filesOnlyContent = await engine.searchContent(
            SearchQuery(rawText: "integration_needle", searchContent: true, kindFilter: .files)
        )
        XCTAssertEqual(Set(filesOnlyContent.map(\.entry.name)), ["Engine.swift", "Notes.md"])
    }

    func testSearchRespectsEntryKindFilterForFoldersAndFiles() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("kind-filter-snapshot.json")
        let rootDir = tempDirectory.appendingPathComponent("KindWorkspace", isDirectory: true)
        let subDir = rootDir.appendingPathComponent("项目方案目录", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("项目方案内容".utf8).write(to: subDir.appendingPathComponent("项目方案文档.md"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: rootDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let allHits = await engine.search(SearchQuery(rawText: "xmfa", kindFilter: .all))
        XCTAssertEqual(Set(allHits.map(\.entry.name)), ["项目方案目录", "项目方案文档.md"])

        let folderHits = await engine.search(SearchQuery(rawText: "xmfa", kindFilter: .folders))
        XCTAssertEqual(folderHits.map(\.entry.name), ["项目方案目录"])

        let fileHits = await engine.search(SearchQuery(rawText: "xmfa", kindFilter: .files))
        XCTAssertEqual(fileHits.map(\.entry.name), ["项目方案文档.md"])
    }

    func testAncestorPathExcludedFromPathMatchAcrossScanAndLegacySnapshotBackfill() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("scoped-path-snapshot.json")
        let ancestorRoot = tempDirectory.appendingPathComponent("t2-deep-ancestor", isDirectory: true)
        let driveRoot = ancestorRoot.appendingPathComponent("Library/CloudStorage/Drive", isDirectory: true)
        let nestedDir = driveRoot.appendingPathComponent("d1/d2", isDirectory: true)
        let sourcesDir = driveRoot.appendingPathComponent("Sources/Network", isDirectory: true)

        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: nestedDir.appendingPathComponent("deep.md"))
        try Data("api".utf8).write(to: sourcesDir.appendingPathComponent("APIClient.swift"))

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine1.updateConfiguration(
            folders: [IndexedFolder(path: driveRoot.path)],
            exclusions: ExclusionRules()
        )
        await engine1.rebuildIndex()

        // Ancestor substrings ("deep", "ancestor", "cloudstorage", "drive") must NOT falsely match d1/d2
        let deepHits = await engine1.search(SearchQuery(rawText: "deep"))
        XCTAssertEqual(deepHits.map(\.entry.name), ["deep.md"])

        let ancestorHits = await engine1.search(SearchQuery(rawText: "ancestor"))
        XCTAssertTrue(ancestorHits.isEmpty)

        let cloudHits = await engine1.search(SearchQuery(rawText: "cloudstorage"))
        XCTAssertTrue(cloudHits.isEmpty)

        // Intra-root subpath must still match via .pathMatch
        let intraHits = await engine1.search(SearchQuery(rawText: "network/api"))
        XCTAssertEqual(intraHits.map(\.entry.name), ["APIClient.swift"])
        XCTAssertEqual(intraHits.first?.matchKind, .pathMatch)

        // Reloading persisted snapshot preserves relativePathLower
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let reloadedDeepHits = await engine2.search(SearchQuery(rawText: "deep"))
        XCTAssertEqual(reloadedDeepHits.map(\.entry.name), ["deep.md"])
        let reloadedIntraHits = await engine2.search(SearchQuery(rawText: "network/api"))
        XCTAssertEqual(reloadedIntraHits.map(\.entry.name), ["APIClient.swift"])
        XCTAssertEqual(reloadedIntraHits.first?.matchKind, .pathMatch)

        // Legacy v1 snapshot is discarded on load (schemaVersion 2 is required)
        let legacySnapshotURL = tempDirectory.appendingPathComponent("legacy-v1-snapshot.json")
        let legacyV1JSON = """
        {
          "schemaVersion": 1,
          "folders": [],
          "exclusions": {
            "excludedFolders": [],
            "excludedFilenames": [],
            "excludedKeywords": []
          },
          "entries": [],
          "savedAt": 754321000.0
        }
        """
        try Data(legacyV1JSON.utf8).write(to: legacySnapshotURL)

        let legacyEngine = FileIndexEngine(snapshotURL: legacySnapshotURL, frecencyStore: nil)
        let legacyCount = await legacyEngine.entryCount()
        XCTAssertEqual(legacyCount, 0)
    }

    func testOverlappingRebuildIndexDoesNotOverwriteConcurrentRefreshFolder() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("overlap-race-snapshot.json")
        let bigFolderA = tempDirectory.appendingPathComponent("BigFolderA", isDirectory: true)
        let smallFolderB = tempDirectory.appendingPathComponent("SmallFolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: bigFolderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: smallFolderB, withIntermediateDirectories: true)

        for idx in 0..<2500 {
            let fileURL = bigFolderA.appendingPathComponent("bulk_item_\(idx).txt")
            try Data("bulk".utf8).write(to: fileURL)
        }
        try Data("seed".utf8).write(to: smallFolderB.appendingPathComponent("b_seed.txt"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [
                IndexedFolder(path: bigFolderA.path),
                IndexedFolder(path: smallFolderB.path)
            ],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        for iteration in 0..<6 {
            let liveName = "b_live_\(iteration).txt"
            let liveURL = smallFolderB.appendingPathComponent(liveName)

            let rebuildTask = Task {
                await engine.rebuildIndex()
            }
            try await Task.sleep(for: .milliseconds(5))
            try Data("live \(iteration)".utf8).write(to: liveURL)
            await engine.refreshFolder(smallFolderB.path)
            await rebuildTask.value

            let hits = await engine.search(SearchQuery(rawText: liveName))
            XCTAssertEqual(
                hits.map(\.entry.name),
                [liveName],
                "Overlapping rebuildIndex() lost concurrent refreshFolder() entry \(liveName) on iteration \(iteration)"
            )
        }
    }

    func testUpdateConfigurationImmediatelyFiltersNewlyExcludedEntriesWithoutRebuild() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("exclusion-update-snapshot.json")
        let ancestorSecret = tempDirectory.appendingPathComponent("my_secret_workspace", isDirectory: true)
        let rootDir = ancestorSecret.appendingPathComponent("ProjectRoot", isDirectory: true)
        let generatedDir = rootDir.appendingPathComponent("src/generated", isDirectory: true)
        try FileManager.default.createDirectory(at: generatedDir, withIntermediateDirectories: true)

        try Data("keep".utf8).write(to: rootDir.appendingPathComponent("keep_notes.md"))
        try Data("secret".utf8).write(to: rootDir.appendingPathComponent("top_secret_plan.md"))
        try Data("gen".utf8).write(to: generatedDir.appendingPathComponent("schema.swift"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let folder = IndexedFolder(path: rootDir.path)
        await engine.updateConfiguration(folders: [folder], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let beforeCount = await engine.entryCount()
        XCTAssertEqual(beforeCount, 5) // src, src/generated, schema.swift, keep_notes.md, top_secret_plan.md

        // Tighten exclusions WITHOUT calling rebuildIndex()
        let updatedExclusions = ExclusionRules(
            excludedFolders: ["src/generated"],
            excludedFilenames: ["*.tmp"],
            excludedKeywords: ["secret"]
        )
        await engine.updateConfiguration(folders: [folder], exclusions: updatedExclusions)

        let secretHits = await engine.search(SearchQuery(rawText: "top_secret_plan"))
        XCTAssertTrue(secretHits.isEmpty, "Newly excluded keyword file should disappear immediately")

        let generatedHits = await engine.search(SearchQuery(rawText: "schema.swift"))
        XCTAssertTrue(generatedHits.isEmpty, "Newly excluded subfolder file should disappear immediately")

        // Ancestor folder above root ("my_secret_workspace") must NOT exclude keep_notes.md
        let keptHits = await engine.search(SearchQuery(rawText: "keep_notes"))
        XCTAssertEqual(keptHits.map(\.entry.name), ["keep_notes.md"])

        let afterCount = await engine.entryCount()
        XCTAssertEqual(afterCount, 2) // src, keep_notes.md
    }

    func testCancelledRebuildAndRefreshDoNotTruncateIndexOrSnapshot() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("cancel-guard-snapshot.json")
        let bulkDir = tempDirectory.appendingPathComponent("BulkCancel", isDirectory: true)
        try FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)

        for idx in 0..<2500 {
            try Data("x".utf8).write(to: bulkDir.appendingPathComponent("cancel_item_\(idx).txt"))
        }

        let folder = IndexedFolder(path: bulkDir.path)
        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [folder], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let fullCount = await engine.entryCount()
        XCTAssertEqual(fullCount, 2500)

        // Cancel rebuildIndex() mid-scan
        let cancelledRebuild = Task {
            await engine.rebuildIndex()
        }
        try await Task.sleep(for: .milliseconds(2))
        cancelledRebuild.cancel()
        await cancelledRebuild.value

        let countAfterCancelledRebuild = await engine.entryCount()
        XCTAssertEqual(countAfterCancelledRebuild, 2500)
        let persistedAfterCancelledRebuild = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(persistedAfterCancelledRebuild?.entries.count, 2500)

        // Cancel refreshFolder(_:) mid-scan
        let cancelledRefresh = Task {
            await engine.refreshFolder(folder.path)
        }
        try await Task.sleep(for: .milliseconds(2))
        cancelledRefresh.cancel()
        await cancelledRefresh.value

        let countAfterCancelledRefresh = await engine.entryCount()
        XCTAssertEqual(countAfterCancelledRefresh, 2500)
        let persistedAfterCancelledRefresh = try IndexSnapshotStore(snapshotURL: snapshotURL).load()
        XCTAssertEqual(persistedAfterCancelledRefresh?.entries.count, 2500)
    }

    func testNoOpUpdateConfigurationDoesNotCancelActiveRebuildIndex() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("noop-config-snapshot.json")
        let bulkDir = tempDirectory.appendingPathComponent("NoOpConfig", isDirectory: true)
        try FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)

        for idx in 0..<2500 {
            try Data("x".utf8).write(to: bulkDir.appendingPathComponent("noop_item_\(idx).txt"))
        }

        let folder = IndexedFolder(path: bulkDir.path)
        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(folders: [folder], exclusions: ExclusionRules())

        let rebuildTask = Task {
            await engine.rebuildIndex()
        }
        try await Task.sleep(for: .milliseconds(2))
        await engine.updateConfiguration(folders: [folder], exclusions: ExclusionRules())
        await engine.updateConfiguration(folders: [IndexedFolder(path: bulkDir.path)], exclusions: ExclusionRules())
        await rebuildTask.value

        let finalCount = await engine.entryCount()
        XCTAssertEqual(finalCount, 2500)
    }

    func testNestedOverlappingFoldersPreserveChildEntriesAfterSnapshotReloadAndParentRemoval() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("nested-folders-snapshot.json")
        let parentDir = tempDirectory.appendingPathComponent("ParentRoot", isDirectory: true)
        let childDir = parentDir.appendingPathComponent("SubRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: childDir, withIntermediateDirectories: true)

        try Data("p".utf8).write(to: parentDir.appendingPathComponent("parent_only.txt"))
        try Data("s".utf8).write(to: childDir.appendingPathComponent("sub_only.txt"))

        let parentFolder = IndexedFolder(path: parentDir.path)
        let childFolder = IndexedFolder(path: childDir.path)

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine1.updateConfiguration(folders: [parentFolder, childFolder], exclusions: ExclusionRules())
        await engine1.rebuildIndex()
        let initialCount = await engine1.entryCount()
        XCTAssertEqual(initialCount, 3) // SubRoot, parent_only.txt, sub_only.txt

        // Relaunch from snapshot, then remove parentFolder keeping childFolder WITHOUT calling rebuildIndex()
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let reloadedCount = await engine2.entryCount()
        XCTAssertEqual(reloadedCount, 3)

        await engine2.updateConfiguration(folders: [childFolder], exclusions: ExclusionRules())

        let remainingCount = await engine2.entryCount()
        XCTAssertEqual(remainingCount, 1)
        let childHits = await engine2.search(SearchQuery(rawText: "sub_only"))
        XCTAssertEqual(childHits.map(\.entry.name), ["sub_only.txt"])

        let parentHits = await engine2.search(SearchQuery(rawText: "parent_only"))
        XCTAssertTrue(parentHits.isEmpty)
    }

    func testExcludedFolderChurnAndSelfSnapshotWritesDoNotTriggerRescans() async throws {
        let watchedDir = tempDirectory.appendingPathComponent("WatchedProject", isDirectory: true)
        let gitDir = watchedDir.appendingPathComponent(".git", isDirectory: true)
        let nodeModulesDir = watchedDir.appendingPathComponent("node_modules/dep", isDirectory: true)
        let snapshotURL = watchedDir.appendingPathComponent("index-snapshot.json")

        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
        try Data("seed".utf8).write(to: watchedDir.appendingPathComponent("app.swift"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules(
                excludedFolders: [".git", "node_modules"],
                excludedFilenames: ["index-snapshot.json"]
            )
        )
        await engine.rebuildIndex()

        // Allow any initial FSEvents from setup to settle
        try await Task.sleep(for: .milliseconds(500))
        let baselineMetrics = await engine.debugMetrics()
        let baselineCount = await engine.entryCount()
        XCTAssertEqual(baselineCount, 1) // app.swift only

        // Heavy churn inside excluded directories + rewriting snapshot file directly inside watched root
        for i in 0..<25 {
            try Data("git-obj-\(i)".utf8).write(to: gitDir.appendingPathComponent("obj_\(i)"))
            try Data("js-\(i)".utf8).write(to: nodeModulesDir.appendingPathComponent("mod_\(i).js"))
        }
        try IndexSnapshotStore(snapshotURL: snapshotURL).save(
            IndexSnapshot(
                folders: [IndexedFolder(path: watchedDir.path)],
                exclusions: ExclusionRules(excludedFolders: [".git", "node_modules"], excludedFilenames: ["index-snapshot.json"]),
                entriesByFolder: [:]
            )
        )

        try await Task.sleep(for: .milliseconds(700))

        let afterMetrics = await engine.debugMetrics()
        let afterCount = await engine.entryCount()
        XCTAssertEqual(afterMetrics.fullScanCount, baselineMetrics.fullScanCount)
        XCTAssertEqual(afterMetrics.incrementalReconcileCount, baselineMetrics.incrementalReconcileCount)
        XCTAssertEqual(afterCount, baselineCount)
    }

    func testIncrementalFSEventsHandlesCreateModifyDeleteNestedAndHiddenDirectories() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("incremental-snapshot.json")
        let watchedDir = tempDirectory.appendingPathComponent("IncrementalRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        try Data("seed".utf8).write(to: watchedDir.appendingPathComponent("seed.txt"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let metricsAfterRebuild = await engine.debugMetrics()
        XCTAssertEqual(metricsAfterRebuild.fullScanCount, 1)

        // 1. Create file
        let noteURL = watchedDir.appendingPathComponent("live_note.md")
        try Data("v1".utf8).write(to: noteURL)
        try await waitUntil(timeout: 4.5) {
            let hits = await engine.search(SearchQuery(rawText: "live_note.md"))
            return hits.first?.entry.size == 2
        }

        // 2. Modify file (size updates)
        try Data("version-two-longer-payload".utf8).write(to: noteURL)
        try await waitUntil(timeout: 4.5) {
            let hits = await engine.search(SearchQuery(rawText: "live_note.md"))
            return hits.first?.entry.size == 26
        }

        // 3. Create nested directory + visible child + hidden directory with child
        let nestedDir = watchedDir.appendingPathComponent("feature/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: nestedDir.appendingPathComponent("nested_item.swift"))

        let hiddenDir = watchedDir.appendingPathComponent(".hidden_box", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: hiddenDir.appendingPathComponent("inside_hidden.txt"))

        try await waitUntil(timeout: 4.5) {
            let nestedHits = await engine.search(SearchQuery(rawText: "nested_item.swift"))
            let hiddenHits = await engine.search(SearchQuery(rawText: "inside_hidden.txt", includeHidden: true))
            return nestedHits.count == 1 && hiddenHits.first?.entry.isHidden == true
        }
        // Hidden descendant must NOT appear when includeHidden == false
        let hiddenExcluded = await engine.search(SearchQuery(rawText: "inside_hidden.txt", includeHidden: false))
        XCTAssertTrue(hiddenExcluded.isEmpty)

        // 4. Delete single file and delete entire nested directory tree
        try FileManager.default.removeItem(at: noteURL)
        try FileManager.default.removeItem(at: watchedDir.appendingPathComponent("feature", isDirectory: true))

        try await waitUntil(timeout: 4.5) {
            let noteHits = await engine.search(SearchQuery(rawText: "live_note.md"))
            let nestedHits = await engine.search(SearchQuery(rawText: "nested_item.swift"))
            let featureHits = await engine.search(SearchQuery(rawText: "feature"))
            return noteHits.isEmpty && nestedHits.isEmpty && featureHits.isEmpty
        }

        let finalMetrics = await engine.debugMetrics()
        XCTAssertEqual(finalMetrics.fullScanCount, 1, "Incremental FSEvents should not trigger full folder rescans")
        XCTAssertGreaterThan(finalMetrics.incrementalReconcileCount, 0)
    }

    func testBurstMutationsStayExactAndConcurrentRefreshStormIsSingleFlightCoalesced() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("storm-snapshot.json")
        let watchedDir = tempDirectory.appendingPathComponent("StormRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)

        for idx in 0..<800 {
            try Data("seed-\(idx)".utf8).write(to: watchedDir.appendingPathComponent("seed_\(idx).txt"))
        }

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()
        let initialCount = await engine.entryCount()
        XCTAssertEqual(initialCount, 800)

        // Launch 20 concurrent refreshFolder calls against the same folder -> single-flight must coalesce them
        let baselineScans = await engine.debugMetrics().fullScanCount
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await engine.refreshFolder(watchedDir.path)
                }
            }
        }

        let stormMetrics = await engine.debugMetrics()
        XCTAssertLessThanOrEqual(
            stormMetrics.maxConcurrentScansPerFolder,
            1,
            "At most one full scan may run concurrently per folder"
        )
        let scansExecutedDuringStorm = stormMetrics.fullScanCount - baselineScans
        XCTAssertLessThan(
            scansExecutedDuringStorm,
            10,
            "20 concurrent refreshFolder calls should coalesce; executed \(scansExecutedDuringStorm)"
        )

        // Burst of create, modify, and delete operations via FSEvents -> exact final count, zero duplicates or stale items
        for i in 0..<20 {
            let prefix = (i % 2 == 0) ? "burst_keep" : "burst_drop"
            let fileURL = watchedDir.appendingPathComponent("\(prefix)_\(String(format: "%02d", i)).md")
            try Data("initial-\(i)".utf8).write(to: fileURL)
            if i % 2 == 0 {
                try Data("updated-content-\(i)".utf8).write(to: fileURL)
            } else {
                try FileManager.default.removeItem(at: fileURL)
            }
        }

        try await waitUntil(timeout: 5.0) {
            let count = await engine.entryCount()
            guard count == 810 else { return false }
            let keepHits = await engine.search(SearchQuery(rawText: "burst_keep", maxResults: 50))
            let dropHits = await engine.search(SearchQuery(rawText: "burst_drop", maxResults: 50))
            return keepHits.count == 10 && dropHits.isEmpty
        }

        let finalCount = await engine.entryCount()
        let keepHits = await engine.search(SearchQuery(rawText: "burst_keep", maxResults: 50))
        let dropHits = await engine.search(SearchQuery(rawText: "burst_drop", maxResults: 50))
        let expectedKeepNames = Set((0..<20).filter { $0 % 2 == 0 }.map { "burst_keep_\(String(format: "%02d", $0)).md" })
        XCTAssertEqual(finalCount, 810)
        XCTAssertEqual(keepHits.count, 10)
        XCTAssertEqual(Set(keepHits.map(\.entry.name)), expectedKeepNames)
        XCTAssertTrue(dropHits.isEmpty)
        XCTAssertTrue(keepHits.allSatisfy { $0.entry.size >= UInt64("updated-content-0".utf8.count) })
    }

    func testUnchangedFullScanSkipsRedundantSnapshotWrite() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("unchanged-skip-snapshot.json")
        let watchedDir = tempDirectory.appendingPathComponent("StaticFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: watchedDir.appendingPathComponent("alpha.swift"))
        try Data("beta".utf8).write(to: watchedDir.appendingPathComponent("项目文档.md"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let baselineMetrics = await engine.debugMetrics()
        XCTAssertGreaterThan(baselineMetrics.snapshotSaveCount, 0)
        XCTAssertFalse(baselineMetrics.hasPendingSnapshotSave)

        // Second rebuildIndex and refreshFolder with zero disk changes must NOT rewrite snapshot
        await engine.rebuildIndex()
        await engine.refreshFolder(watchedDir.path)

        let afterUnchangedMetrics = await engine.debugMetrics()
        XCTAssertEqual(
            afterUnchangedMetrics.snapshotSaveCount,
            baselineMetrics.snapshotSaveCount,
            "Unchanged full scans must not trigger redundant snapshot disk writes"
        )
        XCTAssertFalse(afterUnchangedMetrics.hasPendingSnapshotSave)

        // Actual file addition DOES persist immediately on refreshFolder
        try Data("gamma".utf8).write(to: watchedDir.appendingPathComponent("gamma.txt"))
        await engine.refreshFolder(watchedDir.path)
        let afterMutationMetrics = await engine.debugMetrics()
        XCTAssertEqual(afterMutationMetrics.snapshotSaveCount, baselineMetrics.snapshotSaveCount + 1)
    }

    func testFSEventsDefersSnapshotWriteUntilFlushPendingSnapshot() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("deferred-flush-snapshot.json")
        let watchedDir = tempDirectory.appendingPathComponent("DeferredWatch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        try Data("seed".utf8).write(to: watchedDir.appendingPathComponent("seed.txt"))

        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchedDir.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()
        let savesBeforeEvent = await engine.debugMetrics().snapshotSaveCount

        let liveFile = watchedDir.appendingPathComponent("flushed_on_exit.md")
        try Data("live change".utf8).write(to: liveFile)

        try await waitUntil(timeout: 4.5) {
            let hits = await engine.search(SearchQuery(rawText: "flushed_on_exit"))
            return hits.count == 1
        }

        // With 300s debounce, snapshot must remain pending and not immediately written
        try await Task.sleep(for: .milliseconds(150))
        let pendingMetrics = await engine.debugMetrics()
        XCTAssertTrue(pendingMetrics.hasPendingSnapshotSave)
        XCTAssertEqual(pendingMetrics.snapshotSaveCount, savesBeforeEvent)

        // Flushing synchronously (like applicationWillTerminate) persists immediately
        engine.flushPendingSnapshotSync(timeout: 3.0)

        let afterFlushMetrics = await engine.debugMetrics()
        XCTAssertFalse(afterFlushMetrics.hasPendingSnapshotSave)
        XCTAssertEqual(afterFlushMetrics.snapshotSaveCount, savesBeforeEvent + 1)

        // Fresh engine reloads the flushed FSEvents change directly from snapshot
        let reloadedEngine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let reloadedHits = await reloadedEngine.search(SearchQuery(rawText: "flushed_on_exit"))
        XCTAssertEqual(reloadedHits.map(\.entry.name), ["flushed_on_exit.md"])
    }

    func testMultiNonOverlappingBucketsZeroCopySearchContentAndHasMatchingSnapshot() async throws {
        let snapshotURL = tempDirectory.appendingPathComponent("multi-bucket-snapshot.json")
        let dirA = tempDirectory.appendingPathComponent("BucketA", isDirectory: true)
        let dirB = tempDirectory.appendingPathComponent("BucketB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        try Data("shared_token in bucket A".utf8).write(to: dirA.appendingPathComponent("alpha_a.swift"))
        try Data("shared_token in bucket B".utf8).write(to: dirB.appendingPathComponent("alpha_b.md"))
        try Data("chinese doc".utf8).write(to: dirB.appendingPathComponent("方案设计.md"))

        let folderA = IndexedFolder(path: dirA.path)
        let folderB = IndexedFolder(path: dirB.path)
        let exclusions = ExclusionRules(excludedFolders: [".git"])

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let matchBeforeBuild = await engine1.hasMatchingSnapshot(for: [folderA, folderB], exclusions: exclusions)
        XCTAssertFalse(matchBeforeBuild)

        await engine1.updateConfiguration(folders: [folderA, folderB], exclusions: exclusions)
        await engine1.rebuildIndex()

        let count1 = await engine1.entryCount()
        XCTAssertEqual(count1, 3)

        let nameHits = await engine1.search(SearchQuery(rawText: "alpha"))
        XCTAssertEqual(Set(nameHits.map(\.entry.name)), ["alpha_a.swift", "alpha_b.md"])

        let contentHits = await engine1.searchContent(SearchQuery(rawText: "shared_token", searchContent: true))
        XCTAssertEqual(Set(contentHits.map(\.entry.name)), ["alpha_a.swift", "alpha_b.md"])

        // Reload in fresh engine: hasMatchingSnapshot returns true for exact config, false for mismatched config
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let exactMatch = await engine2.hasMatchingSnapshot(for: [folderA, folderB], exclusions: exclusions)
        XCTAssertTrue(exactMatch)

        let folderMismatch = await engine2.hasMatchingSnapshot(for: [folderA], exclusions: exclusions)
        XCTAssertFalse(folderMismatch)

        let exclusionMismatch = await engine2.hasMatchingSnapshot(for: [folderA, folderB], exclusions: ExclusionRules())
        XCTAssertFalse(exclusionMismatch)

        // Updating exclusions offline invalidates synced exclusions until rebuildIndex() completes
        await engine2.updateConfiguration(folders: [folderA, folderB], exclusions: ExclusionRules())
        let matchAfterExclusionChange = await engine2.hasMatchingSnapshot(
            for: [folderA, folderB],
            exclusions: ExclusionRules()
        )
        XCTAssertFalse(matchAfterExclusionChange)

        await engine2.rebuildIndex()
        let matchAfterRebuild = await engine2.hasMatchingSnapshot(
            for: [folderA, folderB],
            exclusions: ExclusionRules()
        )
        XCTAssertTrue(matchAfterRebuild)
    }

    private func waitUntil(timeout: TimeInterval, condition: @Sendable () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(75))
        }
        XCTFail("Timed out waiting for FileIndexEngine condition")
    }
}
