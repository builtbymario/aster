import SwiftUI

/// The small wheel of something in progress. AppKit keeps the color it was born with, so it is made
/// again when the appearance changes.
struct Spinner: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { ProgressView().controlSize(.mini).id(scheme) }
}

// MARK: Buttons

/// The one main action of a view.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body.weight(.medium))
            .foregroundStyle(Theme.canvas)
            .padding(.horizontal, Theme.Space.m).frame(minHeight: 28)
            .background(Theme.ink.opacity(configuration.isPressed ? 0.75 : 1), in: .rect(cornerRadius: Theme.Radius.control))
            .opacity(enabled ? 1 : 0.35)
            .contentShape(.rect)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    var role: Color = Theme.ink
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body)
            .foregroundStyle(role)
            .padding(.horizontal, Theme.Space.m).frame(minHeight: 28)
            .background(configuration.isPressed ? Theme.selected : hovering ? Theme.hover : .clear, in: .rect(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

/// An icon with no frame until the pointer is over it. Always give it a title: it is the tooltip and the spoken label.
struct IconButton: View {
    var title: String
    var symbol: String
    var active = false
    var size: CGFloat = 28
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    init(_ title: String, symbol: String, active: Bool = false, size: CGFloat = 28, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.active = active; self.size = size; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14))
                .foregroundStyle(active ? Theme.accent : hovering ? Theme.ink : Theme.inkSoft)
                .frame(width: size, height: size)
                .background(hovering && enabled ? Theme.hover : .clear, in: .rect(cornerRadius: Theme.Radius.control))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).opacity(enabled ? 1 : 0.35).onHover { hovering = $0 }
        .help(title).accessibilityLabel(title).accessibilityAddTraits(active ? .isSelected : [])
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle { static var primary: Self { .init() } }
extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: Self { .init() }
    static var destructive: Self { .init(role: Theme.danger) }
}

// MARK: Containers

extension View {
    /// A group of related content on `raised`, without shadow.
    func card(padding: CGFloat = Theme.Space.l) -> some View {
        self.padding(padding).background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card))
    }
    /// For what floats over other windows or content: the only place with material and shadow.
    func floating(radius: CGFloat = Theme.Radius.floating) -> some View { modifier(Floating(radius: radius)) }
    /// Highlights a row under the pointer and when selected.
    func row(selected: Bool = false) -> some View { modifier(RowBackground(selected: selected)) }
    /// Centers content in the reading column.
    func readingColumn() -> some View { frame(maxWidth: Theme.Width.reading).frame(maxWidth: .infinity) }
}

private struct Floating: ViewModifier {
    var radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        if #available(macOS 26, *), !opaque {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            content
                .background(opaque ? AnyShapeStyle(Theme.canvas) : AnyShapeStyle(.regularMaterial), in: .rect(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.line))
                .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        }
    }
}

private struct RowBackground: ViewModifier {
    var selected: Bool
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(selected ? Theme.selected : hovering ? Theme.hover : .clear, in: .rect(cornerRadius: Theme.Radius.control))
            .contentShape(.rect).onHover { hovering = $0 }
    }
}

// MARK: Small pieces

struct SectionTitle<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing
    init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) { self.title = title; self.trailing = trailing() }
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Text(title).font(Theme.heading).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// A state in words with its icon. Color never carries the meaning alone.
struct StatusLabel: View {
    enum Tone { case neutral, active, positive, warning, danger
        var color: Color { switch self { case .neutral: Theme.inkSoft; case .active: Theme.accent; case .positive: Theme.positive; case .warning: Theme.warning; case .danger: Theme.danger } }
    }
    var title: String, symbol: String, tone: Tone
    init(_ title: String, symbol: String, tone: Tone = .neutral) { self.title = title; self.symbol = symbol; self.tone = tone }
    var body: some View {
        Label(title, systemImage: symbol).font(Theme.caption).foregroundStyle(tone.color).labelStyle(TightLabel())
    }
}
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: Theme.Space.xs) { configuration.icon.imageScale(.small); configuration.title } }
}

struct Chip: View {
    var title: String, symbol: String?
    init(_ title: String, symbol: String? = nil) { self.title = title; self.symbol = symbol }
    var body: some View {
        HStack(spacing: Theme.Space.xs) { if let symbol { Image(systemName: symbol).imageScale(.small) }; Text(title).lineLimit(1) }
            .font(Theme.caption).foregroundStyle(Theme.inkSoft)
            .padding(.horizontal, Theme.Space.s).frame(minHeight: 22)
            .background(Theme.raised, in: .capsule).overlay(Capsule().strokeBorder(Theme.line))
    }
}

/// An empty screen says what it is for and offers one thing to do.
struct EmptyState: View {
    var symbol: String, title: String, message: String
    var action: (title: String, run: () -> Void)?
    var body: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(Theme.inkFaint).accessibilityHidden(true)
            VStack(spacing: Theme.Space.xs) {
                Text(title).font(Theme.heading).foregroundStyle(Theme.ink)
                Text(message).font(Theme.body).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center).frame(maxWidth: 360)
            }
            if let action { Button(action.title, action: action.run).buttonStyle(.primary).padding(.top, Theme.Space.xs) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(Theme.Space.xl)
    }
}

/// A thin bar for quotas and budgets.
struct Meter: View {
    var value: Double
    var body: some View {
        GeometryReader { box in
            Capsule().fill(Theme.selected)
                .overlay(alignment: .leading) {
                    Capsule().fill(value >= 0.95 ? Theme.danger : value >= 0.8 ? Theme.warning : Theme.ink).frame(width: max(4, box.size.width * min(1, max(0, value))))
                }
        }
        .frame(height: 4)
        .accessibilityElement().accessibilityLabel(Text(verbatim: "\(Int((value * 100).rounded())) %"))
    }
}
