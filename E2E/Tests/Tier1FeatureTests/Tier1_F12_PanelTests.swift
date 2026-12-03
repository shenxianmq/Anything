import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import XCTest

@MainActor
final class Tier1_F12_PanelTests: XCTestCase {
    private func makeController(in ws: FixtureWorkspace) -> SearchPanelController {
        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        let viewModel = SearchViewModel(indexEngine: engine, settingsStore: store)
        return SearchPanelController(viewModel: viewModel, hotKeyManager: MockHotKeyManager())
    }

    func testShowPanelConfiguresFloatingNonActivatingPanel() throws {
        let ws = try FixtureWorkspace(name: "t1-f12-show")
        defer { ws.cleanup() }
        let controller = makeController(in: ws)
        controller.showPanel()
        defer { controller.hidePanel() }

        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertTrue(controller.panel.isVisible)
        XCTAssertTrue(controller.panel.isFloatingPanel)
        XCTAssertEqual(controller.panel.level, .floating)
        XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))
    }

    func testTogglePanelAlternatesVisibility() throws {
        let ws = try FixtureWorkspace(name: "t1-f12-toggle")
        defer { ws.cleanup() }
        let controller = makeController(in: ws)
        controller.hidePanel()
        XCTAssertFalse(controller.isPanelVisible)

        controller.togglePanel()
        XCTAssertTrue(controller.isPanelVisible)

        controller.togglePanel()
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testTogglePinFlipsPinnedState() throws {
        let ws = try FixtureWorkspace(name: "t1-f12-pin")
        defer { ws.cleanup() }
        let controller = makeController(in: ws)
        XCTAssertFalse(controller.isPinned)

        controller.togglePin()
        XCTAssertTrue(controller.isPinned)

        controller.togglePin()
        XCTAssertFalse(controller.isPinned)
    }

    func testUnpinnedPanelAutoHidesOnResignKey() throws {
        let ws = try FixtureWorkspace(name: "t1-f12-resign")
        defer { ws.cleanup() }
        let controller = makeController(in: ws)
        controller.showPanel()
        XCTAssertFalse(controller.isPinned)

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertFalse(controller.isPanelVisible)
        XCTAssertFalse(controller.panel.isVisible)
    }

    func testPinnedPanelRemainsVisibleOnResignKey() throws {
        let ws = try FixtureWorkspace(name: "t1-f12-pinned")
        defer { ws.cleanup() }
        let controller = makeController(in: ws)
        controller.showPanel()
        controller.togglePin()
        defer { controller.hidePanel() }

        XCTAssertTrue(controller.isPinned)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertTrue(controller.panel.isVisible)
    }
}
