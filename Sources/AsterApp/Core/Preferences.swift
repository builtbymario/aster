import AsterKit
import Foundation
import Observation

/// What the person chose for this Mac. Small, read before the first frame, so it lives in user defaults.
@Observable final class Preferences {
    nonisolated enum Appearance: String, CaseIterable, Sendable { case system, light, dark }

    /// nil follows the system.
    var language: String? { didSet { defaults.set(language, forKey: "language") } }
    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    var route: ModelRoute { didSet { save(route, "route") } }
    /// nil lets the model decide.
    var effort: Effort? { didSet { defaults.set(effort?.rawValue, forKey: "effort") } }
    var favourites: Set<ModelRef> { didSet { save(favourites, "favourites") } }
    var webSearch: Bool { didSet { defaults.set(webSearch, forKey: "webSearch") } }
    var useTools: Bool { didSet { defaults.set(useTools, forKey: "useTools") } }
    /// Return sends and ⇧Return adds a line; otherwise ⌘Return sends.
    var returnSends: Bool { didSet { defaults.set(returnSends, forKey: "returnSends") } }
    var menuBar: Bool { didSet { defaults.set(menuBar, forKey: "menuBar") } }
    var welcomed: Bool { didSet { defaults.set(welcomed, forKey: "welcomed") } }
    var destination: Destination { didSet { save(destination, "destination") } }

    @ObservationIgnored private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func read<T: Decodable>(_ type: T.Type, _ key: String) -> T? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) } }
        language = defaults.string(forKey: "language")
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .system
        route = read(ModelRoute.self, "route") ?? .automatic(.balanced)
        effort = defaults.string(forKey: "effort").flatMap(Effort.init)
        favourites = read(Set<ModelRef>.self, "favourites") ?? []
        webSearch = defaults.object(forKey: "webSearch") as? Bool ?? true
        useTools = defaults.object(forKey: "useTools") as? Bool ?? true
        returnSends = defaults.object(forKey: "returnSends") as? Bool ?? true
        menuBar = defaults.object(forKey: "menuBar") as? Bool ?? true
        welcomed = defaults.bool(forKey: "welcomed")
        destination = read(Destination.self, "destination") ?? .today
    }
    private func save(_ value: some Encodable, _ key: String) { defaults.set(try? JSONEncoder().encode(value), forKey: key) }
}
