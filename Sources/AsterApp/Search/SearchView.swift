import AsterKit
import SwiftUI

/// The whole workspace: conversations, what was said in them, tasks, projects and what Aster remembers.
struct SearchView: View {
    @Environment(AppCore.self) private var core
    @State private var finder: Finder?
    @State private var scope: FoundItem.Section?
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var core = core
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
                    TextField(L("Buscar en todo Aster"), text: $core.searchText).textFieldStyle(.plain).focused($focused)
                    if !core.searchText.isEmpty { IconButton(L("Borrar"), symbol: "xmark.circle.fill", size: 24) { core.searchText = ""; focused = true } }
                }
                .font(Theme.reading).padding(.horizontal, Theme.Space.m).frame(height: 40)
                .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.card)).overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(focused ? Theme.inkFaint.opacity(0.6) : Theme.line))
                Picker(L("Dónde"), selection: $scope) {
                    Text(L("Todo")).tag(FoundItem.Section?.none)
                    ForEach([FoundItem.Section.conversations, .messages, .tasks, .projects, .memories], id: \.self) { Text($0.title).tag(FoundItem.Section?.some($0)) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.vertical, Theme.Space.l)
            results
        }
        .navigationTitle(L("Buscar"))
        .onAppear { focused = true; let new = finder ?? Finder(core: core); finder = new; new.query = core.searchText }
        .onChange(of: core.searchText) { _, text in finder?.query = text }
    }
    @ViewBuilder private var results: some View {
        let sections = (finder?.results(actions: [], limit: 30) ?? []).filter { scope == nil || $0.section == scope }
        if core.searchText.allSatisfy(\.isWhitespace) {
            EmptyState(symbol: "magnifyingglass", title: L("Encuentra lo que dijiste o te dijeron"), message: L("Busca una palabra, un nombre o una cifra en todas tus conversaciones, tareas y proyectos."))
        } else if sections.isEmpty, finder?.searching == false {
            EmptyState(symbol: "magnifyingglass", title: L("Sin resultados"), message: LF("Nada coincide con «%@». Prueba con menos palabras.", core.searchText))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections, id: \.section) { section, items in
                        SectionTitle(section.title).padding(.top, Theme.Space.l).padding(.bottom, Theme.Space.xs)
                        ForEach(items) { item in Button { item.run(core) } label: { HitRow(item: item) }.buttonStyle(.plain).padding(.horizontal, -Theme.Space.s) }
                    }
                }
                .readingColumn().padding(.horizontal, Theme.Space.xl).padding(.bottom, Theme.Space.xxxl)
            }
        }
    }
}

private struct HitRow: View {
    var item: FoundItem
    /// Short facts (a date) go at the end of the line; an extract goes below the title.
    private var isExcerpt: Bool { item.detail.contains("«") || item.detail.count > 24 }
    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            Image(systemName: item.symbol).foregroundStyle(Theme.inkSoft).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).foregroundStyle(Theme.ink).lineLimit(1)
                if isExcerpt { ExcerptText(item.detail).foregroundStyle(Theme.inkSoft).lineLimit(2) }
            }
            Spacer(minLength: Theme.Space.s)
            if !isExcerpt, !item.detail.isEmpty { Text(item.detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit() }
        }
        .font(Theme.body).padding(.horizontal, Theme.Space.s).padding(.vertical, 7).row().accessibilityElement(children: .combine)
    }
}
