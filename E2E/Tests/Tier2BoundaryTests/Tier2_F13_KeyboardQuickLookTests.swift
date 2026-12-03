import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import Quartz
import XCTest

@MainActor
final class Tier2_F13_KeyboardQuickLookTests: XCTestCase {
    private func makeViewModel(in ws: FixtureWorkspace, fileCount: Int) async throws -> SearchViewModel {
        let scope = try ws.makeDirectory("NavScope")
        for i in 0..<fileCount {
            try ws.writeText("NavScope/doc_\(i).txt", content: "Doc \(i)")
        }
        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        if fileCount > 0 {
            vm.queryText = "doc_"
            await vm.performSearch()
        }
        return vm
    }

    func testMoveSelectionUpClampsAtZero() async throws {
        let ws = try FixtureWorkspace(name: "t2-f13-up")
        defer { ws.cleanup() }

        let vm = try await makeViewModel(in: ws, fileCount: 3)
        let firstURL = try XCTUnwrap(vm.selectedPreviewURL)
        for _ in 0..<3 {
            vm.moveSelectionUp()
        }
        XCTAssertEqual(vm.selectedPreviewURL, firstURL)
    }

    func testMoveSelectionDownClampsAtLastIndex() async throws {
        let ws = try FixtureWorkspace(name: "t2-f13-down")
        defer { ws.cleanup() }

        let vm = try await makeViewModel(in: ws, fileCount: 3)
        for _ in 0..<10 {
            vm.moveSelectionDown()
        }
        XCTAssertEqual(vm.selectedPreviewURL?.path, vm.results.last?.entry.path)
    }

    func testKeyboardActionsAreSafeNoOpsOnEmptyResults() throws {
        let ws = try FixtureWorkspace(name: "t2-f13-empty")
        defer { ws.cleanup() }

        let previous = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let previous {
                NSPasteboard.general.setString(previous, forType: .string)
            }
        }

        let sentinel = "ANYTHING_PB_SENTINEL_\(UUID().uuidString)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sentinel, forType: .string)

        var opened = false
        var revealed = false
        let vm = SearchViewModel(
            indexEngine: FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil),
            settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")),
            openHandler: { _ in opened = true },
            revealHandler: { _ in revealed = true }
        )
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())

        vm.moveSelectionUp()
        vm.moveSelectionDown()
        vm.copySelectedPath()
        vm.openSelected()
        vm.revealSelectedInFinder()
        controller.toggleQuickLook()

        XCTAssertNil(vm.selectedPreviewURL)
        XCTAssertFalse(opened)
        XCTAssertFalse(revealed)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), sentinel)
        if let ql = QLPreviewPanel.shared() {
            XCTAssertFalse(ql.isVisible)
            XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: ql), 0)
        }
    }

    func testToggleQuickLookTwiceClosesPreview() async throws {
        let ws = try FixtureWorkspace(name: "t2-f13-ql2")
        defer { ws.cleanup() }

        let vm = try await makeViewModel(in: ws, fileCount: 2)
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
        XCTAssertTrue(ql.isVisible, "QLPreviewPanel must be visible immediately after opening")
        XCTAssertTrue(
            ql.dataSource === controller.quickLookController || (ql.currentController as AnyObject?) === controller,
            "QLPreviewPanel must assign QuickLookController as dataSource or SearchPanelController as currentController"
        )
        XCTAssertEqual(controller.quickLookController.numberOfPreviewItems(in: ql), 1)

        controller.toggleQuickLook()
        XCTAssertFalse(ql.isVisible, "QLPreviewPanel must close on second toggleQuickLook()")
    }

    func testQueryChangeClampsOutOfBoundsSelectionIndex() async throws {
        let ws = try FixtureWorkspace(name: "t2-f13-clamp")
        defer { ws.cleanup() }

        let scope = try ws.makeDirectory("Clamp")
        for i in 0..<4 {
            try ws.writeText("Clamp/common_\(i).txt", content: "\(i)")
        }
        try ws.writeText("Clamp/common_unique_final.txt", content: "unique")

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        await engine.updateConfiguration(folders: [IndexedFolder(path: scope.path)], exclusions: ExclusionRules())
        await engine.rebuildIndex()

        let vm = SearchViewModel(indexEngine: engine, settingsStore: JSONSettingsStore(fileURL: ws.fileURL("settings.json")))
        vm.queryText = "common_"
        await vm.performSearch()
        XCTAssertEqual(vm.results.count, 5)
        for _ in 0..<4 {
            vm.moveSelectionDown()
        }

        vm.queryText = "unique_final"
        await vm.performSearch()
        XCTAssertEqual(vm.results.count, 1)
        XCTAssertEqual(vm.selectedPreviewURL?.lastPathComponent, "common_unique_final.txt")
    }
}
