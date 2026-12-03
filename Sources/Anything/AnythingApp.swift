import AppKit
import AnythingCore
import AnythingUI
import SwiftUI

@main
@MainActor
final class AnythingAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let settingsStore = JSONSettingsStore()
    private let indexEngine = FileIndexEngine()
    private let hotKeyManager = CarbonHotKeyManager()

    private var configStore: AppConfigStore!
    private var searchViewModel: SearchViewModel!
    private var settingsViewModel: SettingsViewModel!
    private var panelController: SearchPanelController!

    private var statusItem: NSStatusItem?
    private var statusPopover: NSPopover?
    private var settingsWindow: NSWindow?
    private var deferredReconcileTask: Task<Void, Never>?

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AnythingAppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()

        configStore = AppConfigStore(settingsStore: settingsStore)
        let initialConfig = configStore.config

        searchViewModel = SearchViewModel(
            indexEngine: indexEngine,
            configStore: configStore
        )
        panelController = SearchPanelController(
            viewModel: searchViewModel,
            hotKeyManager: hotKeyManager
        )
        settingsViewModel = SettingsViewModel(
            configStore: configStore,
            indexEngine: indexEngine
        )
        settingsViewModel.syncLaunchAtLoginStatus()
        if let startupHotKeyError = panelController.hotKeyRegistrationError {
            settingsViewModel.lastErrorMessage = startupHotKeyError.localizedDescription
        }

        panelController.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        settingsViewModel.onApplyHotKey = { [weak self] spec in
            guard let self else { return }
            if spec != self.panelController.activeHotKey {
                try self.panelController.applyHotKey(spec)
            }
        }
        settingsViewModel.onIndexChanged = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.searchViewModel.refreshAfterIndexChange()
            }
        }
        configStore.addObserver(owner: self) { [weak self] newConfig in
            self?.applyAppearanceAndLayout(for: newConfig)
        }

        applyAppearanceAndLayout(for: initialConfig)
        setupStatusItem()

        let isAutomatedLaunch = ProcessInfo.processInfo.environment["ANYTHING_SETTINGS_PATH"] != nil
            || ProcessInfo.processInfo.arguments.contains("--background")
        if !isAutomatedLaunch {
            DispatchQueue.main.async { [weak self] in
                self?.openSearchPanel()
            }
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.indexEngine.updateConfiguration(
                folders: initialConfig.indexedFolders,
                exclusions: initialConfig.exclusions
            )
            await self.refreshEntryCountsOnMain()

            guard !initialConfig.indexedFolders.isEmpty else { return }

            let hasMatchingSnapshot = await self.indexEngine.hasMatchingSnapshot(
                for: initialConfig.indexedFolders,
                exclusions: initialConfig.exclusions
            )
            if hasMatchingSnapshot {
                let engine = self.indexEngine
                self.deferredReconcileTask = Task.detached(priority: .background) { [weak self] in
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled else { return }
                    await engine.rebuildIndex()
                    guard !Task.isCancelled else { return }
                    await self?.refreshEntryCountsOnMain()
                }
            } else {
                await self.indexEngine.rebuildIndex()
                await self.refreshEntryCountsOnMain()
            }
        }
    }

    private func refreshEntryCountsOnMain() async {
        await searchViewModel.refreshEntryCount()
        await settingsViewModel.refreshEntryCount()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSearchPanel()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        deferredReconcileTask?.cancel()
        deferredReconcileTask = nil
        hotKeyManager.unregister()
        indexEngine.flushPendingSnapshotSync()
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(title: "关于 Anything", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出 Anything", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "Anything.StatusItem"
        item.isVisible = true
        if let button = item.button {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let image = NSImage(
                systemSymbolName: "magnifyingglass",
                accessibilityDescription: "Anything"
            )?.withSymbolConfiguration(symbolConfig)
            image?.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
            button.toolTip = "Anything"
            button.setAccessibilityLabel("Anything")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(for: sender)
            return
        }
        togglePopover(relativeTo: sender)
    }

    private func showContextMenu(for button: NSStatusBarButton) {
        statusPopover?.performClose(nil)

        let menu = NSMenu()
        let titleItem = NSMenuItem(title: "Anything — 纯本地文件搜索", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(NSMenuItem.separator())

        let searchItem = NSMenuItem(title: "打开搜索面板", action: #selector(openSearchPanel), keyEquivalent: "")
        searchItem.target = self
        menu.addItem(searchItem)

        let rebuildItem = NSMenuItem(title: "重建索引", action: #selector(rebuildIndexAction), keyEquivalent: "")
        rebuildItem.target = self
        menu.addItem(rebuildItem)

        let settingsItem = NSMenuItem(title: "偏好设置...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: "关于 Anything", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 Anything", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    private func togglePopover(relativeTo button: NSStatusBarButton) {
        if let popover = statusPopover, popover.isShown {
            popover.performClose(nil)
            return
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = AnythingTheme.nsAppearance(for: configStore.config.themeMode)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                indexedFolderCount: configStore.config.indexedFolders.count,
                indexedEntryCount: settingsViewModel.indexedEntryCount,
                hotKeySpec: configStore.config.hotKey,
                onOpenSearch: { [weak self] in
                    self?.statusPopover?.performClose(nil)
                    self?.openSearchPanel()
                },
                onRebuildIndex: { [weak self] in
                    self?.statusPopover?.performClose(nil)
                    self?.rebuildIndexAction()
                },
                onOpenSettings: { [weak self] in
                    self?.statusPopover?.performClose(nil)
                    self?.openSettings()
                },
                onOpenAbout: { [weak self] in
                    self?.statusPopover?.performClose(nil)
                    self?.showAbout()
                },
                onQuit: { [weak self] in
                    self?.quitApp()
                }
            )
        )
        statusPopover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    private func applyAppearanceAndLayout(for config: SearchConfig) {
        AnythingTheme.apply(
            mode: config.themeMode,
            accent: config.themeAccent,
            lightPanelBorderWidth: config.lightPanelBorderWidth,
            darkPanelBorderWidth: config.darkPanelBorderWidth,
            lightPanelTransparency: config.lightPanelTransparency,
            darkPanelTransparency: config.darkPanelTransparency,
            to: panelController.panel
        )
        if let settingsWindow {
            settingsWindow.appearance = AnythingTheme.nsAppearance(for: config.themeMode)
        }
        if let statusPopover {
            statusPopover.appearance = AnythingTheme.nsAppearance(for: config.themeMode)
        }

        panelController.applyLayoutMode(config.layoutMode)
    }

    @objc private func openSearchPanel() {
        panelController.showPanel()
    }

    @objc private func rebuildIndexAction() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.settingsViewModel.rebuildIndexNow()
        }
    }

    @objc private func openSettings() {
        panelController.hidePanel()
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(viewModel: settingsViewModel))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Anything 偏好设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.appearance = AnythingTheme.nsAppearance(for: configStore.config.themeMode)
            window.center()
            settingsWindow = window
        }

        NSApp.activate(ignoringOtherApps: true)
        settingsViewModel.syncLaunchAtLoginStatus()
        settingsWindow?.makeKeyAndOrderFront(nil)
        Task { @MainActor [weak self] in
            await self?.settingsViewModel.refreshEntryCount()
        }
    }

    @objc private func showAbout() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineSpacing = 4

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraphStyle
        ]

        let repoURLString = "https://github.com/shenxianmq/Anything"
        let fullText = """
        纯本地极速文件与内容搜索工具，对标 Everything
        作者：shenxianmq
        开源仓库：\(repoURLString)
        """
        let credits = NSMutableAttributedString(string: fullText, attributes: baseAttributes)
        if let url = URL(string: repoURLString) {
            let nsText = fullText as NSString
            let range = nsText.range(of: repoURLString)
            if range.location != NSNotFound {
                credits.addAttribute(.link, value: url, range: range)
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    @objc private func quitApp() {
        hotKeyManager.unregister()
        NSApp.terminate(nil)
    }
}
