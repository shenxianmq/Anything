import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import Quartz
import XCTest

final class Tier3_CombinationTests: XCTestCase {
    // T3-01: F6 (Exclusions) x F6 (Hidden Toggle)
    func testT3_01_ExclusionsPlusHiddenToggle() async throws {
        let ws = try FixtureWorkspace(name: "t3-01")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Scope")
        try ws.writeText("Scope/.secret_env", content: "secret")
        try ws.writeText("Scope/.visible_env", content: "visible")
        try ws.writeText("Scope/node_modules/.cache", content: "cache")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFolders: ["node_modules"], excludedKeywords: ["secret"])
        )
        await engine.rebuildIndex()

        let envHits = await engine.search(SearchQuery(rawText: "env", includeHidden: true))
        let cacheHits = await engine.search(SearchQuery(rawText: "cache", includeHidden: true))
        XCTAssertEqual(envHits.map(\.entry.name), [".visible_env"])
        XCTAssertTrue(cacheHits.isEmpty)
    }

    // T3-02: F6 (Exclusions) x F7 (Pinyin)
    func testT3_02_ExclusionsPlusPinyinMatch() async throws {
        let ws = try FixtureWorkspace(name: "t3-02")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Docs")
        try ws.writeText("Docs/archive/项目方案.md", content: "archived")
        try ws.writeText("Docs/active/项目方案.md", content: "active")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFolders: ["archive"])
        )
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "xmfa"))
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits[0].entry.path.contains("/active/"))
    }

    // T3-03: F6 (Hidden Toggle) x F8 (Extension Filter)
    func testT3_03_HiddenTogglePlusExtensionFilter() async throws {
        let ws = try FixtureWorkspace(name: "t3-03")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Cfg")
        try ws.writeText("Cfg/.eslintrc.json", content: "{}")
        try ws.writeText("Cfg/package.json", content: "{}")
        try ws.writeText("Cfg/.hidden.md", content: "# hidden")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hiddenOff = await engine.search(SearchQuery(rawText: "", extensionFilters: ["json"], includeHidden: false))
        XCTAssertEqual(hiddenOff.map(\.entry.name), ["package.json"])

        let hiddenOn = await engine.search(SearchQuery(rawText: "", extensionFilters: ["json"], includeHidden: true))
        XCTAssertEqual(Set(hiddenOn.map(\.entry.name)), ["package.json", ".eslintrc.json"])
    }

    // T3-04: F7 (Pinyin) x F8 (Extension Filter)
    func testT3_04_PinyinPlusExtensionFilter() async throws {
        let ws = try FixtureWorkspace(name: "t3-04")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Reports")
        try ws.writeText("Reports/项目报告.md", content: "md")
        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: ["项目报告 PDF"])
        try ws.writeData("Reports/项目报告.pdf", data: pdfData)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.search(SearchQuery(rawText: "xmbg", extensionFilters: ["pdf"]))
        XCTAssertEqual(hits.map(\.entry.name), ["项目报告.pdf"])
    }

    // T3-05: F7 (Pinyin) x F9 (Content Search)
    func testT3_05_PinyinScopePlusContentSearch() async throws {
        let ws = try FixtureWorkspace(name: "t3-05")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Scoped")
        let designURL = try ws.writeText("Scoped/设计文档.md", content: "contains alpha_token here")
        let financeURL = try ws.writeText("Scoped/财务报表.md", content: "contains alpha_token too")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let nameFiltered = await engine.search(SearchQuery(rawText: "sjwd"))
        XCTAssertEqual(nameFiltered.map(\.entry.path), [designURL.path])

        let contentHits = await ContentScanner().scan(
            entries: nameFiltered.map(\.entry),
            query: "alpha_token",
            maxResults: 10
        )
        XCTAssertEqual(contentHits.map(\.entry.path), [designURL.path])
        XCTAssertFalse(contentHits.contains { $0.entry.path == financeURL.path })
    }

    // T3-06: F8 (Extension Filter) x F9 (Content Search)
    func testT3_06_ExtensionFilterPlusContentSearch() async throws {
        let ws = try FixtureWorkspace(name: "t3-06")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("Formats")
        try ws.writeText("Formats/notes.md", content: "CROSS_MATCH in md")
        try ws.writeText("Formats/code.swift", content: "let x = \"CROSS_MATCH\"")
        try ws.writeText("Formats/data.json", content: "{\"k\":\"CROSS_MATCH\"}")
        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: ["CROSS_MATCH inside PDF"])
        try ws.writeData("Formats/doc.pdf", data: pdfData)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: root.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let hits = await engine.searchContent(
            SearchQuery(rawText: "CROSS_MATCH", extensionFilters: ["swift", "pdf"], searchContent: true, maxResults: 20)
        )
        XCTAssertEqual(Set(hits.map(\.entry.name)), ["code.swift", "doc.pdf"])
    }

    // T3-07: F6 (Exclusions) x F9 (Content Search)
    func testT3_07_ExclusionsPlusContentSearch() async throws {
        let ws = try FixtureWorkspace(name: "t3-07")
        defer { ws.cleanup() }

        let root = try ws.makeDirectory("LeakCheck")
        try ws.writeText("LeakCheck/ignored_dir/leak.txt", content: "NEEDLE_SECRET")
        try ws.writeText("LeakCheck/draft_secret.md", content: "NEEDLE_SECRET")
        try ws.writeText("LeakCheck/public.md", content: "NEEDLE_SECRET")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: root.path)],
            exclusions: ExclusionRules(excludedFolders: ["ignored_dir"], excludedKeywords: ["secret"])
        )
        await engine.rebuildIndex()

        let hits = await engine.searchContent(SearchQuery(rawText: "NEEDLE_SECRET", searchContent: true))
        XCTAssertEqual(hits.map(\.entry.name), ["public.md"])
    }

    // T3-08: F5 (CloudStorage) x F8 (Extensions) x F9 (Content)
    func testT3_08_CloudStorageExtensionsPlusContentSearch() async throws {
        let ws = try FixtureWorkspace(name: "t3-08")
        defer { ws.cleanup() }

        let cloudRoot = try ws.makeDirectory("Library/CloudStorage/ProviderX")
        let localURL = try ws.writeText("Library/CloudStorage/ProviderX/local.md", content: "CLOUD_OK")
        let datalessURL = try ws.writeText("Library/CloudStorage/ProviderX/dataless.md", content: "CLOUD_OK")
        try ws.createIcloudPlaceholder(directory: "Library/CloudStorage/ProviderX", originalName: "RemoteNotes.md")
        let pngURL = try ws.writeData("Library/CloudStorage/ProviderX/image.png", data: Data("CLOUD_OK".utf8))

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: cloudRoot.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let mdHits = await engine.search(SearchQuery(rawText: "", extensionFilters: ["md"]))
        XCTAssertEqual(Set(mdHits.map(\.entry.name)), ["local.md", "dataless.md"])

        let icloudHidden = await engine.search(SearchQuery(rawText: "RemoteNotes", includeHidden: false))
        XCTAssertTrue(icloudHidden.isEmpty, ".icloud placeholder must be hidden when includeHidden is false")

        // Verify FileIndexEngine.searchContent filters extensions & skips .icloud placeholders (and image.png)
        let enginePlaceholderHits = await engine.searchContent(
            SearchQuery(rawText: "NSURL", includeHidden: true, searchContent: true, maxResults: 20)
        )
        XCTAssertTrue(enginePlaceholderHits.isEmpty, "FileIndexEngine.searchContent must skip .icloud placeholders")

        let engineMDHits = await engine.searchContent(
            SearchQuery(rawText: "CLOUD_OK", extensionFilters: ["md"], searchContent: true, maxResults: 20)
        )
        XCTAssertFalse(engineMDHits.contains { $0.entry.name == "image.png" || $0.entry.name.hasSuffix(".icloud") })

        // APFS SF_DATALESS flags cannot be synthesized without a FileProvider daemon or root privileges,
        // so we also verify ContentScanner.scan directly with an explicit isDataless: true FileEntry.
        let entries = [
            FileEntry(path: localURL.path, name: "local.md", size: 8, modifiedAt: 1, isDataless: false),
            FileEntry(path: datalessURL.path, name: "dataless.md", size: 8, modifiedAt: 1, isDataless: true),
            FileEntry(path: pngURL.path, name: "image.png", size: 8, modifiedAt: 1, isDataless: false)
        ]
        let contentHits = await ContentScanner().scan(
            entries: entries.filter { $0.extLower == "md" },
            query: "CLOUD_OK",
            maxResults: 10
        )
        XCTAssertEqual(contentHits.map(\.entry.name), ["local.md"])
    }

    // T3-09: F3 (Persistence) x F4 (Indexing) x F6 (Exclusions)
    func testT3_09_SettingsPersistenceIndexingAndExclusionsReload() async throws {
        let ws = try FixtureWorkspace(name: "t3-09")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("PersistedScope")
        try ws.writeText("PersistedScope/keep.swift", content: "keep")
        try ws.writeText("PersistedScope/build/drop.swift", content: "drop")

        let settingsURL = ws.fileURL("settings.json")
        let snapshotURL = ws.fileURL("snapshot.json")

        let store1 = JSONSettingsStore(fileURL: settingsURL)
        let config = SearchConfig(
            indexedFolders: [IndexedFolder(path: scope.path)],
            exclusions: ExclusionRules(excludedFolders: ["build"])
        )
        try store1.save(config)

        let engine1 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine1.updateConfiguration(folders: config.indexedFolders, exclusions: config.exclusions)
        await engine1.rebuildIndex()

        // Reload fresh instances
        let reloadedConfig = try JSONSettingsStore(fileURL: settingsURL).load()
        let engine2 = FileIndexEngine(snapshotURL: snapshotURL, frecencyStore: nil)
        await engine2.updateConfiguration(folders: reloadedConfig.indexedFolders, exclusions: reloadedConfig.exclusions)

        let keepHits = await engine2.search(SearchQuery(rawText: "keep"))
        let dropHits = await engine2.search(SearchQuery(rawText: "drop"))
        XCTAssertEqual(keepHits.map(\.entry.name), ["keep.swift"])
        XCTAssertTrue(dropHits.isEmpty)
    }

    // T3-10: F4 (FSEvents) x F6 (Exclusions + Hidden)
    func testT3_10_FSEventsRespectsExclusionsAndHiddenToggle() async throws {
        let ws = try FixtureWorkspace(name: "t3-10")
        defer { ws.cleanup() }

        let watchDir = try ws.makeDirectory("LiveRules")
        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchDir.path)],
            exclusions: ExclusionRules(excludedFolders: ["excluded_dir"])
        )
        await engine.rebuildIndex()

        try ws.writeText("LiveRules/new.txt", content: "new")
        try ws.writeText("LiveRules/.new_hidden.txt", content: "hidden")
        try ws.writeText("LiveRules/excluded_dir/ignored.txt", content: "ignored")

        let visibleArrived = await FixtureWorkspace.waitUntil(timeout: 3.5, pollInterval: 0.1) {
            let hits = await engine.search(SearchQuery(rawText: "new", includeHidden: false))
            let hiddenHits = await engine.search(SearchQuery(rawText: ".new_hidden", includeHidden: true))
            return hits.contains { $0.entry.name == "new.txt" } && hiddenHits.contains { $0.entry.name == ".new_hidden.txt" }
        }
        XCTAssertTrue(visibleArrived)

        let defaultQuery = await engine.search(SearchQuery(rawText: "new", includeHidden: false))
        XCTAssertEqual(defaultQuery.map(\.entry.name), ["new.txt"])

        let ignoredQuery = await engine.search(SearchQuery(rawText: "ignored", includeHidden: true))
        XCTAssertTrue(ignoredQuery.isEmpty)
    }

    // T3-11: F8 (Extensions) x F9 (Content) x F13 (SearchViewModel)
    @MainActor
    func testT3_11_ViewModelContentSearchCancellationOnFilterChange() async throws {
        let ws = try FixtureWorkspace(name: "t3-11")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("VMCancel")
        for i in 0..<300 {
            try ws.writeText("VMCancel/file_\(i).txt", content: "bulk filler text \(i)")
        }
        try ws.writeText("VMCancel/final_match.md", content: "LATEST_FILTER_SENTINEL")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        vm.searchContent = true
        vm.queryText = "bulk"
        let firstTask = Task { await vm.performSearch() }
        vm.extensionFilters = ["md"]
        vm.queryText = "LATEST_FILTER_SENTINEL"
        firstTask.cancel()
        await vm.performSearch()

        XCTAssertEqual(vm.results.map(\.entry.name), ["final_match.md"])
    }

    // T3-12: F12 (Floating/Pinned) x F13 (Quick Look)
    @MainActor
    func testT3_12_FloatingVsPinnedWithQuickLookFocusHandoff() async throws {
        let ws = try FixtureWorkspace(name: "t3-12")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("QLHandoff")
        try ws.writeText("QLHandoff/preview.txt", content: "hello")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        vm.queryText = "preview"
        await vm.performSearch()

        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
        defer {
            if let ql = QLPreviewPanel.shared(), ql.isVisible {
                ql.orderOut(nil)
            }
            controller.hidePanel()
        }

        controller.showPanel()
        XCTAssertFalse(controller.isPinned)

        controller.toggleQuickLook()
        let ql = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible after opening in unpinned mode")
        XCTAssertTrue(ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible, "Unpinned panel must stay open while Quick Look is open")

        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must close after second toggleQuickLook()")
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertFalse(controller.isPanelVisible)

        controller.showPanel()
        controller.togglePin()
        controller.toggleQuickLook()
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible after opening in pinned mode")
        XCTAssertTrue(ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must close after closing in pinned mode")
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible, "Pinned panel must stay open throughout")
    }

    // T3-13: F13 (Keyboard Nav) x F13 (Quick Look DataSource)
    @MainActor
    func testT3_13_KeyboardNavUpdatesQuickLookDataSourceDynamically() async throws {
        let ws = try FixtureWorkspace(name: "t3-13")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("QLNav")
        try ws.writeText("QLNav/one.txt", content: "1")
        try ws.writeText("QLNav/two.txt", content: "2")
        try ws.writeText("QLNav/three.txt", content: "3")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        vm.queryText = ".txt"
        await vm.performSearch()

        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
        controller.showPanel()
        defer {
            if let ql = QLPreviewPanel.shared(), ql.isVisible {
                ql.orderOut(nil)
            }
            controller.hidePanel()
        }

        controller.toggleQuickLook()
        let ql = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible after toggleQuickLook()")
        XCTAssertTrue(ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller)
        let firstURL = controller.quickLookController.previewPanel(ql, previewItemAt: 0)?.previewItemURL

        vm.moveSelectionDown()
        let secondURL = controller.quickLookController.previewPanel(ql, previewItemAt: 0)?.previewItemURL
        XCTAssertNotNil(firstURL)
        XCTAssertNotNil(secondURL)
        XCTAssertNotEqual(firstURL, secondURL)
        XCTAssertEqual(secondURL, vm.selectedPreviewURL)

        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must close after toggleQuickLook()")
    }

    // T3-14: F3 (Persistence) x F14 (Theme & Focus Ring)
    @MainActor
    func testT3_14_PersistedDarkThemeAndRestrainedFocusRing() throws {
        let ws = try FixtureWorkspace(name: "t3-14")
        defer { ws.cleanup() }

        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        try store.save(SearchConfig(themeMode: .dark))
        let loaded = try store.load()
        XCTAssertEqual(loaded.themeMode, .dark)

        let appearance = try XCTUnwrap(AnythingTheme.nsAppearance(for: loaded.themeMode))
        let canvasHex = try XCTUnwrap(AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: appearance))
        XCTAssertFalse(StaticGuardrailScanner.forbiddenHexTerms.contains(canvasHex))

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        let vm = SearchViewModel(indexEngine: engine, settingsStore: store)
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
        controller.panel.appearance = appearance
        controller.showPanel()
        defer { controller.hidePanel() }

        controller.panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.panel.contentView?.layoutSubtreeIfNeeded()

        var textFields: [NSTextField] = []
        func collect(_ view: NSView) {
            if let tf = view as? NSTextField, tf.isEditable {
                textFields.append(tf)
            }
            for sub in view.subviews {
                collect(sub)
            }
        }
        if let root = controller.panel.contentView {
            collect(root)
        }

        XCTAssertFalse(textFields.isEmpty, "Expected at least one editable search NSTextField in SearchPanelController.panel")
        for tf in textFields {
            XCTAssertEqual(tf.focusRingType, .none)
        }
    }

    // T3-15: F11 (Global Hotkey) x F12 (Panel) x F7 (Pinyin)
    @MainActor
    func testT3_15_HotkeySummonPanelAndPinyinSearch() async throws {
        let ws = try FixtureWorkspace(name: "t3-15")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("HotkeyPinyin")
        try ws.writeText("HotkeyPinyin/项目需求说明书.md", content: "spec")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        let mock = MockHotKeyManager()
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: mock)
        if !mock.isRegistered {
            try mock.register(spec: .defaultOptionSpace) {
                Task { @MainActor in controller.showPanel() }
            }
        }
        controller.hidePanel()
        mock.trigger()

        let shown = await FixtureWorkspace.waitUntil(timeout: 2.0, pollInterval: 0.05) {
            await MainActor.run { controller.isPanelVisible }
        }
        XCTAssertTrue(shown)

        vm.queryText = "xmxq"
        await vm.performSearch()
        XCTAssertEqual(vm.results.map(\.entry.name), ["项目需求说明书.md"])
        controller.hidePanel()
    }

    // T3-16: F6 (Exclusions) x F8 (Extensions) x F10 (Benchmark)
    func testT3_16_LargeCorpusExclusionsExtensionsUnder50msP95() async throws {
        let ws = try FixtureWorkspace(name: "t3-16")
        defer { ws.cleanup() }

        let corpusDir = try ws.makeDirectory("CorpusEx")
        let summary = try SyntheticCorpusGenerator.generate(in: corpusDir, totalFiles: 5_200, includeExcludedDirs: true)
        XCTAssertGreaterThan(summary.excludedFileCount, 500)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: corpusDir.path)],
            exclusions: ExclusionRules(excludedFolders: ["node_modules", ".git", "build"])
        )
        await engine.rebuildIndex()

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        for i in 0..<30 {
            let q = summary.sampleQueries[i % summary.sampleQueries.count]
            let elapsed = await clock.measure {
                let results = await engine.search(
                    SearchQuery(rawText: q, extensionFilters: ["swift", "md"], maxResults: 50)
                )
                XCTAssertTrue(results.allSatisfy {
                    let ext = $0.entry.extLower
                    return (ext == "swift" || ext == "md")
                        && !$0.entry.path.contains("/node_modules/")
                        && !$0.entry.path.contains("/.git/")
                        && !$0.entry.path.contains("/build/")
                })
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
        }

        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        XCTAssertLessThan(p95, 50.0, "Filtered excluded corpus p95 \(p95) ms >= 50 ms")
    }
}
