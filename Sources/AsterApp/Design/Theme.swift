import AppKit
import SwiftUI

/// The only place with literal colors, sizes and durations. See docs/design.md.
enum Theme {
    // MARK: Color
    /// The same colors for AppKit: they follow the appearance and the contrast when drawn.
    enum Native {
        static let canvas = dynamic(light: 0xFFFFFF, dark: 0x1A1A1C)
        static let raised = dynamic(light: 0xF6F6F7, dark: 0x242427)
        static let hover = overlay(light: 0.04, dark: 0.06)
        static let selected = overlay(light: 0.07, dark: 0.10)
        static let line = overlay(light: 0.09, dark: 0.10, contrast: 0.35)
        static let ink = dynamic(light: 0x1C1C1E, dark: 0xF2F2F4, lightContrast: 0x000000, darkContrast: 0xFFFFFF)
        static let inkSoft = dynamic(light: 0x5E5E64, dark: 0xA9A9B0, lightContrast: 0x3A3A3F, darkContrast: 0xD2D2D8)
        static let inkFaint = dynamic(light: 0x8E8E94, dark: 0x77777F, lightContrast: 0x5E5E64, darkContrast: 0xA9A9B0)
        static let accent = dynamic(light: 0x2B62E3, dark: 0x7FA2FF)
        static let positive = dynamic(light: 0x1E7F4C, dark: 0x5CC58B)
        static let warning = dynamic(light: 0x9A5B00, dark: 0xE9B04F)
        static let danger = dynamic(light: 0xC0362C, dark: 0xFF8278)
    }
    static let canvas = Color(nsColor: Native.canvas)
    /// Over the window while something floats on it.
    static let dim = Color.black.opacity(0.08)
    static let raised = Color(nsColor: Native.raised)
    static let hover = Color(nsColor: Native.hover)
    static let selected = Color(nsColor: Native.selected)
    static let line = Color(nsColor: Native.line)
    static let ink = Color(nsColor: Native.ink)
    static let inkSoft = Color(nsColor: Native.inkSoft)
    /// Decorative only: never for text that carries meaning.
    static let inkFaint = Color(nsColor: Native.inkFaint)
    static let accent = Color(nsColor: Native.accent)
    static let positive = Color(nsColor: Native.positive)
    static let warning = Color(nsColor: Native.warning)
    static let danger = Color(nsColor: Native.danger)

    // MARK: Space: a 4-point grid
    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32, xxxl: CGFloat = 48
    }
    enum Radius { static let control: CGFloat = 6, card: CGFloat = 10, floating: CGFloat = 16 }
    enum Width { static let reading: CGFloat = 720, sidebar: CGFloat = 220, inspector: CGFloat = 300, bar: CGFloat = 560, roomy: CGFloat = 1000 }

    // MARK: Type
    static let title = Font.title.weight(.semibold)
    static let heading = Font.title3.weight(.semibold)
    static let body = Font.body
    /// One point over the body the person chose in System Settings.
    static let readingSize = NSFont.preferredFont(forTextStyle: .body).pointSize + 1
    static let reading = Font.system(size: readingSize).leading(.loose)
    static let caption = Font.subheadline
    static let code = Font.system(.callout, design: .monospaced)

    // MARK: Motion
    static let quick = Animation.easeOut(duration: 0.12)
    static let standard = Animation.easeOut(duration: 0.18)

    private static func dynamic(light: UInt32, dark: UInt32, lightContrast: UInt32? = nil, darkContrast: UInt32? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: hex(dark)
            case .accessibilityHighContrastAqua: hex(lightContrast ?? light)
            case .accessibilityHighContrastDarkAqua: hex(darkContrast ?? dark)
            default: hex(light)
            }
        }
    }
    private static func overlay(light: Double, dark: Double, contrast: Double? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let strong = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            return NSColor(white: isDark ? 1 : 0, alpha: strong ? (contrast ?? (isDark ? dark : light) * 1.6) : (isDark ? dark : light))
        }
    }
    nonisolated private static func hex(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255, alpha: 1)
    }
}
