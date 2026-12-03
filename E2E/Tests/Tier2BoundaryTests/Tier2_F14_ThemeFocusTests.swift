import AppKit
import AnythingCore
import AnythingUI
import E2ETestSupport
import Foundation
import XCTest

final class Tier2_F14_ThemeFocusTests: XCTestCase {
    func testStaticSourcesZeroForbiddenHexLiteralsAndFloats() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let findings = try StaticGuardrailScanner.scanForForbiddenColors(repoRoot: repoRoot)
        XCTAssertTrue(findings.isEmpty, "Forbidden color hexes/floats detected in Sources/: \(findings)")
    }

    func testAllLightAndDarkResolvedColorsAvoidForbiddenHexes() throws {
        let appearances = [
            try XCTUnwrap(NSAppearance(named: .aqua)),
            try XCTUnwrap(NSAppearance(named: .darkAqua))
        ]
        let forbiddenHexes = Set(StaticGuardrailScanner.forbiddenHexTerms)
        let colors: [NSColor] = [
            AnythingTheme.canvasNSColor,
            AnythingTheme.cardNSColor,
            AnythingTheme.subtleSurfaceNSColor,
            AnythingTheme.borderNSColor,
            AnythingTheme.accentNSColor(for: .purple),
            AnythingTheme.primaryTextNSColor,
            AnythingTheme.secondaryTextNSColor
        ]

        for appearance in appearances {
            for color in colors {
                let hex = try XCTUnwrap(AnythingTheme.resolvedHex(for: color, appearance: appearance))
                XCTAssertFalse(forbiddenHexes.contains(hex), "Resolved color matched forbidden hex: \(hex)")
            }
        }
    }

    func testPrimaryTextContrastRatioMeetsWCAGAA() throws {
        func linearize(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.03928 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: NSColor, appearance: NSAppearance) throws -> Double {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB)
            }
            let srgb = try XCTUnwrap(resolved)
            return 0.2126 * linearize(srgb.redComponent)
                + 0.7152 * linearize(srgb.greenComponent)
                + 0.0722 * linearize(srgb.blueComponent)
        }
        func contrast(_ fg: NSColor, over bg: NSColor, appearance: NSAppearance) throws -> Double {
            let l1 = try luminance(fg, appearance: appearance)
            let l2 = try luminance(bg, appearance: appearance)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        for name in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let app = try XCTUnwrap(NSAppearance(named: name))
            let onCanvas = try contrast(AnythingTheme.primaryTextNSColor, over: AnythingTheme.canvasNSColor, appearance: app)
            let onCard = try contrast(AnythingTheme.primaryTextNSColor, over: AnythingTheme.cardNSColor, appearance: app)
            XCTAssertGreaterThanOrEqual(onCanvas, 4.5, "Primary text over canvas failed WCAG AA in \(name.rawValue): \(onCanvas)")
            XCTAssertGreaterThanOrEqual(onCard, 4.5, "Primary text over card failed WCAG AA in \(name.rawValue): \(onCard)")
        }
    }

    func testSearchInputSwiftUISourcesHaveFocusEffectDisabledAndNoOuterShadow() throws {
        let repoRoot = FixtureWorkspace.repoRootURL()
        let result = try StaticGuardrailScanner.scanSearchViewsForFocusCompliance(repoRoot: repoRoot)
        XCTAssertTrue(result.hasFocusSuppression, "Expected .focusEffectDisabled() or focusRingType = .none in AnythingUI search input views")
        XCTAssertTrue(result.outerFocusShadowFindings.isEmpty, "Outer focus shadow detected: \(result.outerFocusShadowFindings)")
    }

    @MainActor
    func testAppKitFocusRingTypeIsNeverDefaultOrExterior() throws {
        let ws = try FixtureWorkspace(name: "t2-f14-focus")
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
            XCTAssertNotEqual(tf.focusRingType, .default)
            XCTAssertNotEqual(tf.focusRingType, .exterior)
            XCTAssertEqual(tf.focusRingType, .none)
        }
    }
}
