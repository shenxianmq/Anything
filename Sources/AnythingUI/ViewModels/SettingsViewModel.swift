import AnythingCore
import Foundation
import Observation

@MainActor
@Observable
public final class SettingsViewModel {
    private struct ClosureLaunchAtLoginManager: LaunchAtLoginManaging, @unchecked Sendable {
        let handler: (Bool) throws -> Void

        var isRunningFromAppBundle: Bool { true }
        var status: LaunchAtLoginStatus { .notRegistered }

        func setEnabled(_ enabled: Bool) throws {
            try handler(enabled)
        }

        func openSystemSettings() {}
    }

    public let configStore: AppConfigStore
    public let indexEngine: any FileIndexManaging

    public var settingsStore: any SettingsStoring {
        configStore.settingsStore
    }

    public var config: SearchConfig {
        configStore.config
    }

    public private(set) var indexedEntryCount: Int = 0
    public private(set) var isRebuilding: Bool = false
    public private(set) var launchAtLoginRequiresApproval: Bool = false
    public private(set) var showOpenLoginItemsAction: Bool = false
    public var lastErrorMessage: String?

    public var onConfigChanged: ((SearchConfig) -> Void)?
    public var onApplyHotKey: ((HotKeySpec) throws -> Void)?
    public var onIndexChanged: (() -> Void)?

    private let launchAtLoginManager: any LaunchAtLoginManaging
    private let supportsSystemLaunchAtLoginSync: Bool

    public init(
        configStore: AppConfigStore,
        indexEngine: any FileIndexManaging,
        onConfigChanged: ((SearchConfig) -> Void)? = nil,
        launchAtLoginHandler: ((Bool) throws -> Void)? = nil,
        launchAtLoginManager: (any LaunchAtLoginManaging)? = nil
    ) {
        self.configStore = configStore
        self.indexEngine = indexEngine
        self.onConfigChanged = onConfigChanged
        if let launchAtLoginManager {
            self.launchAtLoginManager = launchAtLoginManager
            self.supportsSystemLaunchAtLoginSync = true
        } else if let launchAtLoginHandler {
            self.launchAtLoginManager = ClosureLaunchAtLoginManager(handler: launchAtLoginHandler)
            self.supportsSystemLaunchAtLoginSync = false
        } else {
            self.launchAtLoginManager = LiveLaunchAtLoginManager()
            self.supportsSystemLaunchAtLoginSync = true
        }
    }

    public convenience init(
        settingsStore: any SettingsStoring = JSONSettingsStore(),
        indexEngine: any FileIndexManaging,
        onConfigChanged: ((SearchConfig) -> Void)? = nil,
        launchAtLoginHandler: ((Bool) throws -> Void)? = nil,
        launchAtLoginManager: (any LaunchAtLoginManaging)? = nil
    ) {
        self.init(
            configStore: AppConfigStore(settingsStore: settingsStore),
            indexEngine: indexEngine,
            onConfigChanged: onConfigChanged,
            launchAtLoginHandler: launchAtLoginHandler,
            launchAtLoginManager: launchAtLoginManager
        )
    }

    public func reloadFromStore() async {
        switch configStore.reload() {
        case .success:
            lastErrorMessage = nil
        case .failure(let error):
            lastErrorMessage = "读取配置失败：\(error.localizedDescription)"
        }
        indexedEntryCount = await indexEngine.entryCount()
    }

    public func addFolder(url: URL) async {
        await addFolder(path: url.path)
    }

    public func addFolder(path: String) async {
        let normalized = IndexedFolder.normalizePath(path)
        guard !normalized.isEmpty else {
            lastErrorMessage = "目录路径不能为空。"
            return
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory), isDirectory.boolValue else {
            lastErrorMessage = "所选路径不是有效目录：\(normalized)"
            return
        }

        if config.indexedFolders.contains(where: { $0.path == normalized }) {
            lastErrorMessage = nil
            return
        }

        let folder = IndexedFolder(path: normalized)
        guard applyConfigUpdate({ $0.indexedFolders.append(folder) }, notifyImmediately: false) else {
            return
        }

        await indexEngine.updateConfiguration(folders: config.indexedFolders, exclusions: config.exclusions)
        await indexEngine.refreshFolder(folder)
        indexedEntryCount = await indexEngine.entryCount()
        onConfigChanged?(config)
        onIndexChanged?()
    }

    public func removeFolder(id: UUID) async {
        guard config.indexedFolders.contains(where: { $0.id == id }) else { return }

        guard applyConfigUpdate({ $0.indexedFolders.removeAll { $0.id == id } }, notifyImmediately: false) else {
            return
        }

        await indexEngine.updateConfiguration(folders: config.indexedFolders, exclusions: config.exclusions)
        indexedEntryCount = await indexEngine.entryCount()
        onConfigChanged?(config)
        onIndexChanged?()
    }

    public func discoverCloudStorageFolders() -> [URL] {
        let cloudRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/CloudStorage", isDirectory: true)
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: cloudRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return children.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public var hasAllRecommendedBuildExclusions: Bool {
        let existing = Set(config.exclusions.excludedFolders.map { $0.lowercased() })
        return ExclusionRules.recommendedBuildExcludedFolders.allSatisfy {
            existing.contains($0.lowercased())
        }
    }

    public func addRecommendedBuildExclusions() async {
        let existing = Set(config.exclusions.excludedFolders.map { $0.lowercased() })
        let missing = ExclusionRules.recommendedBuildExcludedFolders.filter {
            !existing.contains($0.lowercased())
        }
        guard !missing.isEmpty else { return }
        await applyExclusionChange {
            $0.exclusions.excludedFolders.append(contentsOf: missing)
        }
    }

    public func addExcludedFolder(_ pattern: String) async {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !config.exclusions.excludedFolders.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        await applyExclusionChange { $0.exclusions.excludedFolders.append(trimmed) }
    }

    public func removeExcludedFolder(_ pattern: String) async {
        guard config.exclusions.excludedFolders.contains(pattern) else { return }
        await applyExclusionChange { $0.exclusions.excludedFolders.removeAll { $0 == pattern } }
    }

    public func addExcludedFilename(_ pattern: String) async {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !config.exclusions.excludedFilenames.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        await applyExclusionChange { $0.exclusions.excludedFilenames.append(trimmed) }
    }

    public func removeExcludedFilename(_ pattern: String) async {
        guard config.exclusions.excludedFilenames.contains(pattern) else { return }
        await applyExclusionChange { $0.exclusions.excludedFilenames.removeAll { $0 == pattern } }
    }

    public func addExcludedKeyword(_ pattern: String) async {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !config.exclusions.excludedKeywords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            return
        }
        await applyExclusionChange { $0.exclusions.excludedKeywords.append(trimmed) }
    }

    public func removeExcludedKeyword(_ pattern: String) async {
        guard config.exclusions.excludedKeywords.contains(pattern) else { return }
        await applyExclusionChange { $0.exclusions.excludedKeywords.removeAll { $0 == pattern } }
    }

    public func setLayoutMode(_ mode: PanelLayoutMode) {
        guard config.layoutMode != mode else { return }
        _ = applyConfigUpdate { $0.layoutMode = mode }
    }

    public func setThemeAccent(_ accent: ThemeAccent) {
        guard config.themeAccent != accent else { return }
        _ = applyConfigUpdate { $0.themeAccent = accent }
    }

    public var isDefaultPanelAppearance: Bool {
        abs(config.lightPanelBorderWidth - SearchConfig.defaultLightPanelBorderWidth) < 0.001
            && abs(config.darkPanelBorderWidth - SearchConfig.defaultDarkPanelBorderWidth) < 0.001
            && abs(config.lightPanelTransparency - SearchConfig.defaultLightPanelTransparency) < 0.001
            && abs(config.darkPanelTransparency - SearchConfig.defaultDarkPanelTransparency) < 0.001
    }

    public func setLightPanelBorderWidth(_ width: Double) {
        let clamped = SearchConfig.clampPanelBorderWidth(
            width,
            default: SearchConfig.defaultLightPanelBorderWidth
        )
        guard abs(config.lightPanelBorderWidth - clamped) >= 0.001 else { return }
        _ = applyConfigUpdate { $0.lightPanelBorderWidth = clamped }
    }

    public func setDarkPanelBorderWidth(_ width: Double) {
        let clamped = SearchConfig.clampPanelBorderWidth(
            width,
            default: SearchConfig.defaultDarkPanelBorderWidth
        )
        guard abs(config.darkPanelBorderWidth - clamped) >= 0.001 else { return }
        _ = applyConfigUpdate { $0.darkPanelBorderWidth = clamped }
    }

    public func setLightPanelTransparency(_ transparency: Double) {
        let clamped = SearchConfig.clampPanelTransparency(
            transparency,
            default: SearchConfig.defaultLightPanelTransparency
        )
        guard abs(config.lightPanelTransparency - clamped) >= 0.001 else { return }
        _ = applyConfigUpdate { $0.lightPanelTransparency = clamped }
    }

    public func setDarkPanelTransparency(_ transparency: Double) {
        let clamped = SearchConfig.clampPanelTransparency(
            transparency,
            default: SearchConfig.defaultDarkPanelTransparency
        )
        guard abs(config.darkPanelTransparency - clamped) >= 0.001 else { return }
        _ = applyConfigUpdate { $0.darkPanelTransparency = clamped }
    }

    public func resetPanelAppearanceToDefault() {
        guard !isDefaultPanelAppearance else { return }
        _ = applyConfigUpdate {
            $0.lightPanelBorderWidth = SearchConfig.defaultLightPanelBorderWidth
            $0.darkPanelBorderWidth = SearchConfig.defaultDarkPanelBorderWidth
            $0.lightPanelTransparency = SearchConfig.defaultLightPanelTransparency
            $0.darkPanelTransparency = SearchConfig.defaultDarkPanelTransparency
        }
    }

    public func setRememberLastQuery(_ enabled: Bool) {
        guard config.rememberLastQuery != enabled else { return }
        _ = applyConfigUpdate { config in
            config.rememberLastQuery = enabled
            if !enabled {
                config.lastQuery = ""
            }
        }
    }

    public func setShowHiddenFiles(_ enabled: Bool) {
        guard config.showHiddenFiles != enabled else { return }
        _ = applyConfigUpdate { $0.showHiddenFiles = enabled }
    }

    public func setThemeMode(_ mode: ThemeMode) {
        guard config.themeMode != mode else { return }
        _ = applyConfigUpdate { $0.themeMode = mode }
    }

    public func addQuickExtension(_ raw: String) {
        let parsed = SearchConfig.normalizeQuickExtensionInput(raw)
        guard !parsed.isEmpty else { return }
        let updated = SearchConfig.normalizeQuickExtensions(config.quickExtensions + parsed)
        guard updated != config.quickExtensions else { return }
        _ = applyConfigUpdate { $0.quickExtensions = updated }
    }

    public func removeQuickExtension(_ ext: String) {
        let targets = Set(SearchConfig.normalizeQuickExtensionInput(ext))
        guard !targets.isEmpty else { return }
        let updated = config.quickExtensions.filter { !targets.contains($0.lowercased()) }
        guard updated != config.quickExtensions else { return }
        _ = applyConfigUpdate { $0.quickExtensions = updated }
    }

    public func resetQuickExtensionsToDefault() {
        guard config.quickExtensions != SearchConfig.defaultQuickExtensions else { return }
        _ = applyConfigUpdate { $0.quickExtensions = SearchConfig.defaultQuickExtensions }
    }

    public func setHotKey(_ spec: HotKeySpec) {
        let previousHotKey = config.hotKey
        if let onApplyHotKey {
            do {
                try onApplyHotKey(spec)
            } catch {
                lastErrorMessage = error.localizedDescription
                return
            }
        }

        guard previousHotKey != spec else {
            lastErrorMessage = nil
            return
        }

        switch configStore.update({ $0.hotKey = spec }) {
        case .success(let updated):
            lastErrorMessage = nil
            onConfigChanged?(updated)
        case .failure(let error):
            try? onApplyHotKey?(previousHotKey)
            lastErrorMessage = "保存配置失败：\(error.localizedDescription)"
        }
    }

    public func syncLaunchAtLoginStatus() {
        guard supportsSystemLaunchAtLoginSync, launchAtLoginManager.isRunningFromAppBundle else {
            return
        }
        let status = launchAtLoginManager.status
        launchAtLoginRequiresApproval = (status == .requiresApproval)
        let isRegistered = (status == .enabled || status == .requiresApproval)
        if status == .enabled {
            showOpenLoginItemsAction = false
        } else if status == .requiresApproval {
            showOpenLoginItemsAction = true
        }

        guard config.launchAtLogin != isRegistered else {
            return
        }
        guard configStore.loadError == nil else {
            return
        }
        if case .success(let updated) = configStore.update({ $0.launchAtLogin = isRegistered }) {
            onConfigChanged?(updated)
        }
    }

    public func openLoginItemsSettings() {
        launchAtLoginManager.openSystemSettings()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard config.launchAtLogin != enabled else { return }
        do {
            try launchAtLoginManager.setEnabled(enabled)
        } catch {
            let currentStatus = launchAtLoginManager.status
            launchAtLoginRequiresApproval = (currentStatus == .requiresApproval)
            if let loginError = error as? LaunchAtLoginError,
               case .approvalOrPermissionDenied = loginError {
                showOpenLoginItemsAction = true
            } else {
                showOpenLoginItemsAction = launchAtLoginRequiresApproval
            }
            lastErrorMessage = "设置登录启动失败：\(error.localizedDescription)"
            return
        }

        switch configStore.update({ $0.launchAtLogin = enabled }) {
        case .success(let updated):
            let currentStatus = launchAtLoginManager.status
            launchAtLoginRequiresApproval = (currentStatus == .requiresApproval)
            showOpenLoginItemsAction = launchAtLoginRequiresApproval
            lastErrorMessage = nil
            onConfigChanged?(updated)
        case .failure(let error):
            try? launchAtLoginManager.setEnabled(!enabled)
            let currentStatus = launchAtLoginManager.status
            launchAtLoginRequiresApproval = (currentStatus == .requiresApproval)
            showOpenLoginItemsAction = launchAtLoginRequiresApproval
            lastErrorMessage = "保存配置失败：\(error.localizedDescription)"
        }
    }

    public func rebuildIndexNow() async {
        guard !isRebuilding else { return }
        isRebuilding = true
        defer { isRebuilding = false }

        await indexEngine.updateConfiguration(folders: config.indexedFolders, exclusions: config.exclusions)
        await indexEngine.rebuildIndex()
        indexedEntryCount = await indexEngine.entryCount()
        onIndexChanged?()
    }

    public func refreshEntryCount() async {
        indexedEntryCount = await indexEngine.entryCount()
    }

    private func applyExclusionChange(_ mutate: (inout SearchConfig) -> Void) async {
        guard applyConfigUpdate(mutate, notifyImmediately: false) else {
            return
        }
        await indexEngine.updateConfiguration(folders: config.indexedFolders, exclusions: config.exclusions)
        await indexEngine.rebuildIndex()
        indexedEntryCount = await indexEngine.entryCount()
        onConfigChanged?(config)
        onIndexChanged?()
    }

    @discardableResult
    private func applyConfigUpdate(
        _ mutate: (inout SearchConfig) -> Void,
        notifyImmediately: Bool = true
    ) -> Bool {
        switch configStore.update(mutate) {
        case .success(let updated):
            lastErrorMessage = nil
            if notifyImmediately {
                onConfigChanged?(updated)
            }
            return true
        case .failure(let error):
            lastErrorMessage = "保存配置失败：\(error.localizedDescription)"
            return false
        }
    }
}
