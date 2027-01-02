import AsterKit
import SwiftUI

/// Sidebar, content and, for missions, an inspector.
struct MainWindow: View {
    var appeared: () -> Void = {}
    @Environment(AppCore.self) private var core
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var core = core
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar().navigationSplitViewColumnWidth(min: 200, ideal: Theme.Width.sidebar, max: 320)
        } detail: {
            Detail().frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity).background(Theme.canvas)
        }
        .frame(minWidth: 760, minHeight: 520)
        .onGeometryChange(for: Bool.self) { $0.size.width < Theme.Width.roomy } action: { core.isNarrow = $0 }
        .overlay(alignment: .bottom) { NoticeBar() }
        .overlay { if core.paletteOpen { CommandPalette() } }
        .sheet(isPresented: $core.welcomeOpen, onDismiss: { core.preferences.welcomed = true }) { OnboardingView().environment(core) }
        .sheet(isPresented: $core.shortcutsOpen) { ShortcutsSheet() }
        .alert(LF("¿Unir este Mac a %@?", core.invitation?.host ?? ""), isPresented: Binding { core.invitation != nil } set: { if !$0 { core.invitation = nil } }, presenting: core.invitation) { invitation in
            Button(L("Unir este Mac")) { core.accept(invitation) }
            Button(L("Cancelar"), role: .cancel) {}
        } message: { _ in Text(L("Quien administre esa dirección podrá decidir qué modelos y herramientas usas aquí. Sigue solo si es tu empresa y esperabas esta invitación.")) }
        .animation(still ? nil : Theme.standard, value: core.notice)
        .onChange(of: columns) { _, new in core.sidebarOpen = new != .detailOnly }
        .onChange(of: core.sidebarOpen) { _, open in columns = open ? .all : .detailOnly }
        .onChange(of: undoManager, initial: true) { _, manager in core.undoManager = manager }
        .onAppear { core.showSettings = { openSettings() }; appeared() }
        .tint(Theme.accent)
    }
}

private struct Detail: View {
    @Environment(AppCore.self) private var core
    var body: some View {
        switch core.destination {
        case .today: TodayView()
        case .responsibilities: ResponsibilitiesView()
        case .activity: ActivityView()
        case .search: SearchView()
        case .conversation(let id): ChatScreen(chat: core.chat(id)).id(id)
        case .project(let id): ProjectView(id: id).id(id)
        }
    }
}

/// "Conversación eliminada · Deshacer"
private struct NoticeBar: View {
    @Environment(AppCore.self) private var core
    var body: some View {
        Group {
            if let text = core.notice?.text ?? core.library.failure {
                HStack(spacing: Theme.Space.m) {
                    Text(text).font(Theme.body).foregroundStyle(Theme.ink).lineLimit(2)
                    if let id = core.notice?.undo {
                        Button(L("Deshacer")) { core.undoDeletion(id) }.buttonStyle(.link)
                    } else if core.library.failure != nil {
                        Button(L("Cerrar")) { core.library.failure = nil }.buttonStyle(.link)
                    }
                }
                .padding(.horizontal, Theme.Space.l).frame(minHeight: 40)
                .floating(radius: 12)
                .padding(.bottom, Theme.Space.xl)
                .transition(.opacity.combined(with: .offset(y: 8)))
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .onChange(of: core.notice, initial: true) { _, notice in if let notice { AccessibilityNotification.Announcement(notice.text).post() } }
    }
}
