import AsterKit
import Foundation
import Observation

/// One line of the palette or of the search screen.
struct FoundItem: Identifiable {
    enum Section: Int, CaseIterable {
        case actions, projects, conversations, messages, tasks, memories
        var title: String {
            switch self {
            case .actions: L("Acciones"); case .projects: L("Proyectos"); case .conversations: L("Conversaciones")
            case .messages: L("Mensajes"); case .tasks: L("Tareas"); case .memories: L("Recuerdos")
            }
        }
    }
    var id: String
    var section: Section
    var title: String
    var detail = ""
    var symbol: String
    /// What it is compared with besides its title.
    var keywords = ""
    var run: (AppCore) -> Void
}

/// Looks in what is already in memory at once, and in the whole workspace a moment later.
@Observable final class Finder {
    var query = "" { didSet { if query != oldValue { search() } } }
    /// Matches in the store for the current query.
    private(set) var hits: [SearchHit] = []
    private(set) var searching = false
    @ObservationIgnored private let core: AppCore
    @ObservationIgnored private var task: Task<Void, Never>?
    init(core: AppCore) { self.core = core }

    private var hasQuery: Bool { !query.allSatisfy(\.isWhitespace) }

    private func search() {
        task?.cancel()
        guard hasQuery else { hits = []; searching = false; return }
        searching = true
        task = Task {
            // Waits for a pause in the typing, so each letter does not cost a search.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = (try? await core.services.store.search(query, limit: 60)) ?? []
            guard !Task.isCancelled else { return }
            hits = found; searching = false
        }
    }

    /// Everything found, by section and best first. Nothing appears twice.
    func results(actions: [FoundItem], limit: Int) -> [(section: FoundItem.Section, items: [FoundItem])] {
        let library = core.library
        let projects = library.projects.map { project in FoundItem(id: project.id.uuidString, section: .projects, title: project.name, symbol: "folder") { $0.destination = .project(project.id) } }
        let talks = library.visible.filter { !$0.title.isEmpty }.map { talk in
            FoundItem(id: talk.id.uuidString, section: .conversations, title: talk.title, detail: Format.ago(talk.updated), symbol: talk.kind == .mission ? "person.2" : "bubble.left") { $0.destination = .conversation(talk.id) }
        }
        var found = actions
        if hasQuery {
            found = [actions, projects, talks].flatMap { Fuzzy.rank($0, query: query) { $0.title + " " + $0.keywords }.prefix(limit) }
            let known = Set(found.map(\.id))
            var counts: [FoundItem.Section: Int] = [:]
            for item in hits.map(Self.item) where !known.contains(item.id) && counts[item.section, default: 0] < limit { found.append(item); counts[item.section, default: 0] += 1 }
        } else { found += talks.prefix(5) }
        let groups = Dictionary(grouping: found, by: \.section)
        return FoundItem.Section.allCases.compactMap { section in groups[section].map { (section, $0) } }
    }
    private static func item(_ hit: SearchHit) -> FoundItem {
        let title = hit.title.isEmpty ? L("Sin título") : hit.title
        switch hit.kind {
        case .project: return FoundItem(id: hit.id.uuidString, section: .projects, title: title, detail: hit.snippet, symbol: "folder") { $0.destination = .project(hit.id) }
        case .conversation: return FoundItem(id: hit.id.uuidString, section: .conversations, title: title, detail: hit.snippet, symbol: "bubble.left") { $0.destination = .conversation(hit.id) }
        case .message: return FoundItem(id: hit.id.uuidString, section: .messages, title: title, detail: hit.snippet, symbol: "text.bubble") { if let id = hit.conversation { $0.destination = .conversation(id) } }
        case .task: return FoundItem(id: hit.id.uuidString, section: .tasks, title: title, detail: hit.snippet, symbol: "checkmark.circle") { core in
            if let project = core.library.tasks.first(where: { $0.id == hit.id })?.project { core.destination = .project(project) } else { core.destination = .today } }
        case .memory: return FoundItem(id: hit.id.uuidString, section: .memories, title: title, detail: hit.snippet, symbol: "bookmark") { $0.openSettings(.privacy) }
        }
    }
}

/// An extract with the matches marked, from the «» that the store puts around them.
nonisolated enum Excerpt {
    static func pieces(_ text: String) -> [(text: String, match: Bool)] {
        var pieces: [(String, Bool)] = [], current = "", inside = false
        for character in text.replacingOccurrences(of: "\n", with: " ") {
            if character == "«" || character == "»" {
                if !current.isEmpty { pieces.append((current, inside)) }
                current = ""; inside = character == "«"
            } else { current.append(character) }
        }
        if !current.isEmpty { pieces.append((current, inside)) }
        return pieces.map { (text: $0.0, match: $0.1) }
    }
}
