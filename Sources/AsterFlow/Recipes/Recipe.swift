import AsterKit
import Foundation

/// How to find a control again on another day: from the most stable trait to the least.
public struct Anchor: Sendable, Codable, Hashable {
    public var role: UIRole
    /// The developer's identifier, which survives translations and redesigns.
    public var identifier: String
    public var name: String
    /// The named section around it, for controls with the same name.
    public var section: String
    public init(role: UIRole, identifier: String = "", name: String, section: String = "") { self.role = role; self.identifier = identifier; self.name = name; self.section = section }
}

/// One step of a recipe. Texts may contain slots, "{1}", filled from the command.
public struct RecipeStep: Sendable, Codable, Hashable {
    public var step: FlowStep
    /// The app it was done in.
    public var app: String
    public var anchor: Anchor?
}

/// A task Estela learned: what was asked, with its variable parts, and the steps that did it.
public struct Recipe: Sendable, Codable, Hashable, Identifiable {
    public enum State: String, Sendable, Codable {
        /// Seen working once. It has to work twice the same way before it is used.
        case learning
        case active
        /// Failed too often. Kept so the person can see why it stopped.
        case retired
    }
    public var id: UUID
    /// "manda la nota {1} a {2}", folded.
    public var pattern: String
    public var title: String
    public var steps: [RecipeStep]
    public var state: State
    /// The person saved it on purpose, constants included.
    public var saved: Bool
    public var successes: Int
    /// In a row; three retire the recipe.
    public var failures: Int
    public var created: Date
    public var updated: Date
    public init(id: UUID = UUID(), pattern: String, title: String, steps: [RecipeStep], state: State = .learning, saved: Bool = false, successes: Int = 1, failures: Int = 0, created: Date = Date(), updated: Date = Date()) {
        self.id = id; self.pattern = pattern; self.title = title; self.steps = steps; self.state = state; self.saved = saved
        self.successes = successes; self.failures = failures; self.created = created; self.updated = updated
    }
}

public protocol RecipeStore: Sendable {
    func recipes() async throws -> [Recipe]
    /// Inserts or replaces by id.
    func save(_ recipe: Recipe) async throws
    func delete(_ id: UUID) async throws
}

public actor MemoryRecipeStore: RecipeStore {
    private var all: [UUID: Recipe]
    public init(_ recipes: [Recipe] = []) { all = Dictionary(recipes.map { ($0.id, $0) }, uniquingKeysWith: { $1 }) }
    public func recipes() -> [Recipe] { all.values.sorted { $0.created < $1.created } }
    public func save(_ recipe: Recipe) { all[recipe.id] = recipe }
    public func delete(_ id: UUID) { all[id] = nil }
}

/// One readable JSON file per recipe, so a person or a company can review, sign or share them.
public actor FileRecipeStore: RecipeStore {
    private let folder: URL
    private var cache: [UUID: Recipe]?
    public init(folder: URL) { self.folder = folder }

    public func recipes() throws -> [Recipe] { try load().values.sorted { $0.created < $1.created } }
    public func save(_ recipe: Recipe) throws {
        var all = try load()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(recipe).write(to: file(recipe.id), options: .atomic)
        } catch { throw AsterError(.storage, L("No se ha podido guardar la receta. Comprueba el espacio libre en el disco.")) }
        all[recipe.id] = recipe; cache = all
    }
    public func delete(_ id: UUID) throws {
        var all = try load()
        guard all.removeValue(forKey: id) != nil else { return }
        try FileManager.default.removeItem(at: file(id)); cache = all
    }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }
    private func load() throws -> [UUID: Recipe] {
        if let cache { return cache }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var all: [UUID: Recipe] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "json" {
            // A damaged or foreign file is skipped: one bad recipe must not hide the others.
            if let data = try? Data(contentsOf: url), let recipe = try? decoder.decode(Recipe.self, from: data) { all[recipe.id] = recipe }
        }
        cache = all
        return all
    }
}
