import AppKit
import AnythingCore
import Foundation
import Observation
import SwiftUI

public enum AnythingTheme {
    @MainActor
    @Observable
    public final class ThemeState {
        public var accent: ThemeAccent = .gray
        public var lightPanelBorderWidth: CGFloat = CGFloat(SearchConfig.defaultLightPanelBorderWidth)
        public var darkPanelBorderWidth: CGFloat = CGFloat(SearchConfig.defaultDarkPanelBorderWidth)
        public var lightPanelTransparency: Double = SearchConfig.defaultLightPanelTransparency
        public var darkPanelTransparency: Double = SearchConfig.defaultDarkPanelTransparency

        fileprivate init() {}
    }

    @MainActor
    public static let state = ThemeState()

    public static let canvasNSColor = dynamicNSColor(
        light: srgb(246, 247, 249),
        dark: srgb(21, 23, 29)
    )

    public static let cardNSColor = dynamicNSColor(
        light: srgb(255, 255, 255),
        dark: srgb(31, 34, 42)
    )

    public static let subtleSurfaceNSColor = dynamicNSColor(
        light: srgb(238, 240, 244),
        dark: srgb(40, 44, 54)
    )

    public static let borderNSColor = dynamicNSColor(
        light: srgb(15, 23, 42, alpha: 0.08),
        dark: srgb(255, 255, 255, alpha: 0.10)
    )

    public static let primaryTextNSColor = dynamicNSColor(
        light: srgb(15, 23, 42),
        dark: srgb(248, 250, 252)
    )

    public static let secondaryTextNSColor = dynamicNSColor(
        light: srgb(100, 116, 139),
        dark: srgb(148, 163, 184)
    )

    public static let hoverFillNSColor = dynamicNSColor(
        light: srgb(15, 23, 42, alpha: 0.04),
        dark: srgb(255, 255, 255, alpha: 0.05)
    )

    public static let dividerNSColor = dynamicNSColor(
        light: srgb(15, 23, 42, alpha: 0.07),
        dark: srgb(255, 255, 255, alpha: 0.08)
    )

    public static let dangerNSColor = dynamicNSColor(
        light: srgb(220, 38, 38),
        dark: srgb(248, 113, 113)
    )

    public static func panelGlassTintAlpha(forTransparency transparency: Double, isDark: Bool) -> CGFloat {
        let fallback = isDark ? SearchConfig.defaultDarkPanelTransparency : SearchConfig.defaultLightPanelTransparency
        let t = SearchConfig.clampPanelTransparency(transparency, default: fallback)
        if isDark {
            return CGFloat(0.90 - 0.85 * t)
        }
        return CGFloat(0.64 - 0.60 * t)
    }

    public static let panelGlassTintNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: panelGlassTintAlpha(forTransparency: SearchConfig.defaultLightPanelTransparency, isDark: false)),
        dark: srgb(18, 19, 22, alpha: panelGlassTintAlpha(forTransparency: SearchConfig.defaultDarkPanelTransparency, isDark: true))
    )

    public static let panelGlassBorderNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.08),
        dark: srgb(255, 255, 255, alpha: 0.13)
    )

    public static let panelGlassInnerHighlightNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: 0.72),
        dark: srgb(255, 255, 255, alpha: 0.07)
    )

    public static let panelInputFillNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: 0.24),
        dark: srgb(255, 255, 255, alpha: 0.055)
    )

    public static let panelControlSurfaceNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.032),
        dark: srgb(255, 255, 255, alpha: 0.08)
    )

    public static let panelDividerNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.055),
        dark: srgb(255, 255, 255, alpha: 0.08)
    )

    public static let panelFooterBackdropNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: 0.004),
        dark: srgb(0, 0, 0, alpha: 0.16)
    )

    public static let panelPreviewBackdropNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: 0.004),
        dark: srgb(0, 0, 0, alpha: 0.10)
    )

    public static let panelGlassCardNSColor = dynamicNSColor(
        light: srgb(255, 255, 255, alpha: 0.28),
        dark: srgb(255, 255, 255, alpha: 0.05)
    )

    public static let panelPrimaryTextNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.88),
        dark: srgb(255, 255, 255, alpha: 0.94)
    )

    public static let panelSecondaryTextNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.50),
        dark: srgb(255, 255, 255, alpha: 0.56)
    )

    public static let panelRowHoverFillNSColor = dynamicNSColor(
        light: srgb(0, 0, 0, alpha: 0.035),
        dark: srgb(255, 255, 255, alpha: 0.06)
    )

    public static let canvasColor = Color(nsColor: canvasNSColor)
    public static let cardColor = Color(nsColor: cardNSColor)
    public static let subtleSurfaceColor = Color(nsColor: subtleSurfaceNSColor)
    public static let borderColor = Color(nsColor: borderNSColor)
    public static let primaryTextColor = Color(nsColor: primaryTextNSColor)
    public static let secondaryTextColor = Color(nsColor: secondaryTextNSColor)
    public static let hoverFillColor = Color(nsColor: hoverFillNSColor)
    public static let dividerColor = Color(nsColor: dividerNSColor)
    public static let dangerColor = Color(nsColor: dangerNSColor)
    public static let panelGlassTintColor = Color(nsColor: panelGlassTintNSColor)
    public static let panelGlassBorderColor = Color(nsColor: panelGlassBorderNSColor)
    public static let panelGlassInnerHighlightColor = Color(nsColor: panelGlassInnerHighlightNSColor)
    public static let panelInputFillColor = Color(nsColor: panelInputFillNSColor)
    public static let panelControlSurfaceColor = Color(nsColor: panelControlSurfaceNSColor)
    public static let panelDividerColor = Color(nsColor: panelDividerNSColor)
    public static let panelFooterBackdropColor = Color(nsColor: panelFooterBackdropNSColor)
    public static let panelPreviewBackdropColor = Color(nsColor: panelPreviewBackdropNSColor)
    public static let panelGlassCardColor = Color(nsColor: panelGlassCardNSColor)
    public static let panelPrimaryTextColor = Color(nsColor: panelPrimaryTextNSColor)
    public static let panelSecondaryTextColor = Color(nsColor: panelSecondaryTextNSColor)
    public static let panelRowHoverFillColor = Color(nsColor: panelRowHoverFillNSColor)

    public static func panelGlassTintNSColor(lightTransparency: Double, darkTransparency: Double) -> NSColor {
        dynamicNSColor(
            light: srgb(255, 255, 255, alpha: panelGlassTintAlpha(forTransparency: lightTransparency, isDark: false)),
            dark: srgb(18, 19, 22, alpha: panelGlassTintAlpha(forTransparency: darkTransparency, isDark: true))
        )
    }

    public static func panelGlassTintColor(lightTransparency: Double, darkTransparency: Double) -> Color {
        Color(nsColor: panelGlassTintNSColor(lightTransparency: lightTransparency, darkTransparency: darkTransparency))
    }

    @MainActor
    public static var activePanelGlassTintColor: Color {
        panelGlassTintColor(
            lightTransparency: state.lightPanelTransparency,
            darkTransparency: state.darkPanelTransparency
        )
    }

    @MainActor
    public static func activePanelBorderWidth(isDark: Bool) -> CGFloat {
        isDark ? state.darkPanelBorderWidth : state.lightPanelBorderWidth
    }

    @MainActor
    public static var accentColor: Color {
        accentColor(for: state.accent)
    }

    @MainActor
    public static var selectionFillColor: Color {
        selectionFillColor(for: state.accent)
    }

    @MainActor
    public static var focusBorderColor: Color {
        focusBorderColor(for: state.accent)
    }

    @MainActor
    public static var panelSelectedRowFillColor: Color {
        panelSelectedRowFillColor(for: state.accent)
    }

    public static func accentNSColor(for accent: ThemeAccent) -> NSColor {
        NSColor(name: nil) { appearance in
            resolvedAccentComponents(for: accent, appearance: appearance).accent
        }
    }

    public static func selectionFillNSColor(for accent: ThemeAccent) -> NSColor {
        NSColor(name: nil) { appearance in
            resolvedAccentComponents(for: accent, appearance: appearance).selectionFill
        }
    }

    public static func focusBorderNSColor(for accent: ThemeAccent) -> NSColor {
        NSColor(name: nil) { appearance in
            resolvedAccentComponents(for: accent, appearance: appearance).focusBorder
        }
    }

    public static func panelSelectedRowFillNSColor(for accent: ThemeAccent) -> NSColor {
        NSColor(name: nil) { appearance in
            resolvedAccentComponents(for: accent, appearance: appearance).panelSelectedRowFill
        }
    }

    public static func accentColor(for accent: ThemeAccent) -> Color {
        Color(nsColor: accentNSColor(for: accent))
    }

    public static func selectionFillColor(for accent: ThemeAccent) -> Color {
        Color(nsColor: selectionFillNSColor(for: accent))
    }

    public static func focusBorderColor(for accent: ThemeAccent) -> Color {
        Color(nsColor: focusBorderNSColor(for: accent))
    }

    public static func panelSelectedRowFillColor(for accent: ThemeAccent) -> Color {
        Color(nsColor: panelSelectedRowFillNSColor(for: accent))
    }

    public static let inputFocusBorderWidth: CGFloat = 1.0
    public static let inputFocusShadowRadius: CGFloat = 0.0
    public static let panelCornerRadius: CGFloat = 14.0
    public static let inputCornerRadius: CGFloat = 10.0
    public static let rowCornerRadius: CGFloat = 8.0

    @MainActor
    public static func apply(mode: ThemeMode, to window: NSWindow? = nil) {
        let appearance = nsAppearance(for: mode)
        let app: NSApplication? = NSApp
        app?.appearance = appearance
        window?.appearance = appearance
    }

    @MainActor
    public static func apply(
        mode: ThemeMode,
        accent: ThemeAccent,
        lightPanelBorderWidth: Double = SearchConfig.defaultLightPanelBorderWidth,
        darkPanelBorderWidth: Double = SearchConfig.defaultDarkPanelBorderWidth,
        lightPanelTransparency: Double = SearchConfig.defaultLightPanelTransparency,
        darkPanelTransparency: Double = SearchConfig.defaultDarkPanelTransparency,
        to window: NSWindow? = nil
    ) {
        state.accent = accent
        state.lightPanelBorderWidth = CGFloat(
            SearchConfig.clampPanelBorderWidth(
                lightPanelBorderWidth,
                default: SearchConfig.defaultLightPanelBorderWidth
            )
        )
        state.darkPanelBorderWidth = CGFloat(
            SearchConfig.clampPanelBorderWidth(
                darkPanelBorderWidth,
                default: SearchConfig.defaultDarkPanelBorderWidth
            )
        )
        state.lightPanelTransparency = SearchConfig.clampPanelTransparency(
            lightPanelTransparency,
            default: SearchConfig.defaultLightPanelTransparency
        )
        state.darkPanelTransparency = SearchConfig.clampPanelTransparency(
            darkPanelTransparency,
            default: SearchConfig.defaultDarkPanelTransparency
        )
        apply(mode: mode, to: window)
    }

    public static func nsAppearance(for mode: ThemeMode) -> NSAppearance? {
        switch mode {
        case .system:
            return nil
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }

    public static func resolvedHex(for color: NSColor, appearance: NSAppearance) -> String? {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        guard let srgbColor = resolved else { return nil }
        let r = Int((srgbColor.redComponent * 255.0).rounded())
        let g = Int((srgbColor.greenComponent * 255.0).rounded())
        let b = Int((srgbColor.blueComponent * 255.0).rounded())
        return String(format: "%02x%02x%02x", r, g, b)
    }

    private struct AccentComponents {
        let accent: NSColor
        let selectionFill: NSColor
        let focusBorder: NSColor
        let panelSelectedRowFill: NSColor
    }

    private static func resolvedAccentComponents(
        for accent: ThemeAccent,
        appearance: NSAppearance
    ) -> AccentComponents {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        switch accent {
        case .purple:
            if isDark {
                return AccentComponents(
                    accent: srgb(99, 102, 241),
                    selectionFill: srgb(99, 102, 241, alpha: 0.22),
                    focusBorder: srgb(99, 102, 241, alpha: 0.90),
                    panelSelectedRowFill: srgb(99, 102, 241, alpha: 0.22)
                )
            }
            return AccentComponents(
                accent: srgb(79, 70, 229),
                selectionFill: srgb(79, 70, 229, alpha: 0.12),
                focusBorder: srgb(79, 70, 229, alpha: 0.85),
                panelSelectedRowFill: srgb(79, 70, 229, alpha: 0.10)
            )
        case .blue:
            if isDark {
                return AccentComponents(
                    accent: srgb(10, 132, 255),
                    selectionFill: srgb(10, 132, 255, alpha: 0.24),
                    focusBorder: srgb(10, 132, 255, alpha: 0.90),
                    panelSelectedRowFill: srgb(10, 132, 255, alpha: 0.22)
                )
            }
            return AccentComponents(
                accent: srgb(0, 122, 255),
                selectionFill: srgb(0, 122, 255, alpha: 0.13),
                focusBorder: srgb(0, 122, 255, alpha: 0.85),
                panelSelectedRowFill: srgb(0, 122, 255, alpha: 0.10)
            )
        case .gray:
            if isDark {
                return AccentComponents(
                    accent: srgb(142, 142, 147),
                    selectionFill: srgb(142, 142, 147, alpha: 0.24),
                    focusBorder: srgb(142, 142, 147, alpha: 0.88),
                    panelSelectedRowFill: srgb(255, 255, 255, alpha: 0.11)
                )
            }
            return AccentComponents(
                accent: srgb(82, 82, 91),
                selectionFill: srgb(82, 82, 91, alpha: 0.13),
                focusBorder: srgb(82, 82, 91, alpha: 0.80),
                panelSelectedRowFill: srgb(0, 0, 0, alpha: 0.075)
            )
        }
    }

    private static func dynamicNSColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return dark
            }
            return light
        }
    }

    private static func srgb(_ r: Int, _ g: Int, _ b: Int, alpha: CGFloat = 1.0) -> NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: alpha
        )
    }
}
