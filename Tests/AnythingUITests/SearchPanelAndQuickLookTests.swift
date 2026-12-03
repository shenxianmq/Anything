import AppKit
import AnythingCore
import Foundation
import QuickLookUI
import XCTest
@testable import AnythingUI

private final class MockHotKeyManager: HotKeyRegistering {
    private(set) var registeredSpecs: [HotKeySpec] = []
    private(set) var unregisterCount: Int = 0
    private var handler: (@Sendable () -> Void)?
    var failForSpecs: Set<HotKeySpec> = []

    func register(spec: HotKeySpec, handler: @escaping @Sendable () -> Void) throws {
        if failForSpecs.contains(spec) {
            throw HotKeyError.registrationFailed(-9878)
        }
        registeredSpecs.append(spec)
        self.handler = handler
    }

    func unregister() {
        unregisterCount += 1
        handler = nil
    }

    func simulateTrigger() {
        handler?()
    }
}

private final class PanelTestIndexEngine: FileIndexManaging, @unchecked Sendable {
    private let entries: [FileEntry]

    init(entries: [FileEntry]) {
        self.entries = entries
    }

    func updateConfiguration(folders: [IndexedFolder], exclusions: ExclusionRules) async {}
    func rebuildIndex() async {}
    func refreshFolder(_ folder: IndexedFolder) async {}
    func search(_ query: SearchQuery) async -> [SearchResult] {
        SearchScorer().score(entries: entries, query: query)
    }
    func searchContent(_ query: SearchQuery) async -> [SearchResult] { [] }
    func entryCount() async -> Int { entries.count }
}

/// Runs under XCTest rather than Swift Testing because `QLPreviewPanel` asynchronously
/// invokes `CFRunLoopStop(CFRunLoopGetMain())` during preview teardown, which causes
/// Swift Testing's single-pass `swift_task_asyncMainDrainQueue()` to `exit(0)` mid-suite.
@MainActor
final class SearchPanelAndQuickLookTests: XCTestCase {
    private func makeController(
        entries: [FileEntry] = [],
        hotKeyManager: MockHotKeyManager? = nil,
        tempDir: URL
    ) -> SearchPanelController {
        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = PanelTestIndexEngine(entries: entries)
        let viewModel = SearchViewModel(indexEngine: engine, settingsStore: store)
        return SearchPanelController(viewModel: viewModel, hotKeyManager: hotKeyManager)
    }

    func testFloatingPanelStyleAndRestrainedFocusRing() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelStyleTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = makeController(tempDir: tempDir)
        let panel = controller.panel

        XCTAssertTrue(panel is FloatingSearchPanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.hasShadow)

        let containerView = try XCTUnwrap(panel.contentView as? PanelContainerView)
        XCTAssertNotEqual(containerView.layer?.masksToBounds, true)
        XCTAssertEqual(containerView.subviews.count, 2)
        XCTAssertTrue(containerView.subviews[0] === controller.shadowView)
        XCTAssertTrue(containerView.subviews[1] === controller.visualEffectView)
        XCTAssertFalse(controller.shadowView.isOpaque)
        XCTAssertFalse(controller.shadowView.mouseDownCanMoveWindow)

        let visualEffectView = controller.visualEffectView
        XCTAssertEqual(visualEffectView.material, .hudWindow)
        XCTAssertEqual(visualEffectView.blendingMode, .behindWindow)
        XCTAssertEqual(visualEffectView.state, .active)
        XCTAssertFalse(visualEffectView.isEmphasized)
        XCTAssertNotNil(visualEffectView.maskImage)

        containerView.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.size, SearchPanelController.windowSize(for: .singleColumn))
        XCTAssertEqual(controller.shadowView.frame, containerView.bounds)
        XCTAssertEqual(visualEffectView.frame.size, SearchPanelController.panelSize(for: .singleColumn))
        XCTAssertEqual(visualEffectView.frame.origin.x, SearchPanelController.panelShadowInsets.left)
        XCTAssertEqual(visualEffectView.frame.origin.y, SearchPanelController.panelShadowInsets.bottom)

        let hostingView = try XCTUnwrap(visualEffectView.subviews.first)
        XCTAssertEqual(hostingView.frame, visualEffectView.bounds)

        controller.applyLayoutMode(.dualColumn)
        containerView.layoutSubtreeIfNeeded()
        XCTAssertEqual(panel.frame.size, SearchPanelController.windowSize(for: .dualColumn))
        XCTAssertEqual(controller.shadowView.frame, containerView.bounds)
        XCTAssertEqual(visualEffectView.frame.size, SearchPanelController.panelSize(for: .dualColumn))
        XCTAssertEqual(hostingView.frame, visualEffectView.bounds)
        XCTAssertEqual(hostingView.frame.size, SearchPanelController.panelSize(for: .dualColumn))

        let textField = RestrainedNSTextField()
        XCTAssertEqual(textField.focusRingType, .none)
        textField.focusRingType = .exterior
        XCTAssertEqual(textField.focusRingType, .none)

        let fieldEditor = try XCTUnwrap(controller.windowWillReturnFieldEditor(panel, to: textField) as? RestrainedFieldEditor)
        XCTAssertTrue(fieldEditor.isFieldEditor)
        XCTAssertNil(fieldEditor.textLayoutManager)
        XCTAssertEqual(fieldEditor.focusRingType, .none)
        XCTAssertEqual(fieldEditor.insertionPointColor, NSColor.textColor)
    }

    func testHotKeySummonAndPinBehavior() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelPinTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mockHotKey = MockHotKeyManager()
        let controller = makeController(hotKeyManager: mockHotKey, tempDir: tempDir)
        defer { controller.hidePanel() }

        XCTAssertEqual(mockHotKey.registeredSpecs, [.defaultOptionSpace])
        XCTAssertFalse(controller.isPanelVisible)

        // Simulate global hotkey trigger -> summon
        mockHotKey.simulateTrigger()
        for _ in 0..<20 where !controller.isPanelVisible {
            await Task.yield()
        }
        XCTAssertTrue(controller.isPanelVisible)

        // Unpinned: windowDidResignKey auto-hides
        XCTAssertFalse(controller.isPinned)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertFalse(controller.isPanelVisible)

        // Simulate hotkey again -> summon, then pin
        controller.showPanel()
        XCTAssertTrue(controller.isPanelVisible)
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)

        // Pinned: windowDidResignKey keeps panel visible
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible)

        // Pinned: handleEscape clears query text instead of hiding
        controller.viewModel.queryText = "report"
        controller.handleEscape()
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertTrue(controller.viewModel.queryText.isEmpty)

        // Unpin -> handleEscape hides panel
        controller.togglePin()
        XCTAssertFalse(controller.isPinned)
        controller.handleEscape()
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testQuickLookDataSourceAndForwarding() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelQLTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        let fileB = tempDir.appendingPathComponent("alpha_second.txt")
        try "first".write(to: fileA, atomically: true, encoding: .utf8)
        try "second".write(to: fileB, atomically: true, encoding: .utf8)

        let entries = [
            FileEntry(path: fileA.path, name: "alpha.txt"),
            FileEntry(path: fileB.path, name: "alpha_second.txt")
        ]

        let controller = makeController(entries: entries, tempDir: tempDir)
        defer { controller.hidePanel() }

        let floatingPanel = try XCTUnwrap(controller.panel as? FloatingSearchPanel)
        XCTAssertFalse(floatingPanel.acceptsPreviewPanelControl(nil))
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: nil), 0)

        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        XCTAssertEqual(controller.viewModel.results.count, 2)

        XCTAssertTrue(floatingPanel.acceptsPreviewPanelControl(nil))
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: nil), 1)

        let firstPreviewItem = try XCTUnwrap(controller.quickLookController.previewPanel(nil, previewItemAt: 0) as? URL)
        XCTAssertEqual(firstPreviewItem.standardizedFileURL, fileA.standardizedFileURL)

        controller.viewModel.moveSelectionDown()
        XCTAssertEqual(controller.quickLookController.currentPreviewURL?.standardizedFileURL, fileB.standardizedFileURL)

        let secondPreviewItem = try XCTUnwrap(controller.quickLookController.previewPanel(nil, previewItemAt: 0) as? URL)
        XCTAssertEqual(secondPreviewItem.standardizedFileURL, fileB.standardizedFileURL)
    }

    func testPrePopulatedViewModelSeedsAndSyncsQuickLookDataSource() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelPrePopulatedQLTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha_one.txt")
        let fileB = tempDir.appendingPathComponent("alpha_two.txt")
        try "first".write(to: fileA, atomically: true, encoding: .utf8)
        try "second".write(to: fileB, atomically: true, encoding: .utf8)

        let entries = [
            FileEntry(path: fileA.path, name: "alpha_one.txt"),
            FileEntry(path: fileB.path, name: "alpha_two.txt")
        ]

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = PanelTestIndexEngine(entries: entries)
        let vm = SearchViewModel(indexEngine: engine, settingsStore: store)
        vm.queryText = "alpha"
        await vm.performSearch()

        let expectedFirstURL = try XCTUnwrap(vm.selectedPreviewURL)
        XCTAssertEqual(expectedFirstURL.standardizedFileURL, fileA.standardizedFileURL)

        let controller = SearchPanelController(viewModel: vm)
        defer { controller.hidePanel() }

        let qlPanel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(controller.acceptsPreviewPanelControl(qlPanel))
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: qlPanel), 1)
        XCTAssertEqual(controller.quickLookController.previewPanel(qlPanel, previewItemAt: 0)?.previewItemURL, vm.selectedPreviewURL)

        // Also verify dataSource stays synced if onSelectionChange is reassigned/bypassed
        vm.onSelectionChange = nil
        vm.moveSelectionDown()
        let expectedSecondURL = try XCTUnwrap(vm.selectedPreviewURL)
        XCTAssertEqual(expectedSecondURL.standardizedFileURL, fileB.standardizedFileURL)
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: qlPanel), 1)
        XCTAssertEqual(controller.quickLookController.previewPanel(qlPanel, previewItemAt: 0)?.previewItemURL, vm.selectedPreviewURL)

        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: qlPanel), 1)
        XCTAssertEqual(controller.quickLookController.previewPanel(qlPanel, previewItemAt: 0)?.previewItemURL, vm.selectedPreviewURL)
    }

    func testQuickLookToggleOpenCloseReopenCloseDoesNotWedge() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelQLToggleCycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha_one.txt")
        let fileB = tempDir.appendingPathComponent("alpha_two.txt")
        try "first".write(to: fileA, atomically: true, encoding: .utf8)
        try "second".write(to: fileB, atomically: true, encoding: .utf8)

        let entries = [
            FileEntry(path: fileA.path, name: "alpha_one.txt"),
            FileEntry(path: fileB.path, name: "alpha_two.txt")
        ]

        let controller = makeController(entries: entries, tempDir: tempDir)
        defer { controller.hidePanel() }

        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        XCTAssertEqual(controller.viewModel.results.count, 2)

        let qlPanel = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertFalse(controller.isQuickLookVisible)

        // 1. Open
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        XCTAssertTrue(qlPanel.isVisible)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertTrue(qlPanel.dataSource === controller.quickLookController)
        XCTAssertTrue(qlPanel.delegate === controller.quickLookController)
        XCTAssertEqual(controller.quickLookController.previewPanel(qlPanel, previewItemAt: 0)?.previewItemURL?.standardizedFileURL, fileA.standardizedFileURL)

        // 2. Close
        controller.toggleQuickLook()
        XCTAssertFalse(controller.isQuickLookVisible)
        XCTAssertFalse(qlPanel.isVisible)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertNil(qlPanel.dataSource)
        XCTAssertNil(qlPanel.delegate)

        // 3. Re-open with next selection
        controller.viewModel.moveSelectionDown()
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        XCTAssertTrue(qlPanel.isVisible)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertTrue(qlPanel.dataSource === controller.quickLookController)
        XCTAssertTrue(qlPanel.delegate === controller.quickLookController)
        XCTAssertEqual(controller.quickLookController.previewPanel(qlPanel, previewItemAt: 0)?.previewItemURL?.standardizedFileURL, fileB.standardizedFileURL)

        // 4. Close again
        controller.toggleQuickLook()
        XCTAssertFalse(controller.isQuickLookVisible)
        XCTAssertFalse(qlPanel.isVisible)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertNil(qlPanel.dataSource)
        XCTAssertNil(qlPanel.delegate)
    }

    func testHandleEscapeAndWindowDidResignKeyRemainUnwedgedAfterQuickLookCycle() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelQLEscapeResign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        try "alpha".write(to: fileA, atomically: true, encoding: .utf8)

        let entries = [FileEntry(path: fileA.path, name: "alpha.txt")]
        let controller = makeController(entries: entries, tempDir: tempDir)
        defer { controller.hidePanel() }

        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        XCTAssertEqual(controller.viewModel.results.count, 1)

        // Open Quick Look
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        XCTAssertTrue(controller.isPanelVisible)

        // While Quick Look is open, unpinned resignKey keeps panel visible
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible)

        // Escape dismisses Quick Look first without hiding panel or clearing query
        controller.handleEscape()
        XCTAssertFalse(controller.isQuickLookVisible)
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertEqual(controller.viewModel.queryText, "alpha")

        // Pin panel: Escape clears non-empty queryText
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        controller.handleEscape()
        XCTAssertTrue(controller.viewModel.queryText.isEmpty)
        XCTAssertTrue(controller.isPanelVisible)

        // Unpin panel: windowDidResignKey hides panel
        controller.togglePin()
        XCTAssertFalse(controller.isPinned)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertFalse(controller.isPanelVisible)

        // Re-show, re-search, open & close Quick Look via toggleQuickLook, then unpinned Escape hides panel
        controller.showPanel()
        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        controller.toggleQuickLook()
        XCTAssertFalse(controller.isQuickLookVisible)
        controller.handleEscape()
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testWillCloseNotificationAndEndPreviewPanelControlClearQuickLookState() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelQLCloseObserver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        try "alpha".write(to: fileA, atomically: true, encoding: .utf8)

        let entries = [FileEntry(path: fileA.path, name: "alpha.txt")]
        let controller = makeController(entries: entries, tempDir: tempDir)
        defer { controller.hidePanel() }

        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        let qlPanel = try XCTUnwrap(QLPreviewPanel.shared())

        // Open Quick Look, then simulate NSWindow.willCloseNotification for qlPanel
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: qlPanel)
        XCTAssertFalse(controller.isQuickLookVisible)
        XCTAssertNil(qlPanel.dataSource)
        XCTAssertNil(qlPanel.delegate)

        // Re-open Quick Look, then invoke endPreviewPanelControl
        controller.toggleQuickLook()
        XCTAssertTrue(controller.isQuickLookVisible)
        controller.endPreviewPanelControl(qlPanel)
        XCTAssertFalse(controller.isQuickLookVisible)
        XCTAssertNil(qlPanel.dataSource)
        XCTAssertNil(qlPanel.delegate)
    }

    func testHotKeyStartupFailureAndPreserveOnFailedSwitch() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelHotKeyFailTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let conflictSpec = HotKeySpec(keyCode: 40, modifiers: 256)
        let mockHotKey = MockHotKeyManager()
        mockHotKey.failForSpecs = [.defaultOptionSpace, conflictSpec]

        let controller = makeController(hotKeyManager: mockHotKey, tempDir: tempDir)
        defer { controller.hidePanel() }

        XCTAssertNil(controller.activeHotKey)
        XCTAssertNotNil(controller.hotKeyRegistrationError)

        // Allow .defaultOptionSpace to register now
        mockHotKey.failForSpecs = [conflictSpec]
        try controller.applyHotKey(.defaultOptionSpace)
        XCTAssertEqual(controller.activeHotKey, .defaultOptionSpace)
        XCTAssertNil(controller.hotKeyRegistrationError)

        // Failing switch preserves activeHotKey == .defaultOptionSpace
        XCTAssertThrowsError(try controller.applyHotKey(conflictSpec)) { error in
            XCTAssertTrue(error is HotKeyError)
        }
        XCTAssertEqual(controller.activeHotKey, .defaultOptionSpace)
    }

    func testResignSearchInputFocusEnablesSpaceQuickLookAndTypingRefocuses() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelSpaceFocusTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        try "hello".write(to: fileA, atomically: true, encoding: .utf8)

        let entries = [FileEntry(path: fileA.path, name: "alpha.txt")]
        let controller = makeController(entries: entries, tempDir: tempDir)
        defer { controller.hidePanel() }

        controller.showPanel()
        controller.viewModel.queryText = "alpha"
        await controller.viewModel.performSearch()
        XCTAssertEqual(controller.viewModel.results.count, 1)

        // Simulate clicking a row -> resigns search input focus so panel is firstResponder
        controller.resignSearchInputFocus()
        XCTAssertTrue(controller.panel.firstResponder === controller.panel)
        XCTAssertFalse(controller.panel.firstResponder is NSTextView)

        let floatingPanel = try XCTUnwrap(controller.panel as? FloatingSearchPanel)
        let spaceEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: floatingPanel.windowNumber,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )

        XCTAssertFalse(controller.isQuickLookVisible)
        floatingPanel.keyDown(with: spaceEvent)
        XCTAssertTrue(controller.isQuickLookVisible)
        XCTAssertEqual(controller.viewModel.queryText, "alpha")

        // Dismiss Quick Look, then press a printable character -> should invoke refocus callback
        controller.toggleQuickLook()
        XCTAssertFalse(controller.isQuickLookVisible)

        var refocusedWithChar: String?
        floatingPanel.onRefocusSearchInput = { event in
            refocusedWithChar = event.characters
            return true
        }
        let charEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: floatingPanel.windowNumber,
                context: nil,
                characters: "x",
                charactersIgnoringModifiers: "x",
                isARepeat: false,
                keyCode: 7
            )
        )
        floatingPanel.keyDown(with: charEvent)
        XCTAssertEqual(refocusedWithChar, "x")
    }

    func testArrowNavigationInterceptsSpaceAndRespectsIME() throws {
        let panel = FloatingSearchPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100))
        let field = RestrainedNSTextField(frame: NSRect(x: 10, y: 10, width: 300, height: 24))
        field.stringValue = "report"

        var quickLookTriggers = 0
        var moveDownTriggers = 0
        var escapeTriggers = 0
        var textValue = "report"
        var focused = false

        let representable = RestrainedSearchField(
            text: .init(get: { textValue }, set: { textValue = $0 }),
            isFocused: .init(get: { focused }, set: { focused = $0 }),
            hasSelectedResult: { true },
            onMoveDown: { moveDownTriggers += 1 },
            onQuickLook: { quickLookTriggers += 1 },
            onEscape: { escapeTriggers += 1 }
        )
        let coordinator = representable.makeCoordinator()
        field.delegate = coordinator
        field.hasSelectedResult = { true }
        field.onQuickLook = { quickLookTriggers += 1 }

        panel.contentView?.addSubview(field)
        panel.makeFirstResponder(field)

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let spaceEvent = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )

        // Before arrow navigation: Space is NOT intercepted (allows multi-word search)
        XCTAssertFalse(field.didNavigateResults)
        XCTAssertFalse(field.shouldInterceptSpaceForQuickLook(event: spaceEvent))

        // Simulate Down arrow navigation via delegate command
        let handledDown = coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        XCTAssertTrue(handledDown)
        XCTAssertEqual(moveDownTriggers, 1)
        XCTAssertTrue(field.didNavigateResults)

        // After arrow navigation (non-IME): bare Space triggers Quick Look without inserting space
        XCTAssertTrue(field.shouldInterceptSpaceForQuickLook(event: spaceEvent))
        panel.sendEvent(spaceEvent)
        XCTAssertEqual(quickLookTriggers, 1)
        XCTAssertEqual(field.stringValue, "report")

        // During IME composition (hasMarkedText == true): Space, Down, Esc must NOT be intercepted
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(field.shouldInterceptSpaceForQuickLook(event: spaceEvent))
        XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(escapeTriggers, 0)
        editor.unmarkText()

        // Editing text resets didNavigateResults so subsequent Space types normally
        field.stringValue = "report2"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertFalse(field.didNavigateResults)
        XCTAssertFalse(field.shouldInterceptSpaceForQuickLook(event: spaceEvent))
    }

    func testFileIconCacheReusesCachedIcons() {
        let cache = FileIconCache.shared
        cache.reset()

        let folderA = FileEntry(path: "/nonexistent/cloud/folderA", name: "folderA", isDirectory: true, isDataless: true)
        let folderB = FileEntry(path: "/nonexistent/local/folderB", name: "folderB", isDirectory: true, isDataless: false)
        let folderIcon1 = cache.icon(for: folderA)
        let folderIcon2 = cache.icon(for: folderB)
        XCTAssertTrue(cache.hasCachedFolderIcon)
        XCTAssertTrue(folderIcon1 === folderIcon2)

        let swiftA = FileEntry(path: "/nonexistent/cloud/A.swift", name: "A.swift", isDataless: true)
        let swiftB = FileEntry(path: "/nonexistent/local/B.swift", name: "B.swift", isDataless: false)
        let swiftIcon1 = cache.icon(for: swiftA)
        let swiftIcon2 = cache.icon(for: swiftB)
        XCTAssertTrue(swiftIcon1 === swiftIcon2)
        XCTAssertEqual(cache.cachedExtensionCount, 1)

        let noExtA = FileEntry(path: "/nonexistent/Makefile", name: "Makefile")
        let noExtB = FileEntry(path: "/nonexistent/LICENSE", name: "LICENSE")
        let generic1 = cache.icon(for: noExtA)
        let generic2 = cache.icon(for: noExtB)
        XCTAssertTrue(cache.hasCachedGenericFileIcon)
        XCTAssertTrue(generic1 === generic2)

        // Dataless .app should NOT populate appBundleIcons (uses cached folder icon instead)
        let datalessApp = FileEntry(path: "/nonexistent/cloud/Demo.app", name: "Demo.app", isDirectory: true, isDataless: true)
        let datalessAppIcon = cache.icon(for: datalessApp)
        XCTAssertTrue(datalessAppIcon === folderIcon1)
        XCTAssertEqual(cache.cachedAppBundleCount, 0)

        // Local .app caches by path
        let localApp = FileEntry(path: "/System/Applications/Calculator.app", name: "Calculator.app", isDirectory: true, isDataless: false)
        let appIcon1 = cache.icon(for: localApp)
        let appIcon2 = cache.icon(for: localApp)
        XCTAssertTrue(appIcon1 === appIcon2)
        XCTAssertEqual(cache.cachedAppBundleCount, 1)
    }

    func testRememberLastQuerySelectAllAndClearBehavior() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelRememberQueryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha_report.md")
        try "alpha".write(to: fileA, atomically: true, encoding: .utf8)
        let entries = [FileEntry(path: fileA.path, name: "alpha_report.md")]

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = PanelTestIndexEngine(entries: entries)
        let viewModel = SearchViewModel(indexEngine: engine, settingsStore: store)
        let controller = SearchPanelController(viewModel: viewModel)
        defer { controller.hidePanel() }

        XCTAssertTrue(viewModel.rememberLastQuery)

        // Show panel, enter query, hide panel -> persists lastQuery
        controller.showPanel()
        viewModel.queryText = "alpha"
        await viewModel.performSearch()
        XCTAssertEqual(viewModel.results.count, 1)

        controller.hidePanel()
        XCTAssertEqual(viewModel.queryText, "alpha")
        XCTAssertEqual(try store.load().lastQuery, "alpha")

        // Re-show panel -> retains queryText and selects all text in the search field editor
        controller.showPanel()
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(viewModel.queryText, "alpha")
        if let editor = controller.panel.firstResponder as? NSTextView {
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: "alpha".utf16.count))
        }

        // Simulate app relaunch with rememberLastQuery == true -> restores lastQuery
        let relaunchedVM = SearchViewModel(indexEngine: engine, settingsStore: store)
        XCTAssertEqual(relaunchedVM.queryText, "alpha")

        // Disable rememberLastQuery via shared AppConfigStore -> hides/re-shows clear queryText & results
        let settingsVM = SettingsViewModel(configStore: viewModel.configStore, indexEngine: engine)
        settingsVM.setRememberLastQuery(false)
        XCTAssertFalse(viewModel.rememberLastQuery)
        XCTAssertTrue(viewModel.queryText.isEmpty)

        viewModel.queryText = "alpha"
        await viewModel.performSearch()
        XCTAssertEqual(viewModel.results.count, 1)

        controller.hidePanel()
        XCTAssertTrue(viewModel.queryText.isEmpty)
        XCTAssertTrue(viewModel.results.isEmpty)

        controller.showPanel()
        XCTAssertTrue(viewModel.queryText.isEmpty)
        XCTAssertEqual(try store.load().lastQuery, "")
    }

    func testCommandASelectsAllInSearchField() throws {
        let panel = FloatingSearchPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100))
        let field = RestrainedNSTextField(frame: NSRect(x: 10, y: 10, width: 300, height: 24))
        field.stringValue = "Anything文档"

        var copyPathTriggers = 0
        field.onCopyPath = { copyPathTriggers += 1 }

        panel.contentView?.addSubview(field)
        panel.makeFirstResponder(field)

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: field.stringValue.utf16.count, length: 0))
        XCTAssertEqual(editor.selectedRange().length, 0)

        let cmdA = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "a",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: 0
            )
        )
        XCTAssertTrue(field.performKeyEquivalent(with: cmdA))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: field.stringValue.utf16.count))

        // With text selected, Cmd+C copies field text rather than triggering onCopyPath
        let cmdC = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "c",
                charactersIgnoringModifiers: "c",
                isARepeat: false,
                keyCode: 8
            )
        )
        XCTAssertTrue(field.performKeyEquivalent(with: cmdC))
        XCTAssertEqual(copyPathTriggers, 0)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Anything文档")

        // With no selection, Cmd+C triggers onCopyPath
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        XCTAssertTrue(field.performKeyEquivalent(with: cmdC))
        XCTAssertEqual(copyPathTriggers, 1)
    }

    func testPanelLayoutModeResizesDynamicallyAndPersists() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelLayoutModeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        XCTAssertEqual(SearchPanelController.panelSize(for: .singleColumn), NSSize(width: 680, height: 480))
        XCTAssertEqual(SearchPanelController.panelSize(for: .dualColumn), NSSize(width: 880, height: 540))
        let insets = SearchPanelController.panelShadowInsets
        XCTAssertEqual(
            SearchPanelController.windowSize(for: .singleColumn),
            NSSize(width: 680 + insets.left + insets.right, height: 480 + insets.top + insets.bottom)
        )
        XCTAssertEqual(
            SearchPanelController.windowSize(for: .dualColumn),
            NSSize(width: 880 + insets.left + insets.right, height: 540 + insets.top + insets.bottom)
        )

        let sampleCardFrame = NSRect(x: 200, y: 150, width: 680, height: 480)
        let expandedWindowFrame = SearchPanelController.windowFrame(forCardFrame: sampleCardFrame)
        XCTAssertEqual(expandedWindowFrame.origin.x, sampleCardFrame.origin.x - insets.left)
        XCTAssertEqual(expandedWindowFrame.origin.y, sampleCardFrame.origin.y - insets.bottom)
        XCTAssertEqual(expandedWindowFrame.size, SearchPanelController.windowSize(for: .singleColumn))
        XCTAssertEqual(SearchPanelController.cardFrame(forWindowFrame: expandedWindowFrame), sampleCardFrame)

        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let configStore = AppConfigStore(settingsStore: store)
        let engine = PanelTestIndexEngine(entries: [])
        let viewModel = SearchViewModel(indexEngine: engine, configStore: configStore)
        let settingsVM = SettingsViewModel(configStore: configStore, indexEngine: engine)
        var observedModes: [PanelLayoutMode] = []
        configStore.addObserver { updated in
            observedModes.append(updated.layoutMode)
        }

        let controller = SearchPanelController(viewModel: viewModel)
        defer { controller.hidePanel() }

        XCTAssertEqual(controller.layoutMode, .singleColumn)
        XCTAssertEqual(controller.panel.frame.size, SearchPanelController.windowSize(for: .singleColumn))
        XCTAssertEqual(controller.visualEffectView.frame.size, SearchPanelController.panelSize(for: .singleColumn))

        controller.toggleLayoutMode()
        XCTAssertEqual(controller.layoutMode, .dualColumn)
        XCTAssertEqual(viewModel.layoutMode, .dualColumn)
        XCTAssertEqual(settingsVM.config.layoutMode, .dualColumn)
        XCTAssertEqual(controller.panel.frame.size, SearchPanelController.windowSize(for: .dualColumn))
        XCTAssertEqual(controller.visualEffectView.frame.size, SearchPanelController.panelSize(for: .dualColumn))
        XCTAssertEqual(observedModes, [.dualColumn])
        XCTAssertEqual(try store.load().layoutMode, .dualColumn)

        // Relaunch with persisted dualColumn starts directly at dualColumn window/card size
        let relaunchedVM = SearchViewModel(indexEngine: engine, settingsStore: store)
        let relaunchedController = SearchPanelController(viewModel: relaunchedVM)
        defer { relaunchedController.hidePanel() }
        XCTAssertEqual(relaunchedController.layoutMode, .dualColumn)
        XCTAssertEqual(relaunchedController.panel.frame.size, SearchPanelController.windowSize(for: .dualColumn))
        XCTAssertEqual(relaunchedController.visualEffectView.frame.size, SearchPanelController.panelSize(for: .dualColumn))

        // Changing layout via SettingsViewModel sharing configStore resizes panel automatically
        settingsVM.setLayoutMode(.singleColumn)
        XCTAssertEqual(controller.layoutMode, .singleColumn)
        XCTAssertEqual(controller.panel.frame.size, SearchPanelController.windowSize(for: .singleColumn))
        XCTAssertEqual(controller.visualEffectView.frame.size, SearchPanelController.panelSize(for: .singleColumn))

        // applyLayoutMode also works directly
        relaunchedController.applyLayoutMode(.singleColumn)
        XCTAssertEqual(relaunchedController.layoutMode, .singleColumn)
        XCTAssertEqual(relaunchedController.panel.frame.size, SearchPanelController.windowSize(for: .singleColumn))
        XCTAssertEqual(relaunchedController.visualEffectView.frame.size, SearchPanelController.panelSize(for: .singleColumn))
    }

    func testPanelOriginPlacesPanelAboveCenter() {
        let visibleFrame = NSRect(x: 59, y: 0, width: 1411, height: 924)

        let singleSize = SearchPanelController.panelSize(for: .singleColumn)
        let singleOrigin = SearchPanelController.panelOrigin(for: singleSize, in: visibleFrame)
        let singleTopGap = visibleFrame.maxY - (singleOrigin.y + singleSize.height)
        let singleBottomGap = singleOrigin.y - visibleFrame.minY
        XCTAssertEqual(singleOrigin.x, (visibleFrame.midX - singleSize.width / 2.0).rounded())
        XCTAssertLessThanOrEqual(abs(singleTopGap - (visibleFrame.height * SearchPanelController.panelTopOffsetRatio).rounded()), 1)
        XCTAssertGreaterThan(singleBottomGap, singleTopGap * 2)

        let dualSize = SearchPanelController.panelSize(for: .dualColumn)
        let dualOrigin = SearchPanelController.panelOrigin(for: dualSize, in: visibleFrame)
        let dualTopGap = visibleFrame.maxY - (dualOrigin.y + dualSize.height)
        let dualBottomGap = dualOrigin.y - visibleFrame.minY
        XCTAssertEqual(dualOrigin.x, (visibleFrame.midX - dualSize.width / 2.0).rounded())
        XCTAssertEqual(abs(dualTopGap - dualTopGap.rounded()), 0)
        XCTAssertLessThanOrEqual(abs(dualTopGap - singleTopGap), 1)
        XCTAssertGreaterThan(dualBottomGap, dualTopGap * 2)

        // Short screen still keeps bottom margin >= 24pt and top edge inside visibleFrame
        let compactFrame = NSRect(x: 0, y: 0, width: 1280, height: 580)
        let compactOrigin = SearchPanelController.panelOrigin(for: dualSize, in: compactFrame)
        XCTAssertGreaterThanOrEqual(compactOrigin.y, compactFrame.minY + 24)
        XCTAssertLessThanOrEqual(compactOrigin.y + dualSize.height, compactFrame.maxY)
    }

    func testPanelKeyCommandParsesAllContexts() throws {
        func keyEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], chars: String = "") throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: chars,
                    charactersIgnoringModifiers: chars,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }

        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(126), context: .panelNavigation), .moveUp)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(125), context: .panelNavigation), .moveDown)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(36), context: .panelNavigation), .submit)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(36, modifiers: [.command]), context: .panelNavigation), .reveal)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(8, modifiers: [.command], chars: "c"), context: .panelNavigation), .copyPath)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(49, chars: " "), context: .panelNavigation), .quickLook)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(16, modifiers: [.command], chars: "y"), context: .panelNavigation), .quickLook)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(53), context: .panelNavigation), .escape)

        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(8, modifiers: [.command], chars: "c"), context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: true)), .copy)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(8, modifiers: [.command], chars: "c"), context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: false)), .copyPath)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(49, chars: " "), context: .searchFieldEditing(allowSpaceQuickLook: true, hasTextSelection: false)), .quickLook)
        XCTAssertNil(PanelKeyCommand.parse(try keyEvent(49, chars: " "), context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: false)))
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(6, modifiers: [.command, .shift], chars: "z"), context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: false)), .redo)

        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(53), context: .quickLook), .quickLook)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(49, chars: " "), context: .quickLook), .quickLook)
        XCTAssertEqual(PanelKeyCommand.parse(try keyEvent(76, modifiers: [.command]), context: .quickLook), .reveal)

        // Effective modifiers ignore CapsLock / NumericPad / Function bits
        let cmdCapsLock = try keyEvent(36, modifiers: [.command, .capsLock], chars: "\r")
        let cmdNumericPad = try keyEvent(76, modifiers: [.command, .numericPad], chars: "\r")
        let cmdFunction = try keyEvent(36, modifiers: [.command, .function], chars: "\r")
        for event in [cmdCapsLock, cmdNumericPad, cmdFunction] {
            XCTAssertTrue(PanelKeyCommand.isCommandReturn(event))
            XCTAssertEqual(PanelKeyCommand.parse(event, context: .panelNavigation), .reveal)
            XCTAssertEqual(
                PanelKeyCommand.parse(
                    event,
                    context: .searchFieldEditing(allowSpaceQuickLook: false, hasTextSelection: false)
                ),
                .reveal
            )
            XCTAssertEqual(PanelKeyCommand.parse(event, context: .quickLook), .reveal)
        }
    }

    func testCommandReturnTriggersRevealWhileSearchFieldFocused() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelCmdReturnTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        try "hello".write(to: fileA, atomically: true, encoding: .utf8)
        let entries = [FileEntry(path: fileA.path, name: "alpha.txt")]

        var revealedURLs: [URL] = []
        let store = JSONSettingsStore(fileURL: tempDir.appendingPathComponent("settings.json"))
        let engine = PanelTestIndexEngine(entries: entries)
        let viewModel = SearchViewModel(
            indexEngine: engine,
            settingsStore: store,
            revealHandler: { url in revealedURLs.append(url) }
        )
        let controller = SearchPanelController(viewModel: viewModel)
        defer { controller.hidePanel() }

        controller.showPanel()
        viewModel.queryText = "alpha"
        await viewModel.performSearch()
        XCTAssertEqual(viewModel.results.count, 1)

        controller.panel.contentView?.layoutSubtreeIfNeeded()
        controller.refocusSearchInput()
        let fieldEditor = try XCTUnwrap(controller.panel.firstResponder as? NSTextView)
        XCTAssertTrue((fieldEditor.delegate as AnyObject) is RestrainedNSTextField)

        func makeCmdReturn(modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: controller.panel.windowNumber,
                    context: nil,
                    characters: "\r",
                    charactersIgnoringModifiers: "\r",
                    isARepeat: false,
                    keyCode: 36
                )
            )
        }

        // 1. performKeyEquivalent with normal Cmd+Return
        let cmdReturn = try makeCmdReturn(modifiers: [.command])
        XCTAssertTrue(controller.panel.performKeyEquivalent(with: cmdReturn))
        XCTAssertEqual(revealedURLs.count, 1)
        XCTAssertEqual(revealedURLs.last?.standardizedFileURL, fileA.standardizedFileURL)

        // 2. performKeyEquivalent with Cmd+Return + CapsLock
        let cmdReturnCapsLock = try makeCmdReturn(modifiers: [.command, .capsLock])
        XCTAssertTrue(controller.panel.performKeyEquivalent(with: cmdReturnCapsLock))
        XCTAssertEqual(revealedURLs.count, 2)
        XCTAssertEqual(revealedURLs.last?.standardizedFileURL, fileA.standardizedFileURL)

        // 3. sendEvent with Cmd+Return
        controller.panel.sendEvent(cmdReturn)
        XCTAssertEqual(revealedURLs.count, 3)
        XCTAssertEqual(revealedURLs.last?.standardizedFileURL, fileA.standardizedFileURL)
    }

    func testPanelShadowViewOffscreenBitmapLightAndDark() throws {
        let size = SearchPanelController.windowSize(for: .singleColumn)
        let insets = SearchPanelController.panelShadowInsets
        let width = Int(size.width)
        let height = Int(size.height)

        func renderShadow(appearanceName: NSAppearance.Name) throws -> NSBitmapImageRep {
            let view = PanelShadowView(
                frame: NSRect(origin: .zero, size: size),
                shadowInsets: insets,
                cornerRadius: AnythingTheme.panelCornerRadius
            )
            view.appearance = NSAppearance(named: appearanceName)

            let rep = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: width,
                    pixelsHigh: height,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = size
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            view.appearance?.performAsCurrentDrawingAppearance {
                view.draw(view.bounds)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func alphaAt(_ rep: NSBitmapImageRep, x: Int, y: Int) -> CGFloat {
            rep.colorAt(x: x, y: y)?.alphaComponent ?? -1
        }

        let cardLeft = Int(insets.left)
        let cardRight = width - Int(insets.right)
        // In NSBitmapImageRep (top-left origin): top inset is y = 0..<Int(insets.top)
        let cardTop = Int(insets.top)
        let cardBottom = height - Int(insets.bottom)
        let midX = (cardLeft + cardRight) / 2
        let midY = (cardTop + cardBottom) / 2
        let cornerR = Int(AnythingTheme.panelCornerRadius)

        func measureShadow(_ rep: NSBitmapImageRep, label: String) -> (centerMax: CGFloat, outerEdgeMax: CGFloat, canvasPerimeterMax: CGFloat, bottomDecay: [CGFloat]) {
            // 1. Card interior center & inner rim (2px inside card edges)
            let interiorPoints: [(Int, Int)] = [
                (midX, midY),
                (midX, cardTop + 2),
                (midX, cardBottom - 3),
                (cardLeft + 2, midY),
                (cardRight - 3, midY),
                (cardLeft + cornerR, cardTop + cornerR),
                (cardRight - cornerR - 1, cardTop + cornerR),
                (cardLeft + cornerR, cardBottom - cornerR - 1),
                (cardRight - cornerR - 1, cardBottom - cornerR - 1)
            ]
            let centerMax = interiorPoints.map { alphaAt(rep, x: $0.0, y: $0.1) }.max() ?? -1

            // 2. Outer edge 1~2px outside straight edges and corners
            let cornerOffset = Int(round(Double(cornerR) * (1.0 - sqrt(0.5))))
            let outerPoints: [(Int, Int)] = [
                (midX, cardTop - 1),
                (midX, cardTop - 2),
                (midX, cardBottom),
                (midX, cardBottom + 1),
                (cardLeft - 1, midY),
                (cardLeft - 2, midY),
                (cardRight, midY),
                (cardRight + 1, midY),
                // Near the 4 continuous corners (1~2px outside diagonal tangent)
                (cardLeft + cornerOffset - 2, cardTop + cornerOffset - 2),
                (cardRight - cornerOffset + 1, cardTop + cornerOffset - 2),
                (cardLeft + cornerOffset - 2, cardBottom - cornerOffset + 1),
                (cardRight - cornerOffset + 1, cardBottom - cornerOffset + 1)
            ]
            let outerEdgeMax = outerPoints.map { alphaAt(rep, x: $0.0, y: $0.1) }.max() ?? -1

            // 3. Outermost 1px canvas perimeter (zero shadow clipping)
            var perimeterMax: CGFloat = 0
            for x in 0..<width {
                perimeterMax = max(perimeterMax, alphaAt(rep, x: x, y: 0), alphaAt(rep, x: x, y: height - 1))
            }
            for y in 0..<height {
                perimeterMax = max(perimeterMax, alphaAt(rep, x: 0, y: y), alphaAt(rep, x: width - 1, y: y))
            }

            // 4. Bottom outward decay profile (1px, 4px, 10px, 20px, 35px below cardBottom)
            let bottomDecay = [0, 4, 10, 20, 35].map { alphaAt(rep, x: midX, y: cardBottom + $0) }
            print("[PanelShadowView:\(label)] interiorMax=\(centerMax) outerEdgeMax=\(outerEdgeMax) perimeterMax=\(perimeterMax) bottomDecay=\(bottomDecay)")
            return (centerMax, outerEdgeMax, perimeterMax, bottomDecay)
        }

        let lightRep = try renderShadow(appearanceName: .aqua)
        let light = measureShadow(lightRep, label: "light")
        XCTAssertEqual(light.centerMax, 0, accuracy: 0.001, "Light mode card interior must have alpha == 0")
        XCTAssertGreaterThan(light.outerEdgeMax, 0.01, "Light mode must render visible soft drop shadow")
        XCTAssertLessThanOrEqual(light.outerEdgeMax, 0.16, "Light mode outer edge must have no hard dark rim")
        XCTAssertEqual(light.canvasPerimeterMax, 0, accuracy: 0.001, "Light mode canvas perimeter must have alpha == 0 (no clipping)")
        XCTAssertGreaterThan(light.bottomDecay[0], light.bottomDecay[2], "Light mode shadow should decay smoothly outward")
        XCTAssertGreaterThanOrEqual(light.bottomDecay[2], light.bottomDecay[4], "Light mode shadow should keep decaying outward")

        let darkRep = try renderShadow(appearanceName: .darkAqua)
        let dark = measureShadow(darkRep, label: "dark")
        XCTAssertEqual(dark.centerMax, 0, accuracy: 0.001, "Dark mode card interior must have alpha == 0")
        XCTAssertGreaterThan(dark.outerEdgeMax, light.outerEdgeMax, "Dark mode shadow should be deeper than light mode")
        XCTAssertLessThanOrEqual(dark.outerEdgeMax, 0.45, "Dark mode shadow should stay within expected soft range")
        XCTAssertEqual(dark.canvasPerimeterMax, 0, accuracy: 0.001, "Dark mode canvas perimeter must have alpha == 0 (no clipping)")
        XCTAssertGreaterThan(dark.bottomDecay[0], dark.bottomDecay[2], "Dark mode shadow should decay smoothly outward")
    }

    func testClickingShadowPaddingHidesUnpinnedPanelAndKeepsPinnedPanel() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PanelShadowPaddingClickTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let controller = makeController(tempDir: tempDir)
        defer { controller.hidePanel() }

        let containerView = try XCTUnwrap(controller.panel.contentView as? PanelContainerView)
        containerView.layoutSubtreeIfNeeded()

        func makeMouseDown(at windowPoint: NSPoint) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: windowPoint,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: controller.panel.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1.0
                )
            )
        }

        let outsidePoint = NSPoint(x: 4, y: 4)
        XCTAssertFalse(controller.visualEffectView.frame.contains(outsidePoint))

        let insidePoint = NSPoint(
            x: controller.visualEffectView.frame.midX,
            y: controller.visualEffectView.frame.midY
        )
        XCTAssertTrue(controller.visualEffectView.frame.contains(insidePoint))

        // Unpinned: click inside card keeps panel visible
        controller.showPanel()
        XCTAssertTrue(controller.isPanelVisible)
        containerView.mouseDown(with: try makeMouseDown(at: insidePoint))
        XCTAssertTrue(controller.isPanelVisible)

        // Unpinned: click in transparent shadow padding auto-hides panel
        containerView.mouseDown(with: try makeMouseDown(at: outsidePoint))
        XCTAssertFalse(controller.isPanelVisible)

        // Pinned: click in transparent shadow padding keeps panel visible
        controller.showPanel()
        controller.togglePin()
        XCTAssertTrue(controller.isPinned)
        XCTAssertTrue(controller.isPanelVisible)
        containerView.mouseDown(with: try makeMouseDown(at: outsidePoint))
        XCTAssertTrue(controller.isPanelVisible)
    }
}
