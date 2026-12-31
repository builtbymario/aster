import AsterKit
import AsterPolicy
import Foundation

/// The settings a company forces with MDM on the domain `com.aster.desktop`.
///
/// Only forced values count: a person can write ordinary defaults for the same domain, and those
/// must never look like company policy. `MDMPolicy` decides what each value means; it gets every
/// forced value untouched, so one it cannot understand applies its strictest meaning.
public struct ManagedPreferences: Sendable {
    public struct Reading: Sendable, Hashable {
        /// nil when the company forces nothing Aster knows.
        public var policy: ManagedPolicy?
        /// Settings with a mistake, and what Aster did about each. Show them to the administrator.
        public var problems: [String: String]
        public init(policy: ManagedPolicy? = nil, problems: [String: String] = [:]) { self.policy = policy; self.problems = problems }
    }

    private let forced: @Sendable () -> [String: Any]
    private let changed: Broadcaster<Void>

    public init(domain: String = MDMPolicy.domain) {
        // Profiles land here for every user and for one user. FSEvents also reports a folder that appears later.
        let watcher = FileWatcher(paths: { ["/Library/Managed Preferences"] }, latency: 2)
        self.init(forced: { Self.systemValues(domain) }, changed: Broadcaster { emit in
            let task = Task { for await paths in watcher.changes() where paths.contains(where: { $0.contains(domain) }) { emit(()) } }
            return { task.cancel() }
        })
    }
    init(forced: @escaping @Sendable () -> [String: Any], changed: Broadcaster<Void>) { self.forced = forced; self.changed = changed }

    public func read() -> Reading { Self.reading(forced()) }
    /// Fires when an MDM profile is installed, changed or removed. Read again then.
    public func changes() -> AsyncStream<Void> { changed.stream() }

    /// The names of `ManagedPolicy`, which a profile may write in any letter case.
    static let keys = ["organization", "allowedProviders", "allowedModels", "blockedModels", "allowPersonalKeys", "allowPlans", "localOnly", "allowMacControl",
                       "allowedApps", "blockedApps", "allowedWebHosts", "blockedWebHosts", "allowMCPServers", "allowedMCPServers", "allowLumi", "maximumAutonomy",
                       "alwaysAskForWrites", "redactPersonalData", "monthlyBudgetUSD", "retentionDays", "allowRemote", "hubURL"]

    static func reading(_ values: [String: Any]) -> Reading {
        let known = Set(keys.map { $0.lowercased() })
        // A misspelled name sets no limit at all, so the administrator has to hear about it.
        let unknown = values.keys.filter { !known.contains($0.lowercased()) && !$0.hasPrefix("Payload") }
        var reading = Reading(problems: Dictionary(uniqueKeysWithValues: unknown.map { ($0, L("Aster no conoce este ajuste. Revisa cómo está escrito.")) }))
        guard values.keys.contains(where: { known.contains($0.lowercased()) }) else { return reading }
        let parsed = MDMPolicy.parse(values)
        reading.policy = parsed.policy
        reading.problems.merge(parsed.problems) { $1 }
        return reading
    }
    private static func systemValues(_ domain: String) -> [String: Any] {
        let application = domain as CFString
        CFPreferencesAppSynchronize(application)
        // macOS does not accept the app's own identifier as the name of a suite.
        let defaults = domain == Bundle.main.bundleIdentifier ? UserDefaults.standard : UserDefaults(suiteName: domain)
        // The exact names are asked for directly too: a limit must not depend on the listing.
        let names = Set(keys).union(defaults?.dictionaryRepresentation().keys.map { $0 } ?? [])
        return names.reduce(into: [:]) { values, name in
            guard CFPreferencesAppValueIsForced(name as CFString, application) else { return }
            values[name] = CFPreferencesCopyAppValue(name as CFString, application)
        }
    }
}
