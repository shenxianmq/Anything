import AnythingCore
import Foundation
import Testing
@testable import AnythingUI

private final class FailingSaveSettingsStore: SettingsStoring, @unchecked Sendable {
    struct SaveFailure: LocalizedError {
        var errorDescription: String? { "disk write forbidden" }
    }

    struct LoadFailure: LocalizedError {
        var errorDescription: String? { "corrupt settings json" }
    }

    private let lock = NSLock()
    private var storedConfig: SearchConfig
    var shouldFailSave: Bool
    var shouldFailLoad: Bool
    private(set) var saveCallCount: Int = 0

    init(
        initialConfig: SearchConfig = .default,
        shouldFailSave: Bool = true,
        shouldFailLoad: Bool = false
    ) {
        self.storedConfig = initialConfig
        self.shouldFailSave = shouldFailSave
        self.shouldFailLoad = shouldFailLoad
    }

    func load() throws -> SearchConfig {
        let fail = lock.withLock { shouldFailLoad }
        if fail {
            throw LoadFailure()
        }
        return lock.withLock { storedConfig }
    }

    func save(_ config: SearchConfig) throws {
        lock.withLock { saveCallCount += 1 }
        let fail = lock.withLock { shouldFailSave }
        if fail {
            throw SaveFailure()
        }
        lock.withLock { storedConfig = config }
    }
}

private enum MockHotKeyFailure: LocalizedError {
    case conflict

    var errorDescription: String? { "hotkey conflict" }
}

private enum MockLaunchAtLoginFailure: LocalizedError {
    case denied

    var errorDescription: String? { "login item denied" }
}

@Suite("SettingsViewModel Tests")
struct SettingsViewModelTests {
    @MainActor
    @Test("Cold start begins empty; adding/removing folders persists and updates index")
    func folderCrudAndPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMFolders-\(UUID().uuidString)", isDirectory: true)
        let folderA = tempDir.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try "hello".write(to: folderA.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let snapshotURL = tempDir.appendingPathComponent("snapshot.json")
        let store = JSONSettingsStore(fileURL: settingsURL)
        let engine = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine)

        #expect(viewModel.config.indexedFolders.isEmpty)

        // Reject invalid path
        await viewModel.addFolder(path: "   ")
        #expect(viewModel.config.indexedFolders.isEmpty)
        #expect(viewModel.lastErrorMessage != nil)

        // Add valid folder
        await viewModel.addFolder(url: folderA)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(viewModel.config.indexedFolders.count == 1)
        #expect(viewModel.indexedEntryCount >= 1)

        // Deduplicate same folder
        await viewModel.addFolder(path: folderA.path)
        #expect(viewModel.config.indexedFolders.count == 1)

        // Reload in new SettingsViewModel verifies persistence
        let reloaded = SettingsViewModel(settingsStore: store, indexEngine: engine)
        #expect(reloaded.config.indexedFolders.count == 1)
        #expect(reloaded.config.indexedFolders.first?.path == IndexedFolder.normalizePath(folderA.path))

        // Remove folder
        let folderID = try #require(reloaded.config.indexedFolders.first?.id)
        await reloaded.removeFolder(id: folderID)
        #expect(reloaded.config.indexedFolders.isEmpty)
        #expect(reloaded.indexedEntryCount == 0)
    }

    @MainActor
    @Test("Exclusions, hidden toggle, theme mode, and hotkey persist cleanly")
    func exclusionsAndPreferencesPersist() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMExcl-\(UUID().uuidString)", isDirectory: true)
        let workspace = tempDir.appendingPathComponent("Workspace", isDirectory: true)
        let ignoredSubdir = workspace.appendingPathComponent("build_cache", isDirectory: true)
        try FileManager.default.createDirectory(at: ignoredSubdir, withIntermediateDirectories: true)
        try "kept".write(to: workspace.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        try "drop".write(to: ignoredSubdir.appendingPathComponent("artifact.swift"), atomically: true, encoding: .utf8)
        try "temp".write(to: workspace.appendingPathComponent("debug.tmp"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine)

        await viewModel.addFolder(url: workspace)
        await viewModel.addExcludedFolder("build_cache")
        await viewModel.addExcludedFilename("*.tmp")
        await viewModel.addExcludedKeyword("secret")

        viewModel.setShowHiddenFiles(true)
        viewModel.setThemeMode(.dark)
        let customHotKey = HotKeySpec(keyCode: 3, modifiers: 256)
        viewModel.setHotKey(customHotKey)

        let hits = await engine.search(SearchQuery(rawText: "artifact"))
        #expect(hits.isEmpty)
        let tmpHits = await engine.search(SearchQuery(rawText: "debug"))
        #expect(tmpHits.isEmpty)
        let keptHits = await engine.search(SearchQuery(rawText: "main"))
        #expect(keptHits.count == 1)

        let reloaded = SettingsViewModel(settingsStore: store, indexEngine: engine)
        #expect(reloaded.config.exclusions.excludedFolders == ["build_cache"])
        #expect(reloaded.config.exclusions.excludedFilenames == ["*.tmp"])
        #expect(reloaded.config.exclusions.excludedKeywords == ["secret"])
        #expect(reloaded.config.showHiddenFiles == true)
        #expect(reloaded.config.themeMode == .dark)
        #expect(reloaded.config.hotKey == customHotKey)

        _ = viewModel.discoverCloudStorageFolders()
    }

    @MainActor
    @Test("Failed hotkey registration rolls back config and allows restoring default")
    func failedHotKeyValidationRollsBackAndAllowsRestoreDefault() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMHotKeyRollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine)

        let conflictHotKey = HotKeySpec(keyCode: 40, modifiers: 256) // Cmd+K
        let workingCustomHotKey = HotKeySpec(keyCode: 3, modifiers: 256) // Cmd+F
        var activeSpec: HotKeySpec? = .defaultOptionSpace

        viewModel.onApplyHotKey = { spec in
            if spec == conflictHotKey {
                throw MockHotKeyFailure.conflict
            }
            activeSpec = spec
        }

        // First switch to a valid custom shortcut
        viewModel.setHotKey(workingCustomHotKey)
        #expect(viewModel.config.hotKey == workingCustomHotKey)
        #expect(activeSpec == workingCustomHotKey)
        #expect(viewModel.lastErrorMessage == nil)

        // Switching to conflicting Cmd+K must fail and preserve workingCustomHotKey on both memory and disk
        viewModel.setHotKey(conflictHotKey)
        #expect(viewModel.lastErrorMessage == "hotkey conflict")
        #expect(viewModel.config.hotKey == workingCustomHotKey)
        #expect(activeSpec == workingCustomHotKey)
        #expect(try store.load().hotKey == workingCustomHotKey)

        // Restore Default (.defaultOptionSpace) works cleanly and clears lastErrorMessage
        viewModel.setHotKey(.defaultOptionSpace)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(viewModel.config.hotKey == .defaultOptionSpace)
        #expect(activeSpec == .defaultOptionSpace)
        #expect(try store.load().hotKey == .defaultOptionSpace)

        // Also verify retry of .defaultOptionSpace succeeds when startup failed with config.hotKey already == .defaultOptionSpace
        activeSpec = nil
        var shouldFailDefault = true
        viewModel.onApplyHotKey = { spec in
            if spec == .defaultOptionSpace && shouldFailDefault {
                throw MockHotKeyFailure.conflict
            }
            activeSpec = spec
        }
        viewModel.setHotKey(.defaultOptionSpace)
        #expect(viewModel.lastErrorMessage == "hotkey conflict")
        #expect(activeSpec == nil)

        shouldFailDefault = false
        viewModel.setHotKey(.defaultOptionSpace)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(activeSpec == .defaultOptionSpace)
    }

    @MainActor
    @Test("All SettingsViewModel mutators roll back config when persistConfig fails")
    func mutatorsRollBackWhenPersistFails() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMPersistRollback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let initialConfig = SearchConfig(
            indexedFolders: [],
            exclusions: ExclusionRules(
                excludedFolders: ["node_modules"],
                excludedFilenames: ["*.log"],
                excludedKeywords: ["secret"]
            ),
            showHiddenFiles: false,
            themeMode: .system,
            hotKey: .defaultOptionSpace,
            launchAtLogin: false,
            quickExtensions: ["swift", "ts"]
        )
        let store = FailingSaveSettingsStore(initialConfig: initialConfig, shouldFailSave: true)
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        var launchAtLoginCalls: [Bool] = []
        let viewModel = SettingsViewModel(
            settingsStore: store,
            indexEngine: engine,
            launchAtLoginHandler: { enabled in
                launchAtLoginCalls.append(enabled)
            }
        )

        var appliedHotKeys: [HotKeySpec] = []
        viewModel.onApplyHotKey = { spec in
            appliedHotKeys.append(spec)
        }

        viewModel.setShowHiddenFiles(true)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setThemeMode(.dark)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        let attemptedHotKey = HotKeySpec(keyCode: 3, modifiers: 256)
        viewModel.setHotKey(attemptedHotKey)
        #expect(viewModel.config == initialConfig)
        #expect(appliedHotKeys == [attemptedHotKey, .defaultOptionSpace])
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.config == initialConfig)
        #expect(launchAtLoginCalls == [true, false])
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setRememberLastQuery(false)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setLayoutMode(.dualColumn)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setThemeAccent(.blue)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.addExcludedFolder(".git")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.removeExcludedFolder("node_modules")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.addExcludedFilename("*.tmp")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.removeExcludedFilename("*.log")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.addExcludedKeyword("cache")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        await viewModel.removeExcludedKeyword("secret")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.addQuickExtension("rs")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.removeQuickExtension("swift")
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.resetQuickExtensionsToDefault()
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setLightPanelBorderWidth(2.0)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setDarkPanelBorderWidth(1.2)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setLightPanelTransparency(0.8)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)

        viewModel.setDarkPanelTransparency(0.6)
        #expect(viewModel.config == initialConfig)
        #expect(viewModel.lastErrorMessage != nil)
    }

    @MainActor
    @Test("setLaunchAtLogin reports SMAppService failure explicitly without mutating config")
    func setLaunchAtLoginReportsErrorWithoutMutatingConfig() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMLaunchAtLogin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        var shouldFail = true
        let viewModel = SettingsViewModel(
            settingsStore: store,
            indexEngine: engine,
            launchAtLoginHandler: { _ in
                if shouldFail {
                    throw MockLaunchAtLoginFailure.denied
                }
            }
        )

        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.config.launchAtLogin == false)
        #expect(viewModel.lastErrorMessage?.contains("login item denied") == true)
        #expect(try store.load().launchAtLogin == false)

        shouldFail = false
        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.config.launchAtLogin == true)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(try store.load().launchAtLogin == true)
    }

    @MainActor
    @Test("AppConfigStore refuses to overwrite disk with defaults when initial load failed")
    func configStoreRefusesOverwriteAfterLoadFailure() {
        let store = FailingSaveSettingsStore(
            initialConfig: SearchConfig(themeMode: .dark),
            shouldFailSave: false,
            shouldFailLoad: true
        )
        let configStore = AppConfigStore(settingsStore: store)
        #expect(configStore.loadError != nil)

        let result = configStore.update { $0.entryKindFilter = .folders }
        if case .success = result {
            Issue.record("Expected update to fail while loadError is present")
        }
        #expect(store.saveCallCount == 0)
        #expect(configStore.config.entryKindFilter == .all)

        // Once load succeeds via reload(), updates work normally
        store.shouldFailLoad = false
        let reloadResult = configStore.reload()
        if case .failure(let error) = reloadResult {
            Issue.record("Expected reload to succeed: \(error)")
        }
        #expect(configStore.loadError == nil)
        #expect(configStore.config.themeMode == .dark)

        let updateResult = configStore.update { $0.entryKindFilter = .folders }
        if case .failure(let error) = updateResult {
            Issue.record("Expected update after reload to succeed: \(error)")
        }
        #expect(store.saveCallCount == 1)
        #expect(configStore.config.entryKindFilter == .folders)
    }

    @MainActor
    @Test("Shared AppConfigStore keeps SearchViewModel and SettingsViewModel in sync without clobbering")
    func sharedConfigStoreKeepsBothViewModelsInSync() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMRememberQuery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let configStore = AppConfigStore(settingsStore: store)
        let searchVM = SearchViewModel(indexEngine: engine, configStore: configStore)
        let settingsVM = SettingsViewModel(configStore: configStore, indexEngine: engine)

        #expect(settingsVM.config.rememberLastQuery == true)
        #expect(settingsVM.config.entryKindFilter == .all)

        // Changes from SearchViewModel immediately reflect in SettingsViewModel and persist
        searchVM.kindFilter = .folders
        searchVM.queryText = "design_spec"
        searchVM.persistLastQueryIfNeeded()
        searchVM.sortMode = .modifiedDate
        searchVM.foldersOnTop = true

        #expect(settingsVM.config.entryKindFilter == .folders)
        #expect(settingsVM.config.lastQuery == "design_spec")
        #expect(settingsVM.config.sortMode == .modifiedDate)
        #expect(settingsVM.config.foldersOnTop == true)

        // Saving an unrelated setting in SettingsViewModel preserves SearchViewModel changes
        settingsVM.setThemeMode(.dark)
        let savedAfterTheme = try store.load()
        #expect(savedAfterTheme.themeMode == .dark)
        #expect(savedAfterTheme.entryKindFilter == .folders)
        #expect(savedAfterTheme.lastQuery == "design_spec")
        #expect(savedAfterTheme.sortMode == .modifiedDate)
        #expect(savedAfterTheme.foldersOnTop == true)
        #expect(savedAfterTheme.rememberLastQuery == true)

        // Turning off rememberLastQuery clears queryText in SearchViewModel and lastQuery on disk
        settingsVM.setRememberLastQuery(false)
        #expect(searchVM.rememberLastQuery == false)
        #expect(searchVM.queryText.isEmpty)
        let savedAfterDisable = try store.load()
        #expect(savedAfterDisable.rememberLastQuery == false)
        #expect(savedAfterDisable.lastQuery == "")
        #expect(savedAfterDisable.entryKindFilter == .folders)
    }

    @MainActor
    @Test("setLayoutMode and setThemeAccent persist, notify cleanly, and stay in sync with SearchViewModel")
    func layoutModeAndThemeAccentPersistAndSync() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMLayoutAccent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let configStore = AppConfigStore(settingsStore: store)
        let searchVM = SearchViewModel(indexEngine: engine, configStore: configStore)

        var observedConfigs: [SearchConfig] = []
        let viewModel = SettingsViewModel(configStore: configStore, indexEngine: engine) { updated in
            observedConfigs.append(updated)
        }

        #expect(viewModel.config.layoutMode == .singleColumn)
        #expect(viewModel.config.themeAccent == .gray)

        viewModel.setLayoutMode(.dualColumn)
        viewModel.setThemeAccent(.blue)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(searchVM.layoutMode == .dualColumn)
        #expect(observedConfigs.count == 2)
        #expect(observedConfigs.last?.layoutMode == .dualColumn)
        #expect(observedConfigs.last?.themeAccent == .blue)

        let reloaded = try store.load()
        #expect(reloaded.layoutMode == .dualColumn)
        #expect(reloaded.themeAccent == .blue)

        // Toggling layoutMode on SearchViewModel immediately updates shared store
        searchVM.layoutMode = .singleColumn
        #expect(viewModel.config.layoutMode == .singleColumn)
        viewModel.setThemeAccent(.purple)

        let reloadedAfterToggle = try store.load()
        #expect(reloadedAfterToggle.layoutMode == .singleColumn)
        #expect(reloadedAfterToggle.themeAccent == .purple)
    }

    @MainActor
    @Test("Quick extensions support add, remove, empty persistence, and reset to default")
    func quickExtensionsCrudResetAndPersist() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMQuickExt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)

        var observedConfigs: [SearchConfig] = []
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine) { updated in
            observedConfigs.append(updated)
        }

        #expect(viewModel.config.quickExtensions == SearchConfig.defaultQuickExtensions)

        // Batch add with mixed delimiters, leading dots, uppercase, and duplicates
        viewModel.addQuickExtension(" .TS, py，.swift  go ")
        #expect(viewModel.config.quickExtensions == ["swift", "md", "json", "pdf", "txt", "ts", "py", "go"])
        #expect(viewModel.lastErrorMessage == nil)
        #expect(observedConfigs.count == 1)
        #expect(try store.load().quickExtensions == ["swift", "md", "json", "pdf", "txt", "ts", "py", "go"])

        // Adding duplicate or empty input is a no-op
        viewModel.addQuickExtension("  .TS, , ")
        #expect(observedConfigs.count == 1)

        // Remove single extension (case-insensitive / leading dot tolerant)
        viewModel.removeQuickExtension(".MD")
        #expect(viewModel.config.quickExtensions == ["swift", "json", "pdf", "txt", "ts", "py", "go"])
        #expect(observedConfigs.count == 2)

        // Clear all extensions and verify empty array survives reload
        for ext in viewModel.config.quickExtensions {
            viewModel.removeQuickExtension(ext)
        }
        #expect(viewModel.config.quickExtensions.isEmpty)
        let reloadedEmpty = SettingsViewModel(settingsStore: store, indexEngine: engine)
        #expect(reloadedEmpty.config.quickExtensions.isEmpty)

        // Reset to default
        reloadedEmpty.resetQuickExtensionsToDefault()
        #expect(reloadedEmpty.config.quickExtensions == SearchConfig.defaultQuickExtensions)
        #expect(reloadedEmpty.lastErrorMessage == nil)
        #expect(try store.load().quickExtensions == SearchConfig.defaultQuickExtensions)
    }

    @MainActor
    @Test("addRecommendedBuildExclusions appends idempotently with single persist without altering default config")
    func addRecommendedBuildExclusionsIdempotentAndClean() async throws {
        // Default SearchConfig must remain empty
        #expect(SearchConfig.default.exclusions.excludedFolders.isEmpty)
        #expect(ExclusionRules().excludedFolders.isEmpty)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMBuildExcl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let initialConfig = SearchConfig(
            exclusions: ExclusionRules(excludedFolders: ["custom_dir", "NODE_MODULES", ".git"])
        )
        let store = FailingSaveSettingsStore(initialConfig: initialConfig, shouldFailSave: false)
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine)

        #expect(viewModel.hasAllRecommendedBuildExclusions == false)

        await viewModel.addRecommendedBuildExclusions()
        #expect(store.saveCallCount == 1)
        #expect(viewModel.hasAllRecommendedBuildExclusions == true)
        #expect(viewModel.lastErrorMessage == nil)

        // Pre-existing entries preserved without case-insensitive duplicates
        let folders = viewModel.config.exclusions.excludedFolders
        #expect(folders.first == "custom_dir")
        #expect(folders.filter { $0.lowercased() == "node_modules" }.count == 1)
        #expect(folders.filter { $0.lowercased() == ".git" }.count == 1)
        for recommended in ExclusionRules.recommendedBuildExcludedFolders {
            #expect(folders.contains(where: { $0.caseInsensitiveCompare(recommended) == .orderedSame }))
        }

        // Repeat invocation is a strict no-op (no extra save)
        await viewModel.addRecommendedBuildExclusions()
        #expect(store.saveCallCount == 1)
    }

    @MainActor
    @Test("Light and dark panel appearance settings support clamping, persistence, legacy migration, and atomic reset")
    func panelAppearanceSettingsClampPersistDecodeAndReset() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMPanelAppearance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)

        // 1. Legacy JSON without any border/transparency fields decodes to new day/night defaults
        let minimalLegacyJSON = """
        {
          "themeMode": "dark",
          "showHiddenFiles": true
        }
        """
        try minimalLegacyJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        let decodedMinimal = try store.load()
        #expect(decodedMinimal.themeMode == .dark)
        #expect(decodedMinimal.showHiddenFiles == true)
        #expect(decodedMinimal.lightPanelBorderWidth == SearchConfig.defaultLightPanelBorderWidth)
        #expect(decodedMinimal.darkPanelBorderWidth == SearchConfig.defaultDarkPanelBorderWidth)
        #expect(decodedMinimal.lightPanelTransparency == SearchConfig.defaultLightPanelTransparency)
        #expect(decodedMinimal.darkPanelTransparency == SearchConfig.defaultDarkPanelTransparency)

        // 2. Legacy JSON with old single panelBorderWidth (0.3) and custom panelTransparency (0.72):
        //    border widths ignore old 0.3 and use new 1.5 / 0.8 defaults; transparencies inherit 0.72
        let singleFieldLegacyJSON = """
        {
          "themeMode": "system",
          "panelBorderWidth": 0.3,
          "panelTransparency": 0.72
        }
        """
        try singleFieldLegacyJSON.write(to: settingsURL, atomically: true, encoding: .utf8)
        let decodedLegacySingle = try store.load()
        #expect(decodedLegacySingle.lightPanelBorderWidth == 1.5)
        #expect(decodedLegacySingle.darkPanelBorderWidth == 0.8)
        #expect(decodedLegacySingle.lightPanelTransparency == 0.72)
        #expect(decodedLegacySingle.darkPanelTransparency == 0.72)

        // Restore minimal legacy JSON for ViewModel tests starting from defaults
        try minimalLegacyJSON.write(to: settingsURL, atomically: true, encoding: .utf8)

        var observedConfigs: [SearchConfig] = []
        let viewModel = SettingsViewModel(settingsStore: store, indexEngine: engine) { updated in
            observedConfigs.append(updated)
        }

        #expect(viewModel.isDefaultPanelAppearance == true)
        #expect(viewModel.config.lightPanelBorderWidth == 1.5)
        #expect(viewModel.config.darkPanelBorderWidth == 0.8)
        #expect(viewModel.config.lightPanelTransparency == 0.40)
        #expect(viewModel.config.darkPanelTransparency == 0.40)

        // Reset when already default is a strict no-op
        viewModel.resetPanelAppearanceToDefault()
        #expect(observedConfigs.isEmpty)

        // Set custom day/night values independently & verify persistence
        viewModel.setLightPanelBorderWidth(2.2)
        viewModel.setDarkPanelBorderWidth(0.5)
        viewModel.setLightPanelTransparency(0.28)
        viewModel.setDarkPanelTransparency(0.76)
        #expect(viewModel.isDefaultPanelAppearance == false)
        #expect(viewModel.config.lightPanelBorderWidth == 2.2)
        #expect(viewModel.config.darkPanelBorderWidth == 0.5)
        #expect(viewModel.config.lightPanelTransparency == 0.28)
        #expect(viewModel.config.darkPanelTransparency == 0.76)
        #expect(viewModel.lastErrorMessage == nil)
        #expect(observedConfigs.count == 4)

        let persisted = try store.load()
        #expect(persisted.lightPanelBorderWidth == 2.2)
        #expect(persisted.darkPanelBorderWidth == 0.5)
        #expect(persisted.lightPanelTransparency == 0.28)
        #expect(persisted.darkPanelTransparency == 0.76)

        // Verify encoded JSON writes only the new 4 keys (not legacy single keys)
        let savedJSONText = try String(contentsOf: settingsURL, encoding: .utf8)
        #expect(savedJSONText.contains("\"lightPanelBorderWidth\""))
        #expect(savedJSONText.contains("\"darkPanelBorderWidth\""))
        #expect(savedJSONText.contains("\"lightPanelTransparency\""))
        #expect(savedJSONText.contains("\"darkPanelTransparency\""))
        #expect(!savedJSONText.contains("\"panelBorderWidth\""))
        #expect(!savedJSONText.contains("\"panelTransparency\""))

        // Out-of-range values clamp cleanly
        viewModel.setLightPanelBorderWidth(9.5)
        #expect(viewModel.config.lightPanelBorderWidth == 3.0)
        viewModel.setDarkPanelBorderWidth(-2.0)
        #expect(viewModel.config.darkPanelBorderWidth == 0.0)
        viewModel.setLightPanelTransparency(3.0)
        #expect(viewModel.config.lightPanelTransparency == 1.0)
        viewModel.setDarkPanelTransparency(-0.5)
        #expect(viewModel.config.darkPanelTransparency == 0.0)

        // Non-finite inputs fall back to each mode's default
        viewModel.setLightPanelBorderWidth(.nan)
        #expect(viewModel.config.lightPanelBorderWidth == SearchConfig.defaultLightPanelBorderWidth)
        viewModel.setDarkPanelBorderWidth(.infinity)
        #expect(viewModel.config.darkPanelBorderWidth == SearchConfig.defaultDarkPanelBorderWidth)
        viewModel.setLightPanelTransparency(.nan)
        #expect(viewModel.config.lightPanelTransparency == SearchConfig.defaultLightPanelTransparency)
        viewModel.setDarkPanelTransparency(-.infinity)
        #expect(viewModel.config.darkPanelTransparency == SearchConfig.defaultDarkPanelTransparency)
        #expect(viewModel.isDefaultPanelAppearance == true)

        // Change all 4 and verify single-step atomic resetPanelAppearanceToDefault()
        viewModel.setLightPanelBorderWidth(2.6)
        viewModel.setDarkPanelBorderWidth(1.4)
        viewModel.setLightPanelTransparency(0.18)
        viewModel.setDarkPanelTransparency(0.84)
        #expect(viewModel.isDefaultPanelAppearance == false)
        let countBeforeReset = observedConfigs.count

        viewModel.resetPanelAppearanceToDefault()
        #expect(observedConfigs.count == countBeforeReset + 1)
        #expect(viewModel.isDefaultPanelAppearance == true)
        #expect(viewModel.config.lightPanelBorderWidth == SearchConfig.defaultLightPanelBorderWidth)
        #expect(viewModel.config.darkPanelBorderWidth == SearchConfig.defaultDarkPanelBorderWidth)
        #expect(viewModel.config.lightPanelTransparency == SearchConfig.defaultLightPanelTransparency)
        #expect(viewModel.config.darkPanelTransparency == SearchConfig.defaultDarkPanelTransparency)

        let reloadedAfterReset = try store.load()
        #expect(reloadedAfterReset.lightPanelBorderWidth == SearchConfig.defaultLightPanelBorderWidth)
        #expect(reloadedAfterReset.darkPanelBorderWidth == SearchConfig.defaultDarkPanelBorderWidth)
        #expect(reloadedAfterReset.lightPanelTransparency == SearchConfig.defaultLightPanelTransparency)
        #expect(reloadedAfterReset.darkPanelTransparency == SearchConfig.defaultDarkPanelTransparency)
    }

    private final class MockLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
        var isRunningFromAppBundle: Bool = true
        var status: LaunchAtLoginStatus = .notRegistered
        var errorToThrow: Error?
        private(set) var setEnabledCalls: [Bool] = []
        private(set) var openSettingsCallCount: Int = 0

        func setEnabled(_ enabled: Bool) throws {
            setEnabledCalls.append(enabled)
            if let errorToThrow {
                throw errorToThrow
            }
            status = enabled ? .enabled : .notRegistered
        }

        func openSystemSettings() {
            openSettingsCallCount += 1
        }
    }

    @MainActor
    @Test("syncLaunchAtLoginStatus aligns stale config with system BTM status and handles requiresApproval")
    func syncLaunchAtLoginStatusAlignsWithSystemStatus() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMLaunchSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let store = JSONSettingsStore(fileURL: settingsURL)
        try store.save(SearchConfig(launchAtLogin: true))

        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let manager = MockLaunchAtLoginManager()
        manager.status = .notFound

        let viewModel = SettingsViewModel(
            settingsStore: store,
            indexEngine: engine,
            launchAtLoginManager: manager
        )
        #expect(viewModel.config.launchAtLogin == true)

        viewModel.syncLaunchAtLoginStatus()
        #expect(viewModel.config.launchAtLogin == false)
        #expect(viewModel.launchAtLoginRequiresApproval == false)
        #expect(try store.load().launchAtLogin == false)

        manager.status = .requiresApproval
        viewModel.syncLaunchAtLoginStatus()
        #expect(viewModel.config.launchAtLogin == true)
        #expect(viewModel.launchAtLoginRequiresApproval == true)
        #expect(viewModel.showOpenLoginItemsAction == true)
        #expect(try store.load().launchAtLogin == true)

        viewModel.openLoginItemsSettings()
        #expect(manager.openSettingsCallCount == 1)
    }

    @MainActor
    @Test("setLaunchAtLogin exposes System Settings shortcut on permission denial and handles unbundled Live manager")
    func launchAtLoginPermissionDeniedAndLiveGuard() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsVMLaunchDenied-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = FileIndexEngine(snapshotURL: tempDir.appendingPathComponent("snapshot.json"), frecencyStore: nil)
        let manager = MockLaunchAtLoginManager()
        manager.errorToThrow = LaunchAtLoginError.approvalOrPermissionDenied(isEnabling: true)

        let viewModel = SettingsViewModel(
            settingsStore: store,
            indexEngine: engine,
            launchAtLoginManager: manager
        )
        viewModel.setLaunchAtLogin(true)
        #expect(viewModel.config.launchAtLogin == false)
        #expect(viewModel.showOpenLoginItemsAction == true)
        #expect(viewModel.lastErrorMessage?.contains("系统设置") == true)

        // When running inside xctest, LiveLaunchAtLoginManager detects non-.app bundle cleanly
        let liveManager = LiveLaunchAtLoginManager()
        #expect(liveManager.isRunningFromAppBundle == false)
        #expect(throws: LaunchAtLoginError.notRunningFromAppBundle) {
            try liveManager.setEnabled(true)
        }
    }
}
