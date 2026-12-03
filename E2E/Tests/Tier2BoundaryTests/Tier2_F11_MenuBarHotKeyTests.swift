import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F11_MenuBarHotKeyTests: XCTestCase {
    @MainActor
    func testUnregisterPreventsFurtherSummonCallbacks() throws {
        let ws = try FixtureWorkspace(name: "t2-f11-unreg")
        defer { ws.cleanup() }

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        let vm = SearchViewModel(indexEngine: engine, settingsStore: store)
        let mock = MockHotKeyManager()
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: mock)

        if !mock.isRegistered {
            try mock.register(spec: .defaultOptionSpace) {
                Task { @MainActor in controller.togglePanel() }
            }
        }
        controller.hidePanel()
        mock.unregister()
        mock.trigger()
        XCTAssertFalse(controller.isPanelVisible)
    }

    func testDoubleRegisterReplacesPreviousWithoutDuplicateFire() throws {
        let mock = MockHotKeyManager()
        let countA = LockedBox(0)
        let countB = LockedBox(0)

        try mock.register(spec: .defaultOptionSpace) { countA.withLock { $0 += 1 } }
        try mock.register(spec: HotKeySpec(keyCode: 36, modifiers: 256)) { countB.withLock { $0 += 1 } }
        mock.trigger()

        XCTAssertEqual(countA.value, 0)
        XCTAssertEqual(countB.value, 1)
    }

    func testHotKeyRegistrationFailurePropagatesCleanly() {
        let mock = MockHotKeyManager()
        mock.errorToThrow = NSError(domain: "HotKeyTest", code: 42, userInfo: [NSLocalizedDescriptionKey: "Conflict"])
        XCTAssertThrowsError(try mock.register(spec: .defaultOptionSpace) {})
        XCTAssertFalse(mock.isRegistered)
    }

    func testLaunchedAppDoesNotTouchDefaultUserSettings() async throws {
        let ws = try FixtureWorkspace(name: "t2-f11-isolated")
        defer { ws.cleanup() }

        let defaultSettingsURL = JSONSettingsStore.defaultFileURL()
        let beforeExists = FileManager.default.fileExists(atPath: defaultSettingsURL.path)
        let beforeModDate = try? FileManager.default.attributesOfItem(atPath: defaultSettingsURL.path)[.modificationDate] as? Date

        let isolatedSettings = ws.fileURL("isolated/settings.json")
        let isolatedSnapshot = ws.fileURL("isolated/snapshot.json")
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: FixtureWorkspace.repoRootURL())

        let result = try await BundleProcessRunner.verifyLaunchAsAccessoryApp(
            appURL: appURL,
            settingsPath: isolatedSettings,
            snapshotPath: isolatedSnapshot,
            dwellSeconds: 1.0
        )
        XCTAssertEqual(result.activationPolicy, .accessory)

        let afterExists = FileManager.default.fileExists(atPath: defaultSettingsURL.path)
        let afterModDate = try? FileManager.default.attributesOfItem(atPath: defaultSettingsURL.path)[.modificationDate] as? Date
        XCTAssertEqual(beforeExists, afterExists)
        XCTAssertEqual(beforeModDate, afterModDate)
    }

    func testStaticScanConfirmingZeroBloatDependencies() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let findings = try StaticGuardrailScanner.scanForNonFileSearchBloat(repoRoot: repoRoot)
        XCTAssertTrue(findings.isEmpty, "Found disallowed non-file-search symbols: \(findings)")
    }
}
