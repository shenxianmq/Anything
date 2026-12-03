import AppKit
import AnythingCore
import Foundation
import Observation

@MainActor
@Observable
public final class SearchViewModel {
    public let indexEngine: any FileIndexManaging
    public let configStore: AppConfigStore

    public var settingsStore: any SettingsStoring {
        configStore.settingsStore
    }

    private let openHandler: (URL) -> Void
    private let revealHandler: (URL) -> Void
    private var isInitializing = true
    private var scheduledSearchTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0

    public var queryText: String = "" {
        didSet {
            guard !isInitializing, queryText != oldValue else { return }
            scheduleSearch()
        }
    }

    public var extensionFilters: [String] = [] {
        didSet {
            guard !isInitializing, extensionFilters != oldValue else { return }
            scheduleSearch()
        }
    }

    public var includeHidden: Bool = false {
        didSet {
            guard !isInitializing, includeHidden != oldValue else { return }
            scheduleSearch()
        }
    }

    public var searchContent: Bool = false {
        didSet {
            guard !isInitializing, searchContent != oldValue else { return }
            scheduleSearch()
        }
    }

    public var kindFilter: EntryKindFilter {
        get { configStore.config.entryKindFilter }
        set {
            guard newValue != configStore.config.entryKindFilter else { return }
            _ = configStore.update { $0.entryKindFilter = newValue }
        }
    }

    public var layoutMode: PanelLayoutMode {
        get { configStore.config.layoutMode }
        set {
            guard newValue != configStore.config.layoutMode else { return }
            _ = configStore.update { $0.layoutMode = newValue }
        }
    }

    public var sortMode: SearchSortMode {
        get { configStore.config.sortMode }
        set {
            guard newValue != configStore.config.sortMode else { return }
            _ = configStore.update { $0.sortMode = newValue }
        }
    }

    public var foldersOnTop: Bool {
        get { configStore.config.foldersOnTop }
        set {
            guard newValue != configStore.config.foldersOnTop else { return }
            _ = configStore.update { $0.foldersOnTop = newValue }
        }
    }

    public var rememberLastQuery: Bool {
        configStore.config.rememberLastQuery
    }

    public var quickExtensions: [String] {
        configStore.config.quickExtensions
    }

    public var indexedFolderCount: Int {
        configStore.config.indexedFolders.count
    }

    public var initialHotKey: HotKeySpec {
        configStore.config.hotKey
    }

    public private(set) var results: [SearchResult] = []
    public private(set) var selectedIndex: Int = 0
    public private(set) var isSearching: Bool = false
    public private(set) var indexedEntryCount: Int = 0
    public private(set) var isPathBrowseMode: Bool = false
    public private(set) var pathBrowseDirectoryExists: Bool = true
    public private(set) var pathBrowseTotalCount: Int = 0
    public private(set) var pathBrowseDirectoryPath: String? = nil

    public var onSelectionChange: ((URL?) -> Void)?

    public var selectedResult: SearchResult? {
        guard results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }

    public var selectedPreviewURL: URL? {
        selectedResult.map { URL(fileURLWithPath: $0.entry.path) }
    }

    public init(
        indexEngine: any FileIndexManaging,
        configStore: AppConfigStore,
        openHandler: ((URL) -> Void)? = nil,
        revealHandler: ((URL) -> Void)? = nil
    ) {
        self.indexEngine = indexEngine
        self.configStore = configStore
        self.openHandler = openHandler ?? { url in
            NSWorkspace.shared.open(url)
        }
        self.revealHandler = revealHandler ?? { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }

        let config = configStore.config
        self.includeHidden = config.showHiddenFiles
        if config.rememberLastQuery, !config.lastQuery.isEmpty {
            self.queryText = config.lastQuery
        }
        self.isInitializing = false

        configStore.addObserver(owner: self) { [weak self] previous, current in
            self?.handleConfigUpdate(from: previous, to: current)
        }
    }

    public convenience init(
        indexEngine: any FileIndexManaging,
        settingsStore: any SettingsStoring = JSONSettingsStore(),
        openHandler: ((URL) -> Void)? = nil,
        revealHandler: ((URL) -> Void)? = nil
    ) {
        self.init(
            indexEngine: indexEngine,
            configStore: AppConfigStore(settingsStore: settingsStore),
            openHandler: openHandler,
            revealHandler: revealHandler
        )
    }

    public func performSearch() async {
        guard !Task.isCancelled else { return }
        scheduledSearchTask?.cancel()
        searchGeneration &+= 1
        let generation = searchGeneration

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.executeSearch(generation: generation)
        }
        scheduledSearchTask = task

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func moveSelectionUp() {
        guard !results.isEmpty else { return }
        let nextIndex = max(0, selectedIndex - 1)
        if nextIndex != selectedIndex {
            selectedIndex = nextIndex
            onSelectionChange?(selectedPreviewURL)
        }
    }

    public func moveSelectionDown() {
        guard !results.isEmpty else { return }
        let nextIndex = min(results.count - 1, selectedIndex + 1)
        if nextIndex != selectedIndex {
            selectedIndex = nextIndex
            onSelectionChange?(selectedPreviewURL)
        }
    }

    public func selectResult(at index: Int) {
        guard results.indices.contains(index) else { return }
        selectedIndex = index
        onSelectionChange?(selectedPreviewURL)
    }

    public func openSelected() {
        guard let url = selectedPreviewURL else { return }
        openHandler(url)
        recordOpenIfNeeded(url: url)
    }

    public func revealSelectedInFinder() {
        guard let url = selectedPreviewURL else { return }
        revealHandler(url)
        recordOpenIfNeeded(url: url)
    }

    private func recordOpenIfNeeded(url: URL) {
        let path = url.path
        Task {
            await indexEngine.recordFileOpen(path: path)
        }
    }

    public func copySelectedPath() {
        guard let result = selectedResult else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(result.entry.path, forType: .string)
    }

    public func airDropSelected() {
        guard let url = selectedPreviewURL,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: [url]) else {
            return
        }
        service.perform(withItems: [url])
    }

    public func trashSelected() {
        guard let url = selectedPreviewURL else { return }
        let targetPath = url.path
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            let removedIndex = results.firstIndex { $0.entry.path == targetPath }
            results.removeAll { $0.entry.path == targetPath }
            if results.isEmpty {
                selectedIndex = 0
            } else if let removedIndex {
                selectedIndex = min(removedIndex, results.count - 1)
            }
            onSelectionChange?(selectedPreviewURL)
            Task {
                await refreshAfterIndexChange()
            }
        } catch {
            // 权限不足或目标已不存在时保持列表现状
        }
    }

    public func showInfoForSelected() {
        guard let url = selectedPreviewURL else { return }
        let escapedPath = url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application "Finder"
            activate
            open information window of (POSIX file "\(escapedPath)" as alias)
        end tell
        """
        var errorInfo: NSDictionary?
        if let script = NSAppleScript(source: source) {
            _ = script.executeAndReturnError(&errorInfo)
            if errorInfo == nil {
                return
            }
        }
        revealHandler(url)
    }

    @discardableResult
    public func completeSelectedPath() -> Bool {
        guard isPathBrowseMode, let selected = selectedResult else { return false }
        queryText = PathBrowser.completionText(for: selected.entry, originalQuery: queryText)
        return true
    }

    public func toggleExtensionFilter(_ ext: String) {
        let normalizedList = SearchConfig.normalizeQuickExtensionInput(ext)
        guard !normalizedList.isEmpty else { return }
        var updated = extensionFilters
        for normalized in normalizedList {
            if let index = updated.firstIndex(where: { $0.lowercased() == normalized }) {
                updated.remove(at: index)
            } else {
                updated.append(normalized)
            }
        }
        if updated != extensionFilters {
            extensionFilters = updated
        }
    }

    public func addExtensionFilter(_ ext: String) {
        let normalizedList = SearchConfig.normalizeQuickExtensionInput(ext)
        guard !normalizedList.isEmpty else { return }
        var updated = extensionFilters
        for normalized in normalizedList {
            if !updated.contains(where: { $0.lowercased() == normalized }) {
                updated.append(normalized)
            }
        }
        if updated != extensionFilters {
            extensionFilters = updated
        }
    }

    public func removeExtensionFilter(_ ext: String) {
        let targets = Set(SearchConfig.normalizeQuickExtensionInput(ext))
        guard !targets.isEmpty else { return }
        extensionFilters.removeAll { targets.contains($0.lowercased()) }
    }

    public func clearExtensionFilters() {
        extensionFilters.removeAll()
    }

    public func persistLastQueryIfNeeded() {
        let valueToPersist = rememberLastQuery ? queryText : ""
        guard configStore.config.lastQuery != valueToPersist else { return }
        _ = configStore.update { $0.lastQuery = valueToPersist }
    }

    public func refreshEntryCount() async {
        indexedEntryCount = await indexEngine.entryCount()
    }

    public func refreshAfterIndexChange() async {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && extensionFilters.isEmpty {
            await refreshEntryCount()
        } else {
            await performSearch()
        }
    }

    private func handleConfigUpdate(from previous: SearchConfig, to current: SearchConfig) {
        var didTriggerSearch = false

        if !current.rememberLastQuery, !queryText.isEmpty {
            queryText = ""
            didTriggerSearch = true
        }
        if previous.showHiddenFiles != current.showHiddenFiles, includeHidden != current.showHiddenFiles {
            includeHidden = current.showHiddenFiles
            didTriggerSearch = true
        }

        let searchOptionsChanged = previous.entryKindFilter != current.entryKindFilter
            || previous.sortMode != current.sortMode
            || previous.foldersOnTop != current.foldersOnTop
            || previous.indexedFolders != current.indexedFolders
            || previous.exclusions != current.exclusions

        if !didTriggerSearch && searchOptionsChanged {
            scheduleSearch()
        }
    }

    private func scheduleSearch() {
        scheduledSearchTask?.cancel()
        scheduledSearchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration

        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && extensionFilters.isEmpty {
            results = []
            selectedIndex = 0
            isSearching = false
            resetPathBrowseState()
            onSelectionChange?(nil)
            scheduledSearchTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, self.searchGeneration == generation else {
                    return
                }
                let count = await self.indexEngine.entryCount()
                guard !Task.isCancelled, self.searchGeneration == generation else {
                    return
                }
                self.indexedEntryCount = count
            }
            return
        }

        let debounceNs: UInt64 = (searchContent && !PathBrowser.isPathQuery(queryText)) ? 120_000_000 : 12_000_000

        scheduledSearchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: debounceNs)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.searchGeneration == generation else {
                return
            }
            await self.executeSearch(generation: generation)
        }
    }

    private func resetPathBrowseState() {
        isPathBrowseMode = false
        pathBrowseDirectoryExists = true
        pathBrowseTotalCount = 0
        pathBrowseDirectoryPath = nil
    }

    private func executeSearch(generation: UInt64) async {
        guard !Task.isCancelled, searchGeneration == generation else { return }
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && extensionFilters.isEmpty {
            results = []
            selectedIndex = 0
            isSearching = false
            resetPathBrowseState()
            onSelectionChange?(nil)
            let count = await indexEngine.entryCount()
            guard !Task.isCancelled, searchGeneration == generation else { return }
            indexedEntryCount = count
            return
        }

        isSearching = true
        defer {
            if searchGeneration == generation {
                isSearching = false
                scheduledSearchTask = nil
            }
        }

        if PathBrowser.isPathQuery(queryText) {
            let pathQuery = SearchQuery(
                rawText: queryText,
                extensionFilters: extensionFilters,
                includeHidden: includeHidden,
                searchContent: false,
                maxResults: 200,
                kindFilter: kindFilter,
                sortMode: sortMode,
                foldersOnTop: foldersOnTop
            )
            let response = await indexEngine.browsePath(pathQuery)
            guard !Task.isCancelled, searchGeneration == generation else { return }
            if let response {
                isPathBrowseMode = true
                pathBrowseDirectoryExists = response.directoryExists
                pathBrowseTotalCount = response.totalVisibleEntries
                pathBrowseDirectoryPath = response.targetDirectory
                updateResults(response.results)
            } else {
                resetPathBrowseState()
                updateResults([])
            }
            let count = await indexEngine.entryCount()
            guard !Task.isCancelled, searchGeneration == generation else { return }
            indexedEntryCount = count
            return
        }

        resetPathBrowseState()

        let query = SearchQuery(
            rawText: queryText,
            extensionFilters: extensionFilters,
            includeHidden: includeHidden,
            searchContent: searchContent,
            maxResults: 100,
            kindFilter: kindFilter,
            sortMode: sortMode,
            foldersOnTop: foldersOnTop
        )

        let filenameResults = await indexEngine.search(query)
        guard !Task.isCancelled, searchGeneration == generation else { return }

        if !searchContent {
            updateResults(filenameResults)
            let count = await indexEngine.entryCount()
            guard !Task.isCancelled, searchGeneration == generation else { return }
            indexedEntryCount = count
            return
        }

        updateResults(filenameResults)

        let contentResults = await indexEngine.searchContent(query)
        guard !Task.isCancelled, searchGeneration == generation else { return }

        let merged = mergeResults(
            filenameResults: filenameResults,
            contentResults: contentResults,
            maxResults: query.maxResults
        )
        updateResults(merged)
        let count = await indexEngine.entryCount()
        guard !Task.isCancelled, searchGeneration == generation else { return }
        indexedEntryCount = count
    }

    private func updateResults(_ newResults: [SearchResult]) {
        let previousSelectedID = selectedResult?.id
        results = newResults

        if let previousSelectedID,
           let preservedIndex = newResults.firstIndex(where: { $0.id == previousSelectedID }) {
            selectedIndex = preservedIndex
        } else {
            selectedIndex = 0
        }
        onSelectionChange?(selectedPreviewURL)
    }

    private func mergeResults(
        filenameResults: [SearchResult],
        contentResults: [SearchResult],
        maxResults: Int
    ) -> [SearchResult] {
        var byID: [String: SearchResult] = [:]
        byID.reserveCapacity(filenameResults.count + contentResults.count)

        for result in filenameResults {
            byID[result.id] = result
        }

        for contentResult in contentResults {
            if let existing = byID[contentResult.id] {
                let combinedScore = max(existing.score, contentResult.score) + 50.0
                byID[contentResult.id] = SearchResult(
                    id: contentResult.id,
                    entry: contentResult.entry,
                    score: combinedScore,
                    matchedSnippet: contentResult.matchedSnippet ?? existing.matchedSnippet,
                    matchKind: contentResult.matchKind,
                    contentSnippet: contentResult.contentSnippet ?? existing.contentSnippet
                )
            } else {
                byID[contentResult.id] = contentResult
            }
        }

        let sorted = byID.values.sorted { lhs, rhs in
            SearchScorer.compareResults(
                lhs,
                rhs,
                sortMode: sortMode,
                foldersOnTop: foldersOnTop
            )
        }
        return Array(sorted.prefix(maxResults))
    }
}
