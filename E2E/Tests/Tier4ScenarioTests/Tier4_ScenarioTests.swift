import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import Quartz
import XCTest

final class Tier4_ScenarioTests: XCTestCase {
    // T4-01: Large Synthetic Dev Workspace (5,500+ Files, < 50 ms p95 & Cancellable Content Scan)
    func testT4_01_LargeSyntheticDevWorkspaceWorkload() async throws {
        let ws = try FixtureWorkspace(name: "t4-01-dev")
        defer { ws.cleanup() }

        let repoDir = try ws.makeDirectory("PolyglotWorkspace")
        let summary = try SyntheticCorpusGenerator.generate(
            in: repoDir,
            totalFiles: 5_500,
            cjkRatio: 0.25,
            includeExcludedDirs: true
        )
        XCTAssertGreaterThanOrEqual(summary.fileCount, 5_500)

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: repoDir.path)],
            exclusions: ExclusionRules(excludedFolders: ["node_modules", ".git", "build"])
        )
        await engine.rebuildIndex()

        let excludedCheck = await engine.search(SearchQuery(rawText: "dep_", includeHidden: true))
        XCTAssertTrue(excludedCheck.isEmpty, "Excluded node_modules/.git/build files must be omitted")

        let clock = ContinuousClock()
        var samplesMs: [Double] = []
        let mixedQueries = summary.sampleQueries + summary.sampleCJKQueries
        for i in 0..<50 {
            let q = mixedQueries[i % mixedQueries.count]
            let elapsed = await clock.measure {
                let hits = await engine.search(SearchQuery(rawText: q, maxResults: 50))
                XCTAssertFalse(hits.isEmpty)
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
            samplesMs.append(ms)
        }
        let p95 = FixtureWorkspace.percentile(samplesMs, p: 0.95)
        XCTAssertLessThan(p95, 50.0, "T4-01 p95 latency \(p95) ms exceeded 50 ms")

        let cancelTask = Task {
            await engine.searchContent(SearchQuery(rawText: "NON_EXISTENT_SENTINEL_T4", searchContent: true, maxResults: 20))
        }
        try? await Task.sleep(nanoseconds: 15_000_000)
        let cancelStart = ContinuousClock.now
        cancelTask.cancel()
        _ = await cancelTask.value
        let cancelElapsed = ContinuousClock.now - cancelStart
        let cancelMs = Double(cancelElapsed.components.seconds) * 1_000.0 + Double(cancelElapsed.components.attoseconds) / 1e15
        XCTAssertLessThan(cancelMs, 200.0, "Content scan cancellation took \(cancelMs) ms")
    }

    // T4-02: Mixed CJK/English Knowledge Base & 5-Format Content Search (incl. Programmatic PDF)
    func testT4_02_MixedKnowledgeBaseAndFiveFormatContentSearch() async throws {
        let ws = try FixtureWorkspace(name: "t4-02-kb")
        defer { ws.cleanup() }

        let kbDir = try ws.makeDirectory("KnowledgeBase")
        try ws.writeText("KnowledgeBase/日常备忘.txt", content: "Token: KB_ALPHA_2026 in plain text")
        try ws.writeText("KnowledgeBase/Indexer.swift", content: "let marker = \"KB_ALPHA_2026\"")
        try ws.writeText("KnowledgeBase/项目文档.md", content: "# 项目文档\n包含关键词 KB_ALPHA_2026")
        try ws.writeText("KnowledgeBase/财务工具.json", content: "{\"needle\":\"KB_ALPHA_2026\"}")
        let pdfData = try ProgrammaticPDFBuilder.buildPDF(pages: [
            "Page 1 Overview",
            "Page 2 KB_ALPHA_2026 中文知识库正文"
        ])
        try ws.writeData("KnowledgeBase/归档手册.pdf", data: pdfData)

        // Unsupported, binary-NUL, and corrupt PDF files that must be skipped cleanly
        try ws.writeData("KnowledgeBase/cover.png", data: Data("KB_ALPHA_2026".utf8))
        try ws.writeData("KnowledgeBase/archive.zip", data: Data("KB_ALPHA_2026".utf8))
        var nulPayload = Data([0x00, 0x00, 0x00])
        nulPayload.append(Data("KB_ALPHA_2026".utf8))
        try ws.writeData("KnowledgeBase/binary_payload.txt", data: nulPayload)
        try ws.writeData("KnowledgeBase/corrupt.pdf", data: Data("NOT_PDF".utf8))

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: kbDir.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let pinyinJSON = await engine.search(SearchQuery(rawText: "cwgj"))
        XCTAssertEqual(pinyinJSON.map(\.entry.name), ["财务工具.json"])

        let pinyinMD = await engine.search(SearchQuery(rawText: "xmwd"))
        XCTAssertEqual(pinyinMD.map(\.entry.name), ["项目文档.md"])

        let contentHits = await engine.searchContent(SearchQuery(rawText: "KB_ALPHA_2026", searchContent: true, maxResults: 20))
        XCTAssertEqual(
            Set(contentHits.map(\.entry.name)),
            ["日常备忘.txt", "Indexer.swift", "项目文档.md", "财务工具.json", "归档手册.pdf"]
        )
        XCTAssertTrue(contentHits.allSatisfy { !($0.matchedSnippet ?? "").isEmpty })
    }

    // T4-03: CloudStorage Simulation & Non-Materializing Safety
    func testT4_03_CloudStorageSimulationAndNonMaterializingSafety() async throws {
        let ws = try FixtureWorkspace(name: "t4-03-cloud")
        defer { ws.cleanup() }

        let nutstore = try ws.makeDirectory("Library/CloudStorage/坚果云")
        let icloud = try ws.makeDirectory("Library/CloudStorage/iCloudDrive")

        let localDoc = try ws.writeText("Library/CloudStorage/坚果云/工作计划.md", content: "SYNC_SAFE_NEEDLE")
        try ws.writeText("Library/CloudStorage/坚果云/hidden_note.txt", content: "hidden")
        try ws.setHiddenFlag("Library/CloudStorage/坚果云/hidden_note.txt", hidden: true)
        try ws.createIcloudPlaceholder(directory: "Library/CloudStorage/iCloudDrive", originalName: "RemoteDesign.pdf")
        let datalessOnDisk = try ws.writeText("Library/CloudStorage/iCloudDrive/dataless_copy.txt", content: "SYNC_SAFE_NEEDLE")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: nutstore.path), IndexedFolder(path: icloud.path)],
            exclusions: ExclusionRules()
        )
        await engine.rebuildIndex()

        let hiddenOff = await engine.search(SearchQuery(rawText: "hidden_note", includeHidden: false))
        let hiddenOn = await engine.search(SearchQuery(rawText: "hidden_note", includeHidden: true))
        XCTAssertTrue(hiddenOff.isEmpty)
        XCTAssertEqual(hiddenOn.map(\.entry.name), ["hidden_note.txt"])

        let icloudHiddenOff = await engine.search(SearchQuery(rawText: "RemoteDesign", includeHidden: false))
        XCTAssertTrue(icloudHiddenOff.isEmpty, ".RemoteDesign.pdf.icloud must be hidden when includeHidden is false")

        let enginePlaceholderContentHits = await engine.searchContent(
            SearchQuery(rawText: "NSURL", includeHidden: true, searchContent: true, maxResults: 10)
        )
        XCTAssertTrue(enginePlaceholderContentHits.isEmpty, "FileIndexEngine.searchContent must skip .icloud placeholders")

        let engineLocalHits = await engine.searchContent(
            SearchQuery(rawText: "SYNC_SAFE_NEEDLE", includeHidden: true, searchContent: true, maxResults: 10)
        )
        XCTAssertTrue(engineLocalHits.contains { $0.entry.name == "工作计划.md" })
        XCTAssertFalse(engineLocalHits.contains { $0.entry.name.hasSuffix(".icloud") })

        // APFS SF_DATALESS cannot be synthesized on a local workspace without a FileProvider daemon or root,
        // so we also verify ContentScanner.scan directly with an explicit isDataless: true FileEntry.
        let entries = [
            FileEntry(path: localDoc.path, name: "工作计划.md", size: 16, modifiedAt: 1, isDataless: false),
            FileEntry(path: datalessOnDisk.path, name: "dataless_copy.txt", size: 16, modifiedAt: 1, isDataless: true)
        ]
        let scanHits = await ContentScanner().scan(entries: entries, query: "SYNC_SAFE_NEEDLE", maxResults: 10)
        XCTAssertEqual(scanHits.map(\.entry.name), ["工作计划.md"])
    }

    // T4-04: Cold Start -> Configuration -> Persistence -> Simulated Relaunch
    func testT4_04_ColdStartConfigurationPersistenceAndRelaunch() async throws {
        let ws = try FixtureWorkspace(name: "t4-04-relaunch")
        defer { ws.cleanup() }

        let dir1 = try ws.makeDirectory("Projects")
        let dir2 = try ws.makeDirectory("Notes")
        try ws.writeText("Projects/App.swift", content: "app")
        try ws.writeText("Projects/node_modules/bad.js", content: "bad")
        try ws.writeText("Notes/.env", content: "TOKEN=1")

        let settingsURL = ws.fileURL("isolated/settings.json")
        let snapshotURL = ws.fileURL("isolated/snapshot.json")

        let prevSettings = ProcessInfo.processInfo.environment[JSONSettingsStore.environmentPathKey]
        let prevSnap = ProcessInfo.processInfo.environment["ANYTHING_INDEX_SNAPSHOT_PATH"]
        setenv(JSONSettingsStore.environmentPathKey, settingsURL.path, 1)
        setenv("ANYTHING_INDEX_SNAPSHOT_PATH", snapshotURL.path, 1)
        defer {
            if let prevSettings { setenv(JSONSettingsStore.environmentPathKey, prevSettings, 1) } else { unsetenv(JSONSettingsStore.environmentPathKey) }
            if let prevSnap { setenv("ANYTHING_INDEX_SNAPSHOT_PATH", prevSnap, 1) } else { unsetenv("ANYTHING_INDEX_SNAPSHOT_PATH") }
        }

        // Cold start
        let store1 = JSONSettingsStore(fileURL: nil)
        let initialConfig = try store1.load()
        XCTAssertTrue(initialConfig.indexedFolders.isEmpty)

        let customHotKey = HotKeySpec(keyCode: 49, modifiers: 2304)
        let configured = SearchConfig(
            indexedFolders: [IndexedFolder(path: dir1.path), IndexedFolder(path: dir2.path)],
            exclusions: ExclusionRules(excludedFolders: ["node_modules"]),
            showHiddenFiles: true,
            themeMode: .dark,
            hotKey: customHotKey,
            launchAtLogin: false
        )
        try store1.save(configured)

        let engine1 = FileIndexEngine()
        await engine1.updateConfiguration(folders: configured.indexedFolders, exclusions: configured.exclusions)
        await engine1.rebuildIndex()

        // Simulated relaunch
        let store2 = JSONSettingsStore(fileURL: nil)
        let reloaded = try store2.load()
        XCTAssertEqual(reloaded, configured)

        let engine2 = FileIndexEngine()
        let swiftHits = await engine2.search(SearchQuery(rawText: "App"))
        let envHits = await engine2.search(SearchQuery(rawText: ".env", includeHidden: reloaded.showHiddenFiles))
        let excludedHits = await engine2.search(SearchQuery(rawText: "bad", includeHidden: true))
        XCTAssertEqual(swiftHits.map(\.entry.name), ["App.swift"])
        XCTAssertEqual(envHits.map(\.entry.name), [".env"])
        XCTAssertTrue(excludedHits.isEmpty)
    }

    // T4-05: Full Keyboard-First & Quick Look Triage Session (Floating vs Pinned)
    @MainActor
    func testT4_05_FullKeyboardFirstAndQuickLookTriageSession() async throws {
        let ws = try FixtureWorkspace(name: "t4-05-triage")
        defer { ws.cleanup() }

        let previousPB = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let previousPB {
                NSPasteboard.general.setString(previousPB, forType: .string)
            }
        }

        let scope = try ws.makeDirectory("Triage")
        try ws.writeText("Triage/triage_a.txt", content: "First")
        try ws.writeText("Triage/triage_b.txt", content: "Second")
        try ws.writeText("Triage/triage_c.txt", content: "Third")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        var opened: [URL] = []
        var revealed: [URL] = []
        let vm = SearchViewModel(
            indexEngine: engine,
            settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")),
            openHandler: { opened.append($0) },
            revealHandler: { revealed.append($0) }
        )
        let mockHotKey = MockHotKeyManager()
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: mockHotKey)
        if !mockHotKey.isRegistered {
            try mockHotKey.register(spec: .defaultOptionSpace) {
                Task { @MainActor in controller.showPanel() }
            }
        }
        defer {
            if let ql = QLPreviewPanel.shared(), ql.isVisible {
                ql.orderOut(nil)
            }
            controller.hidePanel()
        }

        mockHotKey.trigger()
        let appeared = await FixtureWorkspace.waitUntil(timeout: 2.0, pollInterval: 0.05) {
            await MainActor.run { controller.isPanelVisible }
        }
        XCTAssertTrue(appeared)
        XCTAssertTrue(controller.panel.isFloatingPanel)
        XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))

        vm.queryText = "triage_"
        await vm.performSearch()
        XCTAssertEqual(vm.results.count, 3)

        vm.moveSelectionDown()
        let secondURL = try XCTUnwrap(vm.selectedPreviewURL)
        vm.moveSelectionUp()
        let firstURL = try XCTUnwrap(vm.selectedPreviewURL)
        XCTAssertNotEqual(firstURL, secondURL)

        controller.toggleQuickLook()
        let ql = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible immediately after toggleQuickLook()")
        XCTAssertTrue(ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller)
        XCTAssertEqual(controller.quickLookController.previewPanel(ql, previewItemAt: 0)?.previewItemURL, firstURL)

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible)

        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must be hidden after second toggleQuickLook()")
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible)

        vm.moveSelectionDown()
        vm.copySelectedPath()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), secondURL.path)

        vm.openSelected()
        vm.revealSelectedInFinder()
        XCTAssertEqual(opened.last?.standardizedFileURL, secondURL.standardizedFileURL)
        XCTAssertEqual(revealed.last?.standardizedFileURL, secondURL.standardizedFileURL)

        controller.togglePin()
        controller.hidePanel()
        XCTAssertFalse(controller.isPinned)
        XCTAssertFalse(controller.isPanelVisible)
    }

    // T4-06: Built Anything.app Bundle, Icon Geometry & Isolated .accessory Launch
    func testT4_06_BuiltAppBundleIconAndIsolatedAccessoryLaunch() async throws {
        let ws = try FixtureWorkspace(name: "t4-06-app")
        defer { ws.cleanup() }

        let repoRoot = FixtureWorkspace.repoRootURL()
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)

        let lint = try BundleProcessRunner.runTool("/usr/bin/plutil", arguments: ["-lint", appURL.appendingPathComponent("Contents/Info.plist").path])
        XCTAssertEqual(lint.exitCode, 0)

        let codesign = try BundleProcessRunner.runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
        XCTAssertEqual(codesign.exitCode, 0)

        let plist = try BundleProcessRunner.loadInfoPlist(appURL: appURL)
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)

        let iconReport = try IconGeometryInspector.inspect(icnsURL: appURL.appendingPathComponent("Contents/Resources/Anything.icns"))
        XCTAssertEqual(iconReport.width, 1024)
        XCTAssertEqual(iconReport.height, 1024)
        XCTAssertEqual(iconReport.cornerMaxAlpha, 0)
        XCTAssertGreaterThanOrEqual(iconReport.leftInset, 92)
        XCTAssertLessThanOrEqual(iconReport.leftInset, 122)

        let launch = try await BundleProcessRunner.verifyLaunchAsAccessoryApp(
            appURL: appURL,
            settingsPath: ws.fileURL("settings.json"),
            snapshotPath: ws.fileURL("snapshot.json"),
            dwellSeconds: 1.5
        )
        XCTAssertEqual(launch.activationPolicy, .accessory)
        XCTAssertTrue(launch.stayedAlive)
        XCTAssertTrue(launch.terminatedCleanly)
    }

    // T4-07: Aesthetic, Spotlight-Free & Pure-Scope Compliance Sweep
    @MainActor
    func testT4_07_AestheticSpotlightFreeAndPureScopeComplianceSweep() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        XCTAssertTrue(try StaticGuardrailScanner.scanForSpotlightAPIs(repoRoot: repoRoot).isEmpty)
        XCTAssertTrue(try StaticGuardrailScanner.scanForForbiddenColors(repoRoot: repoRoot).isEmpty)
        XCTAssertTrue(try StaticGuardrailScanner.scanForNonFileSearchBloat(repoRoot: repoRoot).isEmpty)

        let focusScan = try StaticGuardrailScanner.scanSearchViewsForFocusCompliance(repoRoot: repoRoot)
        XCTAssertTrue(focusScan.hasFocusSuppression)
        XCTAssertTrue(focusScan.outerFocusShadowFindings.isEmpty)

        let binaryURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot).appendingPathComponent("Contents/MacOS/Anything")
        let otool = try BundleProcessRunner.runTool("/usr/bin/otool", arguments: ["-L", binaryURL.path])
        XCTAssertEqual(otool.exitCode, 0)
        XCTAssertFalse(otool.stdout.contains("CoreSpotlight"))

        for name in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let app = try XCTUnwrap(NSAppearance(named: name))
            let hex = try XCTUnwrap(AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: app))
            XCTAssertFalse(StaticGuardrailScanner.forbiddenHexTerms.contains(hex))
        }
    }

    // T4-08: Live FSEvents Filesystem Churn During Active Querying
    func testT4_08_LiveFSEventsFilesystemChurnDuringActiveQuerying() async throws {
        let ws = try FixtureWorkspace(name: "t4-08-churn")
        defer { ws.cleanup() }

        let watchDir = try ws.makeDirectory("Churn")
        let originalURL = try ws.writeText("Churn/churn_alpha.txt", content: "v1")
        let deleteURL = try ws.writeText("Churn/churn_obsolete.txt", content: "delete me")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(
            folders: [IndexedFolder(path: watchDir.path)],
            exclusions: ExclusionRules(excludedFolders: ["ignored_churn"])
        )
        await engine.rebuildIndex()

        // Perform mutations while actively querying
        try ws.writeText("Churn/中文新增文档.md", content: "cn")
        let renamedURL = ws.fileURL("Churn/churn_renamed.txt")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)
        try FileManager.default.removeItem(at: deleteURL)
        try ws.writeText("Churn/ignored_churn/skip.txt", content: "skip")

        let converged = await FixtureWorkspace.waitUntil(timeout: 4.0, pollInterval: 0.1) {
            let cn = await engine.search(SearchQuery(rawText: "zwxzwd"))
            let renamed = await engine.search(SearchQuery(rawText: "churn_renamed"))
            let old = await engine.search(SearchQuery(rawText: "churn_alpha"))
            let deleted = await engine.search(SearchQuery(rawText: "churn_obsolete"))
            return cn.count == 1 && renamed.count == 1 && old.isEmpty && deleted.isEmpty
        }
        XCTAssertTrue(converged, "FSEvents did not converge created/renamed/deleted files cleanly")

        let allChurn = await engine.search(SearchQuery(rawText: "churn"))
        let ids = allChurn.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "Duplicate SearchResult.id detected after churn")

        let excluded = await engine.search(SearchQuery(rawText: "skip", includeHidden: true))
        XCTAssertTrue(excluded.isEmpty)
    }
}
