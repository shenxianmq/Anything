import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import Quartz
import XCTest

@MainActor
final class Tier2_F12_PanelTests: XCTestCase {
    private func makeControllerWithFile(in ws: FixtureWorkspace) async throws -> SearchPanelController {
        let scope = try ws.makeDirectory("PanelScope")
        try ws.writeText("PanelScope/preview_sample.txt", content: "preview content")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        vm.queryText = "preview_sample"
        await vm.performSearch()
        return SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
    }

    func testShowPanelIsIdempotentWhenAlreadyVisible() async throws {
        let ws = try FixtureWorkspace(name: "t2-f12-idem")
        defer { ws.cleanup() }
        let controller = try await makeControllerWithFile(in: ws)
        defer { controller.hidePanel() }

        controller.showPanel()
        controller.showPanel()
        XCTAssertTrue(controller.isPanelVisible)
        XCTAssertFalse(controller.isPinned)
    }

    func testHidePanelIsNoOpWhenAlreadyHidden() async throws {
        let ws = try FixtureWorkspace(name: "t2-f12-hide")
        defer { ws.cleanup() }
        let controller = try await makeControllerWithFile(in: ws)

        controller.hidePanel()
        controller.hidePanel()
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testUnpinnedPanelDoesNotHideWhenQLPreviewPanelIsActive() async throws {
        let ws = try FixtureWorkspace(name: "t2-f12-ql-active")
        defer { ws.cleanup() }
        let controller = try await makeControllerWithFile(in: ws)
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
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible after toggleQuickLook()")

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertTrue(controller.isPanelVisible, "Unpinned panel must stay open while Quick Look holds preview focus")
    }

    func testUnpinnedPanelHidesAfterQuickLookClosesAndResignsKey() async throws {
        let ws = try FixtureWorkspace(name: "t2-f12-ql-close")
        defer { ws.cleanup() }
        let controller = try await makeControllerWithFile(in: ws)
        defer {
            if let ql = QLPreviewPanel.shared(), ql.isVisible {
                ql.orderOut(nil)
            }
            controller.hidePanel()
        }

        controller.showPanel()
        controller.toggleQuickLook()
        let ql = try XCTUnwrap(QLPreviewPanel.shared())
        XCTAssertTrue(ql.isVisible)
        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible)

        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testPinnedPanelSurvivesMultipleResignKeyEvents() async throws {
        let ws = try FixtureWorkspace(name: "t2-f12-pinned3")
        defer { ws.cleanup() }
        let controller = try await makeControllerWithFile(in: ws)
        defer { controller.hidePanel() }

        controller.showPanel()
        controller.togglePin()
        for _ in 0..<3 {
            controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: controller.panel))
            XCTAssertTrue(controller.isPanelVisible)
        }
    }
}
