import AsterKit
import SwiftUI

/// Every model of every connection, live, with what it costs or what is left of the plan.
struct ModelPicker: View {
    @Environment(AppCore.self) private var core
    var composer: ComposerModel
    @State private var query = ""
    @State private var highlighted: ModelRoute?
    @FocusState private var searching: Bool

    var body: some View {
        let menu = ModelMenu(core.models.connections, query: query, favourites: core.preferences.favourites)
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
                TextField(L("Buscar modelo"), text: $query).textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let route = highlighted ?? menu.routes.first { choose(route) } }
                if core.models.refreshing { Spinner().frame(width: 24) } else {
                    IconButton(L("Actualizar la lista"), symbol: "arrow.clockwise", size: 24) { Task { await core.models.refresh() } }
                }
            }
            .font(Theme.body).padding(.horizontal, Theme.Space.m).frame(height: 40)
            Divider().overlay(Theme.line)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(menu.tiers, id: \.self) { tier in
                            row(.automatic(tier), menu) { TierRow(tier: tier, now: core.models.automatic[tier], selected: composer.currentRoute == .automatic(tier)) }
                        }
                        if !menu.favourites.isEmpty {
                            GroupHeader(title: L("Favoritos"))
                            ForEach(menu.favourites) { model in row(.exact(model.ref), menu, anchor: "f") { ModelRow(model: model, kind: kind(model), selected: isSelected(model)) } }
                        }
                        ForEach(menu.groups) { group in
                            GroupHeader(title: group.connection.name, connection: group.connection)
                            ForEach(group.models) { model in row(.exact(model.ref), menu) { ModelRow(model: model, kind: group.connection.kind, selected: isSelected(model)) } }
                        }
                        if menu.routes.isEmpty { Text(L("Ningún modelo coincide")).foregroundStyle(Theme.inkSoft).frame(maxWidth: .infinity).padding(Theme.Space.xl) }
                        if core.models.loaded, core.models.connections.isEmpty {
                            VStack(spacing: Theme.Space.m) {
                                Text(L("Conecta una IA para ver sus modelos.")).foregroundStyle(Theme.inkSoft)
                                Button(L("Conectar")) { composer.pickerOpen = false; core.openSettings(.models) }.buttonStyle(.primary)
                            }
                            .frame(maxWidth: .infinity).padding(Theme.Space.xl)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { _, route in if let route { reader.scrollTo(route) } }
            }
            Divider().overlay(Theme.line)
            EffortBar(composer: composer, efforts: efforts)
        }
        .font(Theme.body).frame(width: 380, height: 460)
        .onAppear { searching = true }
        .task(id: core.models.connections) { await core.models.findAutomatic(core.services.router) }
        .onKeyPress(.downArrow) { move(1, menu); return .handled }
        .onKeyPress(.upArrow) { move(-1, menu); return .handled }
        .onChange(of: query) { highlighted = nil }
    }

    private func isSelected(_ model: ModelInfo) -> Bool { composer.currentRoute == .exact(model.ref) }
    private func kind(_ model: ModelInfo) -> ConnectionKind { core.models.connections.first { $0.id == model.ref.provider }?.kind ?? .apiKey }
    /// What the chosen model accepts; an automatic route adapts whatever is asked.
    private var efforts: [Effort] {
        guard case .exact(let ref) = composer.currentRoute else { return [.low, .medium, .high] }
        return core.models.info(ref)?.efforts ?? []
    }
    private func row(_ route: ModelRoute, _ menu: ModelMenu, anchor: String = "", @ViewBuilder content: () -> some View) -> some View {
        Button { choose(route) } label: { content().padding(.horizontal, Theme.Space.s).row(selected: highlighted == route) }
            .buttonStyle(.plain).id(anchor.isEmpty ? AnyHashable(route) : AnyHashable(anchor + "\(route)"))
    }
    private func move(_ offset: Int, _ menu: ModelMenu) {
        guard !menu.routes.isEmpty else { return }
        let current = highlighted.flatMap(menu.routes.firstIndex) ?? (offset > 0 ? -1 : menu.routes.count)
        highlighted = menu.routes[min(max(0, current + offset), menu.routes.count - 1)]
    }
    /// For this conversation, and for the next ones too.
    private func choose(_ route: ModelRoute) {
        composer.route = route; core.preferences.route = route
        if let effort = composer.currentEffort, !efforts.contains(effort) { composer.effort = nil; core.preferences.effort = nil }
        composer.pickerOpen = false
        core.focusComposer()
    }
}

private struct TierRow: View {
    @Environment(AppCore.self) private var core
    var tier: ModelTier
    /// The model that would answer now.
    var now: ModelShelf.Automatic?
    var selected: Bool
    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: tier.symbol).foregroundStyle(Theme.inkSoft).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(tier.name).foregroundStyle(Theme.ink)
                Text([now.map { core.models.name($0.ref) }, tier.detail].compactMap(\.self).joined(separator: " · ")).font(Theme.caption).foregroundStyle(Theme.inkSoft).lineLimit(1)
            }
            Spacer(minLength: 0)
            if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
        }
        .frame(height: 44).help(now?.reason ?? "").accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The connection, whether it answers and what is left of its plan.
private struct GroupHeader: View {
    var title: String
    var connection: ModelConnection?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s) {
                Text(title).font(Theme.caption.weight(.semibold)).foregroundStyle(Theme.inkSoft)
                switch connection?.status {
                case .checking: Spinner()
                case .failed(let reason): StatusLabel(L("Sin conexión"), symbol: "exclamationmark.triangle", tone: .warning).help(reason)
                case .ready, nil: EmptyView()
                }
                Spacer(minLength: 0)
                if let quota { Text(quota.text).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit() }
            }
            if let quota { Meter(value: quota.used) }
        }
        .padding(.horizontal, Theme.Space.s).padding(.top, Theme.Space.m).padding(.bottom, Theme.Space.xs)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
    /// The window closest to running out is the one that matters.
    private var quota: (used: Double, text: String)? {
        guard let window = connection?.quota?.windows.max(by: { $0.used < $1.used }) else { return nil }
        let left = LF("Queda %@ %", "\(Int(((1 - window.used) * 100).rounded()))")
        return (window.used, [window.label, left, window.resets.map { LF("vuelve %@", Format.until($0)) }].compactMap(\.self).joined(separator: " · "))
    }
}

private struct ModelRow: View {
    @Environment(AppCore.self) private var core
    var model: ModelInfo, kind: ConnectionKind, selected: Bool
    @State private var hovering = false
    var body: some View {
        let favourite = core.preferences.favourites.contains(model.ref)
        HStack(spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.name).foregroundStyle(Theme.ink).lineLimit(1)
                Text(detail).font(Theme.caption).foregroundStyle(Theme.inkSoft).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            IconButton(favourite ? L("Quitar de favoritos") : L("Añadir a favoritos"), symbol: favourite ? "star.fill" : "star", size: 24) {
                if favourite { core.preferences.favourites.remove(model.ref) } else { core.preferences.favourites.insert(model.ref) }
            }
            .opacity(hovering || favourite ? 1 : 0)
        }
        .frame(height: 44).onHover { hovering = $0 }.accessibilityElement(children: .combine).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var detail: String {
        let cost: String? = switch kind {
        case .plan: L("incluido en tu plan")
        case .local, .onDevice: L("en este Mac, gratis")
        case .hub: L("lo paga tu empresa")
        case .apiKey: model.pricing.map { LF("%@ / %@ por millón", Format.price($0.input), Format.price($0.output)) }
        }
        return [model.contextWindow.map { LF("%@ de contexto", Format.tokens($0)) }, cost].compactMap(\.self).joined(separator: " · ")
    }
}

private struct EffortBar: View {
    @Environment(AppCore.self) private var core
    var composer: ComposerModel
    var efforts: [Effort]
    var body: some View {
        let choice = Binding<Effort?> { composer.currentEffort } set: { composer.effort = $0; core.preferences.effort = $0 }
        HStack(spacing: Theme.Space.m) {
            Text(L("Esfuerzo")).foregroundStyle(Theme.inkSoft)
            if efforts.isEmpty { Spacer(); Text(L("Este modelo no lo ajusta")).font(Theme.caption).foregroundStyle(Theme.inkSoft) } else {
                Picker(L("Esfuerzo"), selection: choice) {
                    Text(L("Auto")).tag(Effort?.none)
                    ForEach(efforts, id: \.self) { Text($0.name).tag(Effort?.some($0)) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }
        }
        .padding(.horizontal, Theme.Space.m).frame(height: 44)
    }
}
