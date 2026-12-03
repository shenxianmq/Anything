import AppKit
import AnythingCore
import Foundation
import Testing
@testable import AnythingUI

@Suite("Anything Theme & Guardrail Tests", .serialized)
struct AnythingThemeTests {
    private static let forbiddenHexes: Set<String> = ["f6f5f0", "fbfaf7", "e6e3da", "27584f"]

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AnythingUITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Anything repo root
    }

    @Test("Light and Dark resolved theme colors avoid forbidden hexes")
    func lightAndDarkThemeColorsResolveCleanly() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))

        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: aqua) == "f6f7f9")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.canvasNSColor, appearance: darkAqua) == "15171d")

        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.cardNSColor, appearance: aqua) == "ffffff")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.cardNSColor, appearance: darkAqua) == "1f222a")

        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: .purple), appearance: aqua) == "4f46e5")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: .purple), appearance: darkAqua) == "6366f1")

        var paletteColors: [NSColor] = [
            AnythingTheme.canvasNSColor,
            AnythingTheme.cardNSColor,
            AnythingTheme.subtleSurfaceNSColor,
            AnythingTheme.borderNSColor,
            AnythingTheme.primaryTextNSColor,
            AnythingTheme.secondaryTextNSColor,
            AnythingTheme.hoverFillNSColor,
            AnythingTheme.dividerNSColor,
            AnythingTheme.dangerNSColor
        ]
        for accent in ThemeAccent.allCases {
            paletteColors.append(AnythingTheme.accentNSColor(for: accent))
            paletteColors.append(AnythingTheme.selectionFillNSColor(for: accent))
            paletteColors.append(AnythingTheme.focusBorderNSColor(for: accent))
        }

        for appearance in [aqua, darkAqua] {
            for color in paletteColors {
                let hex = try #require(AnythingTheme.resolvedHex(for: color, appearance: appearance))
                #expect(!Self.forbiddenHexes.contains(hex.lowercased()))
            }
        }

        #expect(AnythingTheme.inputFocusBorderWidth == 1.0)
        #expect(AnythingTheme.inputFocusShadowRadius == 0.0)
        #expect(AnythingTheme.nsAppearance(for: .system) == nil)
        #expect(AnythingTheme.nsAppearance(for: .light)?.name == .aqua)
        #expect(AnythingTheme.nsAppearance(for: .dark)?.name == .darkAqua)
    }

    @Test("Frosted glass panel tokens are translucent and avoid forbidden hexes in light and dark modes")
    func frostedGlassPanelTokensAreTranslucentAndClean() throws {
        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))

        var glassTokens: [NSColor] = [
            AnythingTheme.panelGlassTintNSColor,
            AnythingTheme.panelGlassBorderNSColor,
            AnythingTheme.panelGlassInnerHighlightNSColor,
            AnythingTheme.panelInputFillNSColor,
            AnythingTheme.panelControlSurfaceNSColor,
            AnythingTheme.panelDividerNSColor,
            AnythingTheme.panelFooterBackdropNSColor,
            AnythingTheme.panelPreviewBackdropNSColor,
            AnythingTheme.panelGlassCardNSColor,
            AnythingTheme.panelPrimaryTextNSColor,
            AnythingTheme.panelSecondaryTextNSColor,
            AnythingTheme.panelRowHoverFillNSColor
        ]
        for accent in ThemeAccent.allCases {
            glassTokens.append(AnythingTheme.panelSelectedRowFillNSColor(for: accent))
        }

        for appearance in [aqua, darkAqua] {
            for color in glassTokens {
                let hex = try #require(AnythingTheme.resolvedHex(for: color, appearance: appearance))
                #expect(!Self.forbiddenHexes.contains(hex.lowercased()))

                var resolvedAlpha: CGFloat?
                appearance.performAsCurrentDrawingAppearance {
                    resolvedAlpha = color.usingColorSpace(.sRGB)?.alphaComponent
                }
                let alpha = try #require(resolvedAlpha)
                #expect(alpha > 0.0 && alpha < 1.0)
            }
        }

        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelGlassTintNSColor, appearance: aqua) == "ffffff")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelFooterBackdropNSColor, appearance: aqua) == "ffffff")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelPreviewBackdropNSColor, appearance: aqua) == "ffffff")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelControlSurfaceNSColor, appearance: aqua) == "000000")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelPrimaryTextNSColor, appearance: aqua) == "000000")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.panelSecondaryTextNSColor, appearance: aqua) == "000000")

        // Ensure light mode stays bright yet translucent and avoids two-tone preview/footer color steps
        var lightTintAlpha: CGFloat?
        var lightPreviewAlpha: CGFloat?
        var lightFooterAlpha: CGFloat?
        aqua.performAsCurrentDrawingAppearance {
            lightTintAlpha = AnythingTheme.panelGlassTintNSColor.usingColorSpace(.sRGB)?.alphaComponent
            lightPreviewAlpha = AnythingTheme.panelPreviewBackdropNSColor.usingColorSpace(.sRGB)?.alphaComponent
            lightFooterAlpha = AnythingTheme.panelFooterBackdropNSColor.usingColorSpace(.sRGB)?.alphaComponent
        }
        let resolvedLightTintAlpha = try #require(lightTintAlpha)
        #expect(resolvedLightTintAlpha >= 0.35 && resolvedLightTintAlpha <= 0.50)
        #expect(try #require(lightPreviewAlpha) <= 0.01)
        #expect(try #require(lightFooterAlpha) <= 0.01)
    }

    @MainActor
    @Test("Applying theme mode updates window appearance cleanly")
    func applyThemeModeUpdatesWindowAppearance() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        AnythingTheme.apply(mode: .dark, to: window)
        #expect(window.appearance?.name == .darkAqua)

        AnythingTheme.apply(mode: .light, to: window)
        #expect(window.appearance?.name == .aqua)

        AnythingTheme.apply(mode: .system, to: window)
        #expect(window.appearance == nil)
    }

    @MainActor
    @Test("All theme accent palettes resolve cleanly in light and dark modes and switch dynamically")
    func themeAccentsResolveAndSwitchCleanly() throws {
        defer {
            AnythingTheme.apply(mode: .system, accent: .purple, to: nil)
        }

        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))

        let expectedHexes: [(ThemeAccent, String, String)] = [
            (.purple, "4f46e5", "6366f1"),
            (.blue, "007aff", "0a84ff"),
            (.gray, "52525b", "8e8e93")
        ]

        for (accent, expectedLight, expectedDark) in expectedHexes {
            let accentColor = AnythingTheme.accentNSColor(for: accent)
            let resolvedLight = try #require(AnythingTheme.resolvedHex(for: accentColor, appearance: aqua))
            let resolvedDark = try #require(AnythingTheme.resolvedHex(for: accentColor, appearance: darkAqua))
            #expect(resolvedLight == expectedLight)
            #expect(resolvedDark == expectedDark)
            #expect(!Self.forbiddenHexes.contains(resolvedLight))
            #expect(!Self.forbiddenHexes.contains(resolvedDark))

            for color in [
                AnythingTheme.selectionFillNSColor(for: accent),
                AnythingTheme.focusBorderNSColor(for: accent),
                AnythingTheme.panelSelectedRowFillNSColor(for: accent)
            ] {
                for appearance in [aqua, darkAqua] {
                    let hex = try #require(AnythingTheme.resolvedHex(for: color, appearance: appearance))
                    #expect(!Self.forbiddenHexes.contains(hex.lowercased()))
                }
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        AnythingTheme.apply(mode: .light, accent: .blue, to: window)
        #expect(AnythingTheme.state.accent == .blue)
        #expect(window.appearance?.name == .aqua)
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: aqua) == "007aff")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: darkAqua) == "0a84ff")

        AnythingTheme.apply(mode: .dark, accent: .gray, to: window)
        #expect(AnythingTheme.state.accent == .gray)
        #expect(window.appearance?.name == .darkAqua)
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: aqua) == "52525b")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: darkAqua) == "8e8e93")

        AnythingTheme.apply(mode: .system, accent: .purple, to: window)
        #expect(AnythingTheme.state.accent == .purple)
        #expect(window.appearance == nil)
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: aqua) == "4f46e5")
        #expect(AnythingTheme.resolvedHex(for: AnythingTheme.accentNSColor(for: AnythingTheme.state.accent), appearance: darkAqua) == "6366f1")
    }

    @MainActor
    @Test("Light and dark panel border width and transparency map monotonically, clamp edge inputs, and update ThemeState")
    func panelBorderWidthAndTransparencyTokensAndState() throws {
        defer {
            AnythingTheme.apply(
                mode: .system,
                accent: .purple,
                lightPanelBorderWidth: SearchConfig.defaultLightPanelBorderWidth,
                darkPanelBorderWidth: SearchConfig.defaultDarkPanelBorderWidth,
                lightPanelTransparency: SearchConfig.defaultLightPanelTransparency,
                darkPanelTransparency: SearchConfig.defaultDarkPanelTransparency,
                to: nil
            )
        }

        #expect(SearchConfig.defaultLightPanelBorderWidth == 1.5)
        #expect(SearchConfig.defaultDarkPanelBorderWidth == 0.8)
        #expect(SearchConfig.panelBorderWidthRange == 0.0...3.0)
        #expect(SearchConfig.defaultLightPanelTransparency == 0.40)
        #expect(SearchConfig.defaultDarkPanelTransparency == 0.40)

        let defaultLightAlpha = AnythingTheme.panelGlassTintAlpha(
            forTransparency: SearchConfig.defaultLightPanelTransparency,
            isDark: false
        )
        let defaultDarkAlpha = AnythingTheme.panelGlassTintAlpha(
            forTransparency: SearchConfig.defaultDarkPanelTransparency,
            isDark: true
        )
        #expect(abs(defaultLightAlpha - 0.40) < 0.0001)
        #expect(abs(defaultDarkAlpha - 0.56) < 0.0001)

        // Monotonic decrease as transparency increases
        let levels: [Double] = [0.0, 0.25, 0.40, 0.75, 1.0]
        for pair in zip(levels, levels.dropFirst()) {
            let lightA = AnythingTheme.panelGlassTintAlpha(forTransparency: pair.0, isDark: false)
            let lightB = AnythingTheme.panelGlassTintAlpha(forTransparency: pair.1, isDark: false)
            #expect(lightA > lightB)

            let darkA = AnythingTheme.panelGlassTintAlpha(forTransparency: pair.0, isDark: true)
            let darkB = AnythingTheme.panelGlassTintAlpha(forTransparency: pair.1, isDark: true)
            #expect(darkA > darkB)
        }

        // Clamping out-of-range and non-finite inputs (0.0...3.0 for border width)
        #expect(SearchConfig.clampPanelBorderWidth(-0.5, default: SearchConfig.defaultLightPanelBorderWidth) == 0.0)
        #expect(SearchConfig.clampPanelBorderWidth(2.4, default: SearchConfig.defaultLightPanelBorderWidth) == 2.4)
        #expect(SearchConfig.clampPanelBorderWidth(4.5, default: SearchConfig.defaultDarkPanelBorderWidth) == 3.0)
        #expect(SearchConfig.clampPanelBorderWidth(.nan, default: SearchConfig.defaultLightPanelBorderWidth) == 1.5)
        #expect(SearchConfig.clampPanelBorderWidth(.infinity, default: SearchConfig.defaultDarkPanelBorderWidth) == 0.8)

        #expect(SearchConfig.clampPanelTransparency(-0.2) == 0.0)
        #expect(SearchConfig.clampPanelTransparency(1.8) == 1.0)
        #expect(SearchConfig.clampPanelTransparency(.nan, default: SearchConfig.defaultLightPanelTransparency) == 0.40)
        #expect(SearchConfig.clampPanelTransparency(-.infinity, default: SearchConfig.defaultDarkPanelTransparency) == 0.40)

        // Independent light/dark dynamic NSColor resolution
        let aqua = try #require(NSAppearance(named: .aqua))
        let darkAqua = try #require(NSAppearance(named: .darkAqua))
        let dynamicTint = AnythingTheme.panelGlassTintNSColor(lightTransparency: 0.20, darkTransparency: 0.80)
        var resolvedLight: CGFloat?
        var resolvedDark: CGFloat?
        aqua.performAsCurrentDrawingAppearance {
            resolvedLight = dynamicTint.usingColorSpace(.sRGB)?.alphaComponent
        }
        darkAqua.performAsCurrentDrawingAppearance {
            resolvedDark = dynamicTint.usingColorSpace(.sRGB)?.alphaComponent
        }
        #expect(abs(try #require(resolvedLight) - AnythingTheme.panelGlassTintAlpha(forTransparency: 0.20, isDark: false)) < 0.001)
        #expect(abs(try #require(resolvedDark) - AnythingTheme.panelGlassTintAlpha(forTransparency: 0.80, isDark: true)) < 0.001)

        // AnythingTheme.apply updates ThemeState independently for light and dark
        AnythingTheme.apply(
            mode: .dark,
            accent: .blue,
            lightPanelBorderWidth: 2.346,
            darkPanelBorderWidth: 0.644,
            lightPanelTransparency: 0.246,
            darkPanelTransparency: 0.784,
            to: nil
        )
        #expect(AnythingTheme.state.accent == .blue)
        #expect(abs(AnythingTheme.state.lightPanelBorderWidth - 2.35) < 0.001)
        #expect(abs(AnythingTheme.state.darkPanelBorderWidth - 0.64) < 0.001)
        #expect(abs(AnythingTheme.activePanelBorderWidth(isDark: false) - 2.35) < 0.001)
        #expect(abs(AnythingTheme.activePanelBorderWidth(isDark: true) - 0.64) < 0.001)
        #expect(abs(AnythingTheme.state.lightPanelTransparency - 0.25) < 0.001)
        #expect(abs(AnythingTheme.state.darkPanelTransparency - 0.78) < 0.001)

        AnythingTheme.apply(
            mode: .light,
            accent: .purple,
            lightPanelBorderWidth: -3.0,
            darkPanelBorderWidth: 9.0,
            lightPanelTransparency: 5.0,
            darkPanelTransparency: -1.0,
            to: nil
        )
        #expect(AnythingTheme.state.lightPanelBorderWidth == 0.0)
        #expect(AnythingTheme.state.darkPanelBorderWidth == 3.0)
        #expect(AnythingTheme.activePanelBorderWidth(isDark: false) == 0.0)
        #expect(AnythingTheme.activePanelBorderWidth(isDark: true) == 3.0)
        #expect(AnythingTheme.state.lightPanelTransparency == 1.0)
        #expect(AnythingTheme.state.darkPanelTransparency == 0.0)
    }

    @Test("Sources contain zero forbidden theme hex literals")
    func sourcesContainZeroForbiddenHexLiterals() throws {
        let sourcesURL = repoRootURL().appendingPathComponent("Sources", isDirectory: true)
        let enumerator = FileManager.default.enumerator(
            at: sourcesURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        let regex = try NSRegularExpression(
            pattern: "(?i)#?(f6f5f0|fbfaf7|e6e3da|27584f)"
        )

        var violations: [String] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (index, line) in contents.components(separatedBy: .newlines).enumerated() {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                if regex.firstMatch(in: line, range: range) != nil {
                    violations.append("\(fileURL.lastPathComponent):\(index + 1): \(line)")
                }
            }
        }

        #expect(violations.isEmpty, "Found forbidden hex literals in Sources/: \(violations)")
    }
}
