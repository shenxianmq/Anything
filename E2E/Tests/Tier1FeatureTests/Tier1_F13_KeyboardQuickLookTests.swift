import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import Quartz
import XCTest

@MainActor
final class Tier1_F13_KeyboardQuickLookTests: XCTestCase {
    private func setupViewModelWithFiles(in ws: FixtureWorkspace) async throws -> (SearchViewModel, [URL]) {
        let scope = try ws.makeDirectory("Items")
        let a = try ws.writeText("Items/item_1.txt", content: "File A")
        let b = try ws.writeText("Items/item_2.txt", content: "File B")
        let c = try ws.writeText("Items/item_3.txt", content: "File C")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        let vm = SearchViewModel(indexEngine: engine, settingsStore: store)
        vm.queryText = "item_"
        await vm.performSearch()
        return (vm, [a, b, c])
    }

    func testMoveSelectionDownAndUpUpdatesSelectedURL() async throws {
        let ws = try FixtureWorkspace(name: "f13-nav")
        defer { ws.cleanup() }

        let (vm, _) = try await setupViewModelWithFiles(in: ws)
        XCTAssertEqual(vm.results.count, 3)

        let url0 = vm.results[0].entry.path
        let url1 = vm.results[1].entry.path
        let url2 = vm.results[2].entry.path

        XCTAssertEqual(vm.selectedPreviewURL?.path, url0)
        vm.moveSelectionDown()
        XCTAssertEqual(vm.selectedPreviewURL?.path, url1)
        vm.moveSelectionDown()
        XCTAssertEqual(vm.selectedPreviewURL?.path, url2)
        vm.moveSelectionUp()
        XCTAssertEqual(vm.selectedPreviewURL?.path, url1)
    }

    func testCopySelectedPathWritesToPasteboard() async throws {
        let ws = try FixtureWorkspace(name: "f13-copy")
        defer { ws.cleanup() }

        let previous = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let previous {
                NSPasteboard.general.setString(previous, forType: .string)
            }
        }

        let (vm, _) = try await setupViewModelWithFiles(in: ws)
        vm.moveSelectionDown()
        let expectedPath = try XCTUnwrap(vm.selectedPreviewURL?.path)

        vm.copySelectedPath()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), expectedPath)
    }

    func testToggleQuickLookConfiguresPreviewDataSource() async throws {
        let ws = try FixtureWorkspace(name: "f13-ql")
        defer { ws.cleanup() }

        let (vm, _) = try await setupViewModelWithFiles(in: ws)
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
        controller.showPanel()
        defer {
            if let ql = QLPreviewPanel.shared(), ql.isVisible {
                ql.orderOut(nil)
            }
            controller.hidePanel()
        }

        controller.toggleQuickLook()
        guard let ql = QLPreviewPanel.shared() else {
            XCTFail("QLPreviewPanel.shared() returned nil")
            return
        }
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible immediately after toggleQuickLook()")
        XCTAssertTrue(
            ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller,
            "QLPreviewPanel must assign QuickLookController as dataSource or SearchPanelController as currentController"
        )
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: ql), 1)
        XCTAssertEqual(controller.quickLookController.previewPanel(ql, previewItemAt: 0)?.previewItemURL, vm.selectedPreviewURL)

        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must be hidden after closing via toggleQuickLook()")
    }

    func testPanelAcceptsPreviewPanelControl() async throws {
        let ws = try FixtureWorkspace(name: "f13-accept")
        defer { ws.cleanup() }

        let (vm, _) = try await setupViewModelWithFiles(in: ws)
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
        controller.showPanel()
        defer { controller.hidePanel() }

        XCTAssertTrue(controller.acceptsPreviewPanelControl(QLPreviewPanel.shared()))
    }

    func testKeyboardActionOpenAndRevealHandlersExposed() async throws {
        let ws = try FixtureWorkspace(name: "f13-actions")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Actions")
        let fileURL = try ws.writeText("Actions/target_action.txt", content: "action")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        var openedURL: URL?
        var revealedURL: URL?
        let vm = SearchViewModel(
            indexEngine: engine,
            settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")),
            openHandler: { openedURL = $0 },
            revealHandler: { revealedURL = $0 }
        )
        vm.queryText = "target_action"
        await vm.performSearch()

        vm.openSelected()
        vm.revealSelectedInFinder()
        XCTAssertEqual(openedURL?.standardizedFileURL, fileURL.standardizedFileURL)
        XCTAssertEqual(revealedURL?.standardizedFileURL, fileURL.standardizedFileURL)
    }
}
