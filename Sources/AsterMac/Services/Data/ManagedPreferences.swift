import AsterKit
import Foundation

/// The settings a company forces with MDM on the domain `com.aster.desktop`.
///
/// Only forced values count: a person can write ordinary defaults for the same domain, and those
/// must never look like company policy. The keys are the property names of `ManagedPolicy`.
public struct ManagedPreferences: Sendable {
    public static let domain = "com.aster.desktop"

    public struct Reading: Sendable, Hashable {
        /// nil when the company forces nothing.
        public var policy: ManagedPolicy?
        /// Keys present with a value Aster cannot use. Show them to the administrator.
        public var invalidKeys: [String]
        public init(policy: ManagedPolicy? = nil, invalidKeys: [String] = []) { self.policy = policy; self.invalidKeys = invalidKeys }
    }

    private let forcedValue: @Sendable (String) -> JSONValue?
    private let changed: Broadcaster<Void>

    public init(domain: String = ManagedPreferences.domain) {
        // Profiles land here for every user and for one user. FSEvents also reports a folder that appears later.
        let watcher = FileWatcher(paths: { ["/Library/Managed Preferences"] }, latency: 2)
        self.init(forcedValue: { Self.systemValue($0, domain: domain) }, changed: Broadcaster { emit in
            let task = Task { for await paths in watcher.changes() where paths.contains(where: { $0.contains(domain) }) { emit(()) } }
            return { task.cancel() }
        })
    }
    init(forcedValue: @escaping @Sendable (String) -> JSONValue?, changed: Broadcaster<Void>) { self.forcedValue = forcedValue; self.changed = changed }

    public func read() -> Reading { Self.reading(forcedValue) }
    /// Fires when an MDM profile is installed, changed or removed. Read again then.
    public func changes() -> AsyncStream<Void> { changed.stream() }

    static let keys = ["organization", "allowedProviders", "allowedModels", "blockedModels", "allowPersonalKeys", "allowPlans", "localOnly", "allowMacControl",
                       "allowedApps", "blockedApps", "allowedWebHosts", "blockedWebHosts", "allowMCPServers", "allowedMCPServers", "allowLumi", "maximumAutonomy",
                       "alwaysAskForWrites", "redactPersonalData", "monthlyBudgetUSD", "retentionDays", "allowRemote", "hubURL"]

    /// Reads each key on its own, so one mistake in a profile does not cancel the rest of the policy.
    static func reading(_ value: (String) -> JSONValue?) -> Reading {
        var accepted: [String: JSONValue] = [:], invalid: [String] = []
        for key in keys {
            guard let found = value(key) else { continue }
            if (try? JSONValue.object([key: found]).decode(ManagedPolicy.self)) != nil { accepted[key] = found } else { invalid.append(key) }
        }
        guard !accepted.isEmpty else { return Reading(invalidKeys: invalid) }
        return Reading(policy: try? JSONValue.object(accepted).decode(ManagedPolicy.self), invalidKeys: invalid)
    }
    private static func systemValue(_ key: String, domain: String) -> JSONValue? {
        let name = key as CFString, application = domain as CFString
        CFPreferencesAppSynchronize(application)
        guard CFPreferencesAppValueIsForced(name, application), let value = CFPreferencesCopyAppValue(name, application) else { return nil }
        return json(value)
    }
    /// A property list value as JSON. Dates and data have no place in the policy.
    static func json(_ value: Any) -> JSONValue {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): .bool(number.boolValue)
        case let number as NSNumber: CFNumberIsFloatType(number as CFNumber) ? .double(number.doubleValue) : .int(number.intValue)
        case let text as String: .string(text)
        case let list as [Any]: .array(list.map(json))
        case let table as [String: Any]: .object(table.mapValues(json))
        default: .null
        }
    }
}
