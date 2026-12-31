import AsterKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Environment(AppCore.self) private var core
    @Bindable var composer: ComposerModel
    var placeholder: String
    var isRunning = false
    var stopping = false
    var send: () -> Void
    var stop: () -> Void = {}
    var editLast: () -> Void = {}
    @State private var height: CGFloat = 24
    @State private var focused = false
    @State private var choosingFiles = false
    @State private var plan: ModelConnection?

    /// What the plan in use depends on. After each answer the automatic choice may be another.
    private struct PlanQuestion: Hashable { var route: ModelRoute, connections: [String], working: Bool }

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            box
            if let page = plan?.usagePage {
                HStack(spacing: Theme.Space.s) {
                    Text(L("Usando tu plan de ChatGPT"))
                    Link(L("Gestionar uso"), destination: page).underline()
                }
                .font(Theme.caption).foregroundStyle(Theme.inkSoft).tint(Theme.inkSoft).lineLimit(1)
            }
        }
        .task(id: PlanQuestion(route: composer.currentRoute, connections: core.models.connections.map(\.id), working: isRunning)) {
            let found = await core.models.plan(for: composer.currentRoute, router: core.services.router)
            if !Task.isCancelled { plan = found }
        }
    }
    private var box: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if composer.draft.editing != nil { banner(L("Corriges un mensaje. Al enviarlo se borra lo que venía después."), symbol: "pencil", close: { composer.draft = ComposerDraft() }) }
            if let problem = composer.problem { banner(problem, symbol: "exclamationmark.triangle", close: { composer.problem = nil }) }
            if !composer.draft.attachments.isEmpty || composer.reading > 0 { attachments }
            ComposerEditor(composer: composer, placeholder: placeholder, returnSends: core.preferences.returnSends, focus: core.composerFocus, isRunning: isRunning, send: send, stop: stop, editLast: editLast, height: $height, focused: $focused)
                .frame(height: height)
                .padding(.horizontal, Theme.Space.xs)
            controls
        }
        .padding(.horizontal, Theme.Space.m).padding(.top, Theme.Space.m).padding(.bottom, Theme.Space.s)
        .background(Theme.raised, in: .rect(cornerRadius: Theme.Radius.floating))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.floating).strokeBorder(focused ? Theme.inkFaint.opacity(0.6) : Theme.line))
        .overlay(alignment: .topLeading) {
            if !composer.suggestions.isEmpty {
                let gap = Theme.Space.s
                SuggestionList(composer: composer).alignmentGuide(.top) { $0[.bottom] + gap }
            }
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { composer.attach(urls) }
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.Space.xs) {
            IconButton(L("Adjuntar archivos"), symbol: "paperclip") { choosingFiles = true }
            ToolsMenu(composer: composer)
            ModelButton(composer: composer)
            Spacer(minLength: Theme.Space.s)
            if composer.canDictate { IconButton(composer.dictating ? L("Terminar de dictar") : L("Dictar"), symbol: composer.dictating ? "mic.fill" : "mic", active: composer.dictating) { composer.toggleDictation() } }
            if isRunning { RoundButton(title: stopping ? L("Parando…") : L("Parar"), symbol: "stop.fill", action: stop).disabled(stopping) }
            // While Aster works there is something to send only once it is written.
            if !isRunning || composer.canSend { RoundButton(title: L("Enviar"), symbol: "arrow.up", action: send).disabled(!composer.canSend) }
        }
        .padding(.leading, -2)
    }
    private var attachments: some View {
        Flow(spacing: Theme.Space.s) {
            ForEach(composer.draft.attachments) { file in
                Group { if file.isImage { Thumbnail(data: file.blob.data, side: 56) } else { FileChip(name: file.blob.name, bytes: file.blob.data.count) } }
                    .overlay(alignment: .topTrailing) {
                        Button { composer.remove(file) } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.canvas).frame(width: 18, height: 18).background(Theme.ink, in: .circle).padding(3).contentShape(.rect)
                        }
                        .buttonStyle(.plain).offset(x: 8, y: -8).help(L("Quitar")).accessibilityLabel(LF("Quitar %@", file.blob.name))
                    }
            }
            if composer.reading > 0 { ProgressView().controlSize(.small).frame(width: 56, height: 44).accessibilityLabel(L("Leyendo archivos")) }
        }
        .padding(.top, Theme.Space.xs)
    }
    private func banner(_ text: String, symbol: String, close: @escaping () -> Void) -> some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: symbol).imageScale(.small).foregroundStyle(Theme.inkSoft).accessibilityHidden(true)
            Text(text).font(Theme.caption).foregroundStyle(Theme.inkSoft).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(L("Cerrar"), symbol: "xmark", size: 24, action: close)
        }
        .padding(.horizontal, Theme.Space.xs)
    }
}

/// The one filled control of the composer.
private struct RoundButton: View {
    var title: String, symbol: String
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.canvas)
                .frame(width: 28, height: 28).background(Theme.ink.opacity(enabled ? 1 : 0.25), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

private struct ToolsMenu: View {
    @Environment(AppCore.self) private var core
    @Bindable var composer: ComposerModel
    var body: some View {
        @Bindable var preferences = core.preferences
        Menu {
            Toggle(L("Buscar en la web"), isOn: $preferences.webSearch)
            Toggle(L("Usar herramientas"), isOn: $preferences.useTools)
            Divider()
            Toggle(L("Trabajar en equipo (misión)"), isOn: $composer.mission)
        } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 14)).foregroundStyle(composer.mission ? Theme.accent : Theme.inkSoft).frame(width: 28, height: 28).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(L("Herramientas")).accessibilityLabel(L("Herramientas"))
        if composer.mission { Chip(L("Misión"), symbol: "person.2").transition(.opacity) }
    }
}

/// "Equilibrado · Alto": opens the picker.
private struct ModelButton: View {
    @Environment(AppCore.self) private var core
    @Bindable var composer: ComposerModel
    @State private var hovering = false
    var body: some View {
        let name = core.models.name(composer.currentRoute), effort = composer.currentEffort?.name
        Button { composer.pickerOpen.toggle() } label: {
            HStack(spacing: Theme.Space.xs) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if let effort { Text("· " + effort).foregroundStyle(Theme.inkSoft) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.inkSoft)
            }
            .font(Theme.body).foregroundStyle(Theme.ink).padding(.horizontal, Theme.Space.s).frame(height: 28)
            .background(hovering || composer.pickerOpen ? Theme.hover : .clear, in: .rect(cornerRadius: Theme.Radius.control)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(L("Elegir modelo y esfuerzo")).accessibilityLabel(LF("Modelo: %@", [name, effort].compactMap(\.self).joined(separator: ", ")))
        .popover(isPresented: $composer.pickerOpen, arrowEdge: .top) { ModelPicker(composer: composer).environment(core) }
    }
}

/// Skills after "/" and things of the workspace after "@".
private struct SuggestionList: View {
    var composer: ComposerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(composer.suggestions.enumerated()), id: \.element.id) { index, item in
                Button { composer.accept(item) } label: {
                    HStack(spacing: Theme.Space.s) {
                        Image(systemName: item.symbol).foregroundStyle(Theme.inkSoft).frame(width: 18)
                        Text(item.title).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(item.detail).foregroundStyle(Theme.inkSoft).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(Theme.body).padding(.horizontal, Theme.Space.s).frame(height: 32).row(selected: index == composer.highlighted)
                }
                .buttonStyle(.plain).accessibilityAddTraits(index == composer.highlighted ? .isSelected : [])
            }
        }
        .padding(6).frame(width: 360).floating(radius: 12)
        .accessibilityElement(children: .contain).accessibilityLabel(L("Sugerencias"))
    }
}
