import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F11_MenuBarHotKeyTests: XCTestCase {
    @MainActor
    func testMockHotKeyRegisterAndTriggerInvokesPanel() async throws {
        let ws = try FixtureWorkspace(name: "t1-f11-hotkey")
        defer { ws.cleanup() }

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        let viewModel = SearchViewModel(indexEngine: engine, settingsStore: store)
        let mockHotKey = MockHotKeyManager()
        let controller = SearchPanelController(viewModel: viewModel, hotKeyManager: mockHotKey)

        if !mockHotKey.isRegistered {
            try mockHotKey.register(spec: .defaultOptionSpace) {
                Task { @MainActor in
                    controller.togglePanel()
                }
            }
        }

        controller.hidePanel()
        XCTAssertFalse(controller.isPanelVisible)

        mockHotKey.trigger()
        let becameVisible = await FixtureWorkspace.waitUntil(timeout: 2.0, pollInterval: 0.05) {
            await MainActor.run { controller.isPanelVisible }
        }
        XCTAssertTrue(becameVisible, "Panel did not become visible after hotkey trigger")
        controller.hidePanel()
    }

    func testHotKeyReRegistrationUpdatesSpec() throws {
        let mock = MockHotKeyManager()
        try mock.register(spec: .defaultOptionSpace) {}
        XCTAssertEqual(mock.registeredSpecs.last, .defaultOptionSpace)

        mock.unregister()
        let customSpec = HotKeySpec(keyCode: 36, modifiers: 256)
        let fired = LockedBox(false)
        try mock.register(spec: customSpec) {
            fired.value = true
        }
        XCTAssertEqual(mock.unregisterCount, 1)
        XCTAssertEqual(mock.registeredSpecs.last, customSpec)
        mock.trigger()
        XCTAssertTrue(fired.value)
    }

    func testCarbonHotKeyManagerRegistersAndUnregistersUnboundKey() throws {
        let manager = CarbonHotKeyManager()
        // kVK_F19 = 80 with all modifiers (cmdKey|shiftKey|optionKey|controlKey = 256|512|2048|4096 = 6912)
        let unboundSpec = HotKeySpec(keyCode: 80, modifiers: 6912)
        try manager.register(spec: unboundSpec) {}
        manager.unregister()
    }

    func testRunningAppBundleHasAccessoryPolicyAndNoDockIcon() async throws {
        let ws = try FixtureWorkspace(name: "f11-app")
        defer { ws.cleanup() }

        let repoRoot = FixtureWorkspace.repoRootURL()
        let appURL = BundleProcessRunner.appBundleURL(repoRoot: repoRoot)
        let result = try await BundleProcessRunner.verifyLaunchAsAccessoryApp(
            appURL: appURL,
            settingsPath: ws.fileURL("settings.json"),
            snapshotPath: ws.fileURL("snapshot.json"),
            dwellSeconds: 1.2
        )

        XCTAssertEqual(result.activationPolicy, .accessory, "Anything.app must run with .accessory (LSUIElement) activation policy")
        XCTAssertTrue(result.stayedAlive, "Menu bar resident app exited prematurely")
        XCTAssertTrue(result.terminatedCleanly, "Anything.app did not terminate cleanly on SIGTERM")
    }

    func testZeroNonFileSearchFeaturesInSources() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let findings = try StaticGuardrailScanner.scanForNonFileSearchBloat(repoRoot: repoRoot)
        XCTAssertTrue(findings.isEmpty, "Forbidden non-file-search feature tokens found: \(findings)")
    }
}
