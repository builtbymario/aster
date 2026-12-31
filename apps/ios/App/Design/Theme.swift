import SwiftUI

/// The colors and measures of docs/design.md. No screen uses a literal color.
enum Theme {
    static let canvas = color(0xFFFFFF, 0x1A1A1C)
    static let raised = color(0xF6F6F7, 0x242427)
    static let line = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: $0.accessibilityContrast == .high ? 0.35 : 0.10) : UIColor(white: 0, alpha: $0.accessibilityContrast == .high ? 0.35 : 0.09) })
    static let ink = color(0x1C1C1E, 0xF2F2F4, contrast: (0x000000, 0xFFFFFF))
    static let inkSoft = color(0x5E5E64, 0xA9A9B0, contrast: (0x3A3A3F, 0xD2D2D8))
    static let accent = color(0x2B62E3, 0x7FA2FF)
    static let positive = color(0x1E7F4C, 0x5CC58B)
    static let warning = color(0x9A5B00, 0xE9B04F)
    static let danger = color(0xC0362C, 0xFF8278)

    enum Space { static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32 }
    enum Radius { static let card: CGFloat = 10, floating: CGFloat = 16 }

    private static func color(_ light: UInt32, _ dark: UInt32, contrast: (UInt32, UInt32)? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let pair = traits.accessibilityContrast == .high ? contrast ?? (light, dark) : (light, dark)
            let hex = traits.userInterfaceStyle == .dark ? pair.1 : pair.0
            return UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// The main button of a screen is ink on canvas; the others, a quiet box.
struct WideButton: ButtonStyle {
    var isMain = true
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Space.l).padding(.vertical, Theme.Space.m).frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(isMain ? Theme.canvas : Theme.ink)
            .background(isMain ? Theme.ink : Theme.raised, in: .rect(cornerRadius: Theme.Radius.floating))
            .overlay { if !isMain { RoundedRectangle(cornerRadius: Theme.Radius.floating).strokeBorder(Theme.line) } }
            .contentShape(.rect(cornerRadius: Theme.Radius.floating))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// The mark: six even petals around an open center, as on the Mac.
struct AsterMark: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height), width = side * 0.17
        let petal = Path(roundedRect: CGRect(x: -width / 2, y: side * 0.13, width: width, height: side * 0.36), cornerRadius: width / 2)
        return (0..<6).reduce(into: Path()) { path, index in
            path.addPath(petal, transform: CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: Double(index) * .pi / 3))
        }
    }
}
