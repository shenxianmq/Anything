import AppKit
import AnythingCore
import Foundation
import Testing
@testable import AnythingUI

private final class StubFileIndexEngine: FileIndexManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [FileEntry]
    private var contentResultsByQuery: [String: [SearchResult]]
    private var contentDelayNs: UInt64
    private var startedContentQueries: [String] = []
    private var observedCancellation = false
    private var openedPaths: [String] = []

    init(
        entries: [FileEntry],
        contentResultsByQuery: [String: [SearchResult]] = [:],
        contentDelayNs: UInt64 = 0
    ) {
        self.entries = entries
        self.contentResultsByQuery = contentResultsByQuery
        self.contentDelayNs = contentDelayNs
    }

    var didObserveContentCancellation: Bool {
        lock.withLock { observedCancellation }
    }

    var recordedOpenPaths: [String] {
        lock.withLock { openedPaths }
    }

    func hasStartedContentSearch(for query: String) -> Bool {
        lock.withLock { startedContentQueries.contains(query) }
    }

    func updateConfiguration(folders: [IndexedFolder], exclusions: ExclusionRules) async {}
    func rebuildIndex() async {}
    func refreshFolder(_ folder: IndexedFolder) async {}
    func recordFileOpen(path: String) async {
        lock.withLock { openedPaths.append(path) }
    }

    func search(_ query: SearchQuery) async -> [SearchResult] {
        let snapshot = lock.withLock { entries }
        return SearchScorer().score(entries: snapshot, query: query)
    }

    func searchContent(_ query: SearchQuery) async -> [SearchResult] {
        let key = query.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { startedContentQueries.append(key) }

        let delay = lock.withLock { contentDelayNs }
        if delay > 0 {
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                lock.withLock { observedCancellation = true }
                return []
            }
        }
        if Task.isCancelled {
            lock.withLock { observedCancellation = true }
            return []
        }

        return lock.withLock { contentResultsByQuery[key] ?? [] }
    }

    func entryCount() async -> Int {
        lock.withLock { entries.count }
    }
}

@Suite("SearchViewModel Tests")
struct SearchViewModelTests {
    @MainActor
    private func makeIsolatedSettingsStore(tempDir: URL) -> JSONSettingsStore {
        JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
    }

    @MainActor
    @Test("SearchViewModel performs filename, pinyin, extension, and hidden-file filtering")
    func searchFilteringAndPinyinWork() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let swiftFile = FileEntry(
            path: tempDir.appendingPathComponent("SearchEngine.swift").path,
            name: "SearchEngine.swift",
            isHidden: false
        )
        let chineseFile = FileEntry(
            path: tempDir.appendingPathComponent("项目周报.md").path,
            name: "项目周报.md",
            pinyinInitials: "xmzb",
            pinyinFull: "xiangmuzhoubao",
            isHidden: false
        )
        let hiddenFile = FileEntry(
            path: tempDir.appendingPathComponent(".secret_notes.txt").path,
            name: ".secret_notes.txt",
            isHidden: true
        )

        let engine = StubFileIndexEngine(entries: [swiftFile, chineseFile, hiddenFile])
        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )

        // Pinyin initials match
        viewModel.queryText = "xmzb"
        await viewModel.performSearch()
        #expect(viewModel.results.count == 1)
        #expect(viewModel.results.first?.entry.name == "项目周报.md")
        #expect(viewModel.results.first?.matchKind == .pinyinInitials)

        // Extension filter without text
        viewModel.queryText = ""
        viewModel.extensionFilters = ["swift"]
        await viewModel.performSearch()
        #expect(viewModel.results.count == 1)
        #expect(viewModel.results.first?.entry.name == "SearchEngine.swift")

        // Hidden file toggle
        viewModel.extensionFilters = []
        viewModel.queryText = "secret"
        viewModel.includeHidden = false
        await viewModel.performSearch()
        #expect(viewModel.results.isEmpty)

        viewModel.includeHidden = true
        await viewModel.performSearch()
        #expect(viewModel.results.count == 1)
        #expect(viewModel.results.first?.entry.name == ".secret_notes.txt")
    }

    @MainActor
    @Test("Keyboard navigation, open, reveal, and copySelectedPath behave accurately")
    func keyboardNavigationAndActionsWork() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMActions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let alpha = FileEntry(path: tempDir.appendingPathComponent("alpha.txt").path, name: "alpha.txt")
        let alphaTwo = FileEntry(path: tempDir.appendingPathComponent("alpha_two.txt").path, name: "alpha_two.txt")
        let engine = StubFileIndexEngine(entries: [alpha, alphaTwo])

        var openedURLs: [URL] = []
        var revealedURLs: [URL] = []
        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir),
            openHandler: { openedURLs.append($0) },
            revealHandler: { revealedURLs.append($0) }
        )

        viewModel.queryText = "alpha"
        await viewModel.performSearch()
        #expect(viewModel.results.count == 2)
        #expect(viewModel.selectedIndex == 0)

        // Clamp at top
        viewModel.moveSelectionUp()
        #expect(viewModel.selectedIndex == 0)

        // Move down and clamp at bottom
        viewModel.moveSelectionDown()
        #expect(viewModel.selectedIndex == 1)
        viewModel.moveSelectionDown()
        #expect(viewModel.selectedIndex == 1)

        let secondURL = try #require(viewModel.selectedPreviewURL)
        #expect(secondURL.path == viewModel.results[1].entry.path)

        viewModel.openSelected()
        viewModel.revealSelectedInFinder()
        #expect(openedURLs == [secondURL])
        #expect(revealedURLs == [secondURL])

        viewModel.copySelectedPath()
        let copied = NSPasteboard.general.string(forType: .string)
        #expect(copied == secondURL.path)
    }

    @MainActor
    @Test("Content search merges snippets and cancels stale generation")
    func contentSearchAndGenerationGuard() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMContent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let docEntry = FileEntry(path: tempDir.appendingPathComponent("guide.md").path, name: "guide.md")
        let staleEntry = FileEntry(path: tempDir.appendingPathComponent("stale.md").path, name: "stale.md")

        let contentHit = SearchResult(
            entry: docEntry,
            score: 700,
            matchedSnippet: "needle inside markdown",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 12, snippet: "needle inside markdown")
        )
        let staleHit = SearchResult(
            entry: staleEntry,
            score: 700,
            matchedSnippet: "old query match",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 3, snippet: "old query match")
        )

        let engine = StubFileIndexEngine(
            entries: [docEntry, staleEntry],
            contentResultsByQuery: [
                "old": [staleHit],
                "needle": [contentHit]
            ],
            contentDelayNs: 80_000_000
        )

        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )
        viewModel.searchContent = true

        // Start a slow search, then immediately supersede it.
        viewModel.queryText = "old"
        let firstTask = Task { @MainActor in
            await viewModel.performSearch()
        }
        try await Task.sleep(nanoseconds: 10_000_000)

        viewModel.queryText = "needle"
        await viewModel.performSearch()
        await firstTask.value

        #expect(viewModel.results.count == 1)
        #expect(viewModel.results.first?.entry.name == "guide.md")
        #expect(viewModel.results.first?.contentSnippet?.lineNumber == 12)
    }

    @MainActor
    @Test("Cancelled-before-start performSearch task does not invalidate newer active search")
    func cancelledBeforeStartPerformSearchDoesNotInvalidateNewerSearch() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMCancelRace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bulkEntry = FileEntry(path: tempDir.appendingPathComponent("bulk_notes.txt").path, name: "bulk_notes.txt")
        let finalEntry = FileEntry(path: tempDir.appendingPathComponent("final_match.md").path, name: "final_match.md")

        let bulkHit = SearchResult(
            entry: bulkEntry,
            score: 700,
            matchedSnippet: "bulk filler text",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "bulk filler text")
        )
        let finalHit = SearchResult(
            entry: finalEntry,
            score: 700,
            matchedSnippet: "LATEST_FILTER_SENTINEL",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "LATEST_FILTER_SENTINEL")
        )

        let engine = StubFileIndexEngine(
            entries: [bulkEntry, finalEntry],
            contentResultsByQuery: [
                "bulk": [bulkHit],
                "LATEST_FILTER_SENTINEL": [finalHit]
            ],
            contentDelayNs: 20_000_000
        )

        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )
        viewModel.searchContent = true
        viewModel.queryText = "bulk"

        // Enqueue a search task and cancel it before @MainActor yields, racing against a new search.
        let firstTask = Task { await viewModel.performSearch() }
        viewModel.extensionFilters = ["md"]
        viewModel.queryText = "LATEST_FILTER_SENTINEL"
        firstTask.cancel()

        await viewModel.performSearch()
        await firstTask.value

        #expect(viewModel.results.map(\.entry.name) == ["final_match.md"])
        #expect(viewModel.isSearching == false)
    }

    @MainActor
    @Test("Clearing queryText with searchContent in-flight immediately resets results and isSearching")
    func clearingQueryTextClearsInFlightContentSearchSynchronously() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMImmediateClear-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let reportEntry = FileEntry(path: tempDir.appendingPathComponent("alpha_report.md").path, name: "alpha_report.md")
        let contentHit = SearchResult(
            entry: reportEntry,
            score: 800,
            matchedSnippet: "alpha content",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "alpha content")
        )

        let engine = StubFileIndexEngine(
            entries: [reportEntry],
            contentResultsByQuery: ["alpha": [contentHit]],
            contentDelayNs: 180_000_000
        )

        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )
        var selectionCallbacks: [URL?] = []
        viewModel.onSelectionChange = { selectionCallbacks.append($0) }

        viewModel.searchContent = true
        viewModel.queryText = "alpha"

        let inFlightTask = Task { @MainActor in
            await viewModel.performSearch()
        }

        // Wait briefly until filename phase populates results and content scan is mid-flight
        for _ in 0..<50 {
            if viewModel.isSearching && !viewModel.results.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(viewModel.isSearching == true)
        #expect(viewModel.results.count == 1)

        // Clearing queryText via property didSet must clear synchronously without waiting 120ms
        viewModel.queryText = ""
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.selectedIndex == 0)
        #expect(viewModel.selectedPreviewURL == nil)
        #expect(viewModel.isSearching == false)
        #expect(selectionCallbacks.last == .some(nil))

        // Even after the old in-flight task finishes, results remain cleared
        await inFlightTask.value
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.isSearching == false)
    }

    @MainActor
    @Test("Superseding an in-flight performSearch cancels its ContentScanner task and comma extensions split cleanly")
    func directPerformSearchCancellationAndCommaSeparatedExtensions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMDirectCancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let swiftFile = FileEntry(path: tempDir.appendingPathComponent("alpha.swift").path, name: "alpha.swift")
        let mdFile = FileEntry(path: tempDir.appendingPathComponent("alpha.md").path, name: "alpha.md")
        let txtFile = FileEntry(path: tempDir.appendingPathComponent("alpha.txt").path, name: "alpha.txt")

        let slowHit = SearchResult(
            entry: txtFile,
            score: 700,
            matchedSnippet: "slow_first match",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "slow_first match")
        )
        let fastHit = SearchResult(
            entry: mdFile,
            score: 800,
            matchedSnippet: "fast_second match",
            matchKind: .contentMatch,
            contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "fast_second match")
        )

        let engine = StubFileIndexEngine(
            entries: [swiftFile, mdFile, txtFile],
            contentResultsByQuery: [
                "slow_first": [slowHit],
                "fast_second": [fastHit]
            ],
            contentDelayNs: 250_000_000
        )

        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )

        // Comma-separated extension filters normalize and split individually
        viewModel.addExtensionFilter(".swift, md")
        #expect(viewModel.extensionFilters == ["swift", "md"])
        viewModel.addExtensionFilter("swift, .JSON ")
        #expect(viewModel.extensionFilters == ["swift", "md", "json"])
        viewModel.toggleExtensionFilter("md, txt")
        #expect(viewModel.extensionFilters == ["swift", "json", "txt"])
        viewModel.removeExtensionFilter("json, .txt")
        #expect(viewModel.extensionFilters == ["swift"])
        viewModel.clearExtensionFilters()
        #expect(viewModel.extensionFilters.isEmpty)

        // Direct performSearch() superseded by another performSearch() cancels the first task's searchContent
        viewModel.searchContent = true
        viewModel.queryText = "slow_first"
        let firstTask = Task { @MainActor in
            await viewModel.performSearch()
        }
        for _ in 0..<100 {
            if engine.hasStartedContentSearch(for: "slow_first") {
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(engine.hasStartedContentSearch(for: "slow_first"))

        viewModel.queryText = "fast_second"
        await viewModel.performSearch()
        await firstTask.value

        #expect(engine.didObserveContentCancellation == true)
        #expect(viewModel.results.map(\.entry.name) == ["alpha.md"])
        #expect(viewModel.isSearching == false)
    }

    @MainActor
    @Test("EntryKindFilter filters results, persists without clobbering settings, and restores across restarts")
    func kindFilterFiltersPersistsAndRestoresAcrossRestarts() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMKindFilter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = makeIsolatedSettingsStore(tempDir: tempDir)
        let seededConfig = SearchConfig(
            indexedFolders: [IndexedFolder(path: tempDir.path)],
            showHiddenFiles: true,
            themeMode: .dark,
            entryKindFilter: .all
        )
        try store.save(seededConfig)

        let folderEntry = FileEntry(
            path: tempDir.appendingPathComponent("report_dir").path,
            name: "report_dir",
            isDirectory: true
        )
        let fileEntry = FileEntry(
            path: tempDir.appendingPathComponent("report.md").path,
            name: "report.md",
            isDirectory: false
        )
        let engine = StubFileIndexEngine(entries: [folderEntry, fileEntry])
        let configStore = AppConfigStore(settingsStore: store)
        let viewModel = SearchViewModel(indexEngine: engine, configStore: configStore)
        let settingsVM = SettingsViewModel(configStore: configStore, indexEngine: engine)
        var observedFilters: [EntryKindFilter] = []
        configStore.addObserver { observedFilters.append($0.entryKindFilter) }

        #expect(viewModel.kindFilter == .all)

        viewModel.queryText = "report"
        await viewModel.performSearch()
        #expect(Set(viewModel.results.map(\.entry.name)) == ["report_dir", "report.md"])

        // Switch to folders only
        viewModel.kindFilter = .folders
        await viewModel.performSearch()
        #expect(viewModel.results.map(\.entry.name) == ["report_dir"])
        #expect(observedFilters == [.folders])
        #expect(settingsVM.config.entryKindFilter == .folders)

        // Verify disk preserved existing settings while updating entryKindFilter
        let savedAfterFolders = try store.load()
        #expect(savedAfterFolders.entryKindFilter == .folders)
        #expect(savedAfterFolders.showHiddenFiles == true)
        #expect(savedAfterFolders.themeMode == .dark)

        // Simulate app relaunch: new SearchViewModel restores .folders automatically
        let relaunchedVM = SearchViewModel(indexEngine: engine, settingsStore: store)
        #expect(relaunchedVM.kindFilter == .folders)
        relaunchedVM.queryText = "report"
        await relaunchedVM.performSearch()
        #expect(relaunchedVM.results.map(\.entry.name) == ["report_dir"])

        // Switch to files only and verify persistence
        relaunchedVM.kindFilter = .files
        await relaunchedVM.performSearch()
        #expect(relaunchedVM.results.map(\.entry.name) == ["report.md"])
        #expect(try store.load().entryKindFilter == .files)
    }

    @MainActor
    @Test("SearchViewModel loads quickExtensions from store and reflects SettingsViewModel updates via shared AppConfigStore")
    func quickExtensionsSyncFromStoreAndSharedConfigStore() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMQuickExt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = makeIsolatedSettingsStore(tempDir: tempDir)
        let seeded = SearchConfig(quickExtensions: [".TS", "py"])
        try store.save(seeded)

        let engine = StubFileIndexEngine(entries: [])
        let configStore = AppConfigStore(settingsStore: store)
        let viewModel = SearchViewModel(indexEngine: engine, configStore: configStore)
        let settingsVM = SettingsViewModel(configStore: configStore, indexEngine: engine)
        #expect(viewModel.quickExtensions == ["ts", "py"])

        settingsVM.addQuickExtension("rs, go")
        #expect(viewModel.quickExtensions == ["ts", "py", "rs", "go"])

        for ext in viewModel.quickExtensions {
            settingsVM.removeQuickExtension(ext)
        }
        #expect(viewModel.quickExtensions.isEmpty)
    }

    @MainActor
    @Test("sortMode and foldersOnTop initialize, persist, and share single AppConfigStore with SettingsViewModel")
    func sortModeAndFoldersOnTopInitPersistAndShareConfigStore() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMSortPersist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = makeIsolatedSettingsStore(tempDir: tempDir)
        let seeded = SearchConfig(
            showHiddenFiles: true,
            themeMode: .dark,
            sortMode: .modifiedDate,
            foldersOnTop: true
        )
        try store.save(seeded)

        let engine = StubFileIndexEngine(entries: [])
        let configStore = AppConfigStore(settingsStore: store)
        let viewModel = SearchViewModel(indexEngine: engine, configStore: configStore)
        let settingsVM = SettingsViewModel(configStore: configStore, indexEngine: engine)
        #expect(viewModel.sortMode == .modifiedDate)
        #expect(viewModel.foldersOnTop == true)

        var observedUpdates: [(SearchSortMode, Bool)] = []
        configStore.addObserver { updated in
            observedUpdates.append((updated.sortMode, updated.foldersOnTop))
        }

        // User-initiated changes persist to disk and immediately reflect in SettingsViewModel
        viewModel.sortMode = .fileSize
        viewModel.foldersOnTop = false
        #expect(settingsVM.config.sortMode == .fileSize)
        #expect(settingsVM.config.foldersOnTop == false)
        #expect(observedUpdates.count == 2)

        let saved = try store.load()
        #expect(saved.sortMode == .fileSize)
        #expect(saved.foldersOnTop == false)
        #expect(saved.showHiddenFiles == true)
        #expect(saved.themeMode == .dark)

        // Updating showHiddenFiles in SettingsViewModel immediately reflects in SearchViewModel
        settingsVM.setShowHiddenFiles(false)
        #expect(viewModel.includeHidden == false)
    }

    @MainActor
    @Test("Content search merged results respect sortMode and foldersOnTop")
    func contentSearchMergedResultsRespectSortModeAndFoldersOnTop() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMMergeSort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let folder = FileEntry(
            path: tempDir.appendingPathComponent("report_folder").path,
            name: "report_folder",
            isDirectory: true,
            size: 0,
            modifiedAt: 100
        )
        let smallNewFile = FileEntry(
            path: tempDir.appendingPathComponent("report_small.md").path,
            name: "report_small.md",
            isDirectory: false,
            size: 200,
            modifiedAt: 5000
        )
        let bigOldFile = FileEntry(
            path: tempDir.appendingPathComponent("report_big.md").path,
            name: "report_big.md",
            isDirectory: false,
            size: 90_000,
            modifiedAt: 1000
        )
        let contentOnlyFile = FileEntry(
            path: tempDir.appendingPathComponent("notes.md").path,
            name: "notes.md",
            isDirectory: false,
            size: 50_000,
            modifiedAt: 3000
        )

        let contentHits = [
            SearchResult(
                entry: smallNewFile,
                score: 700,
                matchedSnippet: "report detail",
                matchKind: .contentMatch,
                contentSnippet: ContentMatchSnippet(lineNumber: 1, snippet: "report detail")
            ),
            SearchResult(
                entry: contentOnlyFile,
                score: 700,
                matchedSnippet: "report note",
                matchKind: .contentMatch,
                contentSnippet: ContentMatchSnippet(lineNumber: 2, snippet: "report note")
            )
        ]

        let engine = StubFileIndexEngine(
            entries: [folder, smallNewFile, bigOldFile, contentOnlyFile],
            contentResultsByQuery: ["report": contentHits]
        )
        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )
        viewModel.searchContent = true
        viewModel.queryText = "report"

        // Sort by modifiedDate without foldersOnTop
        viewModel.sortMode = .modifiedDate
        viewModel.foldersOnTop = false
        await viewModel.performSearch()
        #expect(viewModel.results.map(\.entry.name) == [
            "report_small.md",
            "notes.md",
            "report_big.md",
            "report_folder"
        ])

        // Sort by fileSize without foldersOnTop (files by descending size, folder last)
        viewModel.sortMode = .fileSize
        viewModel.foldersOnTop = false
        await viewModel.performSearch()
        #expect(viewModel.results.map(\.entry.name) == [
            "report_big.md",
            "notes.md",
            "report_small.md",
            "report_folder"
        ])

        // Enable foldersOnTop with fileSize: folder pinned to top
        viewModel.foldersOnTop = true
        await viewModel.performSearch()
        #expect(viewModel.results.map(\.entry.name) == [
            "report_folder",
            "report_big.md",
            "notes.md",
            "report_small.md"
        ])
    }

    @MainActor
    @Test("openSelected and revealSelectedInFinder trigger recordFileOpen and boost relevance ranking")
    func openAndRevealRecordFileOpenAndBoostRelevance() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMFrecency-\(UUID().uuidString)", isDirectory: true)
        let workspace = tempDir.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify both openSelected() and revealSelectedInFinder() invoke indexEngine.recordFileOpen(path:)
        let fileA = FileEntry(path: workspace.appendingPathComponent("alpha_a.txt").path, name: "alpha_a.txt")
        let fileB = FileEntry(path: workspace.appendingPathComponent("alpha_b.txt").path, name: "alpha_b.txt")
        let stubEngine = StubFileIndexEngine(entries: [fileA, fileB])
        let stubVM = SearchViewModel(
            indexEngine: stubEngine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir),
            openHandler: { _ in },
            revealHandler: { _ in }
        )
        stubVM.queryText = "alpha"
        await stubVM.performSearch()
        stubVM.selectResult(at: 0)
        stubVM.openSelected()
        stubVM.selectResult(at: 1)
        stubVM.revealSelectedInFinder()

        for _ in 0..<50 {
            if stubEngine.recordedOpenPaths.count == 2 {
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(stubEngine.recordedOpenPaths == [fileA.path, fileB.path])

        // 2. Verify with real FileIndexEngine that recording open boosts relevance order
        let docA = workspace.appendingPathComponent("design_a.md")
        let docB = workspace.appendingPathComponent("design_b.md")
        try "alpha".write(to: docA, atomically: true, encoding: .utf8)
        try "beta".write(to: docB, atomically: true, encoding: .utf8)

        let realEngine = FileIndexEngine(
            snapshotURL: tempDir.appendingPathComponent("snapshot.json"),
            frecencyStore: JSONFrecencyStore(fileURL: tempDir.appendingPathComponent("frecency.json"))
        )
        await realEngine.updateConfiguration(folders: [IndexedFolder(path: workspace.path)], exclusions: ExclusionRules())
        await realEngine.rebuildIndex()

        let realVM = SearchViewModel(
            indexEngine: realEngine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir),
            openHandler: { _ in },
            revealHandler: { _ in }
        )
        realVM.sortMode = .relevance
        realVM.queryText = "design"
        await realVM.performSearch()
        #expect(realVM.results.map(\.entry.name) == ["design_a.md", "design_b.md"])

        // Select second item (design_b.md) and open it; allow async recordFileOpen to finish
        realVM.selectResult(at: 1)
        realVM.openSelected()
        for _ in 0..<50 {
            await realVM.performSearch()
            if realVM.results.first?.entry.name == "design_b.md" {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(realVM.results.first?.entry.name == "design_b.md")
    }

    @MainActor
    @Test("Path browse mode works with zero indexed folders, supports Tab completion, skips content search, and resets cleanly")
    func pathBrowseModeAndTabCompletion() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SearchVMPathBrowse-\(UUID().uuidString)", isDirectory: true)
        let browseRoot = tempDir.appendingPathComponent("browse_root", isDirectory: true)
        let subDir = browseRoot.appendingPathComponent("sub_folder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try "content".write(to: browseRoot.appendingPathComponent("alpha.txt"), atomically: true, encoding: .utf8)
        try "nested".write(to: subDir.appendingPathComponent("inside.md"), atomically: true, encoding: .utf8)

        let stubEngine = StubFileIndexEngine(
            entries: [],
            contentResultsByQuery: [browseRoot.path + "/sub": [
                SearchResult(entry: FileEntry(path: "/fake/content.txt", name: "content.txt"), score: 100, matchKind: .contentMatch)
            ]]
        )
        let viewModel = SearchViewModel(
            indexEngine: stubEngine,
            settingsStore: makeIsolatedSettingsStore(tempDir: tempDir)
        )
        viewModel.searchContent = true
        viewModel.foldersOnTop = true

        // 1. Path query with 0 indexed folders enters path browse mode and skips searchContent
        viewModel.queryText = browseRoot.path + "/"
        await viewModel.performSearch()

        #expect(viewModel.isPathBrowseMode)
        #expect(viewModel.pathBrowseDirectoryExists)
        #expect(viewModel.pathBrowseTotalCount == 2)
        #expect(viewModel.pathBrowseDirectoryPath == browseRoot.standardized.path)
        #expect(viewModel.results.map(\.entry.name) == ["sub_folder", "alpha.txt"])
        #expect(!stubEngine.hasStartedContentSearch(for: browseRoot.path + "/"))

        // 2. Tab completion updates queryText to selected directory with trailing slash
        viewModel.selectResult(at: 0)
        let didComplete = viewModel.completeSelectedPath()
        #expect(didComplete)
        #expect(viewModel.queryText == browseRoot.standardized.path + "/sub_folder/")

        await viewModel.performSearch()
        #expect(viewModel.results.map(\.entry.name) == ["inside.md"])

        // 3. Non-existent path sets pathBrowseDirectoryExists == false
        viewModel.queryText = "/nonexistent_path_vm_test_\(UUID().uuidString)/missing"
        await viewModel.performSearch()
        #expect(viewModel.isPathBrowseMode)
        #expect(!viewModel.pathBrowseDirectoryExists)
        #expect(viewModel.results.isEmpty)

        // 4. Clearing query exits path browse mode and resets state
        viewModel.queryText = ""
        await viewModel.performSearch()
        #expect(!viewModel.isPathBrowseMode)
        #expect(viewModel.pathBrowseDirectoryExists)
        #expect(viewModel.pathBrowseTotalCount == 0)
        #expect(viewModel.pathBrowseDirectoryPath == nil)
        #expect(!viewModel.completeSelectedPath())
    }
}
