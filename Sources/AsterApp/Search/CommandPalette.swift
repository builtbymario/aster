import AsterKit
import SwiftUI

/// ⌘K: does things and goes to places without leaving the keyboard.
struct CommandPalette: View {
    @Environment(AppCore.self) private var core
    @State private var finder: Finder?
    var body: some View {
        ZStack(alignment: .top) {
            // Anywhere outside closes it.
            Color.black.opacity(0.08).contentShape(.rect).onTapGesture { core.paletteOpen = false }.accessibilityHidden(true)
            if let finder { PalettePanel(finder: finder).padding(.top, 90).padding(.horizontal, Theme.Space.xl) }
        }
        .ignoresSafeArea()
        .onAppear { finder = Finder(core: core) }
        .transition(.opacity)
    }
}

private struct PalettePanel: View {
    @Environment(AppCore.self) private var core
    @Bindable var finder: Finder
    @State private var index = 0
    @FocusState private var focused: Bool

    var body: some View {
        let sections = finder.results(actions: actions, limit: 6), items = sections.flatMap(\.items)
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
                TextField(L("Busca o escribe lo que quieres hacer…"), text: $finder.query).textFieldStyle(.plain).focused($focused)
                    .onSubmit { run(items, at: index) }
            }
            .font(.system(size: Theme.readingSize + 2)).padding(.horizontal, Theme.Space.l).frame(height: 52)
            Divider().overlay(Theme.line)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sections, id: \.section) { section, found in
                            Text(section.title).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.inkSoft).padding(.horizontal, Theme.Space.s).padding(.top, Theme.Space.m).padding(.bottom, Theme.Space.xs).accessibilityAddTraits(.isHeader)
                            ForEach(found) { item in
                                Button { run(item) } label: { FoundRow(item: item, selected: items.indices.contains(index) && items[index].id == item.id) }.buttonStyle(.plain).id(item.id)
                            }
                        }
                        if items.isEmpty { Button { ask() } label: { Label(LF("Preguntar a Aster: «%@»", finder.query), systemImage: "bubble.left").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Theme.Space.s).frame(height: 36).row(selected: true) }.buttonStyle(.plain) }
                    }
                    .font(Theme.body).padding(.horizontal, Theme.Space.s).padding(.bottom, Theme.Space.s).padding(.top, items.isEmpty ? Theme.Space.s : 0)
                }
                .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
                .onChange(of: index) { _, new in if items.indices.contains(new) { reader.scrollTo(items[new].id) } }
            }
        }
        .frame(maxWidth: Theme.Width.bar).floating()
        .onAppear { focused = true }
        .onChange(of: finder.query) { index = 0 }
        .onKeyPress(.downArrow) { index = min(index + 1, max(0, items.count - 1)); return .handled }
        .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
        .onExitCommand { core.paletteOpen = false }
        .accessibilityElement(children: .contain).accessibilityLabel(L("Buscar y mandar"))
    }
    private var actions: [FoundItem] {
        AppCommand.all.filter { $0.enabled(core) }.map { FoundItem(id: $0.id, section: .actions, title: $0.title, detail: $0.shortcut?.label ?? "", symbol: $0.symbol, keywords: $0.keywords, run: $0.run) }
    }
    private func run(_ items: [FoundItem], at index: Int) { if items.indices.contains(index) { run(items[index]) } else { ask() } }
    private func run(_ item: FoundItem) { core.paletteOpen = false; item.run(core) }
    /// Nothing matches: it is probably a question.
    private func ask() {
        guard !finder.query.allSatisfy(\.isWhitespace) else { return }
        core.paletteOpen = false
        core.newChat(draft: ComposerDraft(text: finder.query))
    }
}

private struct FoundRow: View {
    var item: FoundItem, selected: Bool
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: item.symbol).foregroundStyle(Theme.inkSoft).frame(width: 20)
            Text(item.title).foregroundStyle(Theme.ink).lineLimit(1).layoutPriority(1)
            Spacer(minLength: Theme.Space.s)
            ExcerptText(item.detail).foregroundStyle(Theme.inkSoft).lineLimit(1)
        }
        .padding(.horizontal, Theme.Space.s).frame(height: 34).row(selected: selected).accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ExcerptText: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Excerpt.pieces(text).reduce(Text(verbatim: "")) { $0 + ($1.match ? Text(verbatim: $1.text).fontWeight(.semibold).foregroundStyle(Theme.ink) : Text(verbatim: $1.text)) }
    }
}
