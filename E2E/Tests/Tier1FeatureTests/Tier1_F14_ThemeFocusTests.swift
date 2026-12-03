import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import XCTest

final class Tier1_F14_ThemeFocusTests: XCTestCase {
    private static let forbiddenHexes: Set<String> = Set(StaticGuardrailScanner.forbiddenHexTerms)

    func testForbiddenHexSetContainsAllBannedColors() {
        XCTAssertEqual(Self.forbiddenHexes, ["f6f5f0", "fbfaf7", "e6e3da", "27584f"])
    }

    func testLightThemeColorsResolveCleanlyWithoutForbiddenHexes() throws {
        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let colors: [NSColor] = [
            AnythingTheme.canvasNSColor,
            AnythingTheme.cardNSColor,
            AnythingTheme.subtleSurfaceNSColor,
            AnythingTheme.borderNSColor,
            AnythingTheme.accentNSColor(for: .purple),
            AnythingTheme.primaryTextNSColor,
            AnythingTheme.secondaryTextNSColor
        ]

        for color in colors {
            let hex = try XCTUnwrap(AnythingTheme.resolvedHex(for: color, appearance: lightAppearance))
            XCTAssertEqual(hex.count, 6)
            XCTAssertFalse(Self.forbiddenHexes.contains(hex), "Forbidden light hex detected: \(hex)")
        }
    }

    func testDarkThemeColorsResolveCleanlyAndDifferFromLight() throws {
        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))

        let colors: [NSColor] = [
            AnythingTheme.canvasNSColor,
            AnythingTheme.cardNSColor,
            AnythingTheme.subtleSurfaceNSColor,
            AnythingTheme.borderNSColor,
            AnythingTheme.accentNSColor(for: .purple),
            AnythingTheme.primaryTextNSColor,
            AnythingTheme.secondaryTextNSColor
        ]

        for color in colors {
            let hex = try XCTUnwrap(AnythingTheme.resolvedHex(for: color, appearance: darkAppearance))
            XCTAssertFalse(Self.forbiddenHexes.contains(hex), "Forbidden dark hex detected: \(hex)")
        }

        XCTAssertNotEqual(
            AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: lightAppearance),
            AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: darkAppearance)
        )
        XCTAssertNotEqual(
            AnythingTheme.resolvedHex(for: AnythingTheme.cardNSColor, appearance: lightAppearance),
            AnythingTheme.resolvedHex(for: AnythingTheme.cardNSColor, appearance: darkAppearance)
        )
    }

    func testThemeModeSupportsAllCasesAndPersists() throws {
        let ws = try FixtureWorkspace(name: "f14-persist")
        defer { ws.cleanup() }

        XCTAssertEqual(ThemeMode.allCases, [.system, .light, .dark])
        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))

        for mode in ThemeMode.allCases {
            var config = SearchConfig.default
            config.themeMode = mode
            try store.save(config)
            let reloaded = try store.load()
            XCTAssertEqual(reloaded.themeMode, mode)
        }
    }

    @MainActor
    func testSearchInputHasNoSystemFocusRing() throws {
        let ws = try FixtureWorkspace(name: "t1-f14-focus")
        defer { ws.cleanup() }

        let engine = FileIndexEngine(snapshotURL: ws.fileURL("snapshot.json"), frecencyStore: nil)
        let store = JSONSettingsStore(fileURL: ws.fileURL("settings.json"))
        let vm = SearchViewModel(indexEngine: engine, settingsStore: store)
        let controller = SearchPanelController(viewModel: vm, hotKeyManager: MockHotKeyManager())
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
            XCTAssertEqual(tf.focusRingType, .none, "Editable NSTextField must disable system focus ring")
        }
    }
}
