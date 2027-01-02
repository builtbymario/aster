import AsterKit
import Foundation

/// Reads the settings a company forces with MDM on the domain `com.aster.desktop`.
///
/// Pass only forced values (`CFPreferencesAppValueIsForced`): anything else was written by the
/// person or another program. Keys are the names of `ManagedPolicy`, in any letter case.
public enum MDMPolicy {
    public static let domain = "com.aster.desktop"

    public struct Reading: Sendable, Hashable {
        public var policy: ManagedPolicy
        /// Keys with a value Aster cannot use, and what was done instead. For the administrator.
        public var problems: [String: String]
    }

    public static func read(from values: [String: Any]) -> ManagedPolicy { parse(values).policy }

    /// Accepts what consoles really send: "true", 1, "a, b". A limit that cannot be understood
    /// applies its strictest value, so a typo never opens a door.
    public static func parse(_ values: [String: Any]) -> Reading {
        var reader = Reader(values: Dictionary(values.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a }))
        var policy = ManagedPolicy()
        policy.organization = reader.text("organization")
        policy.hubURL = reader.address("hubURL")
        policy.allowedProviders = reader.list("allowedProviders", orElse: [])
        policy.allowedModels = reader.list("allowedModels", orElse: [])
        policy.blockedModels = reader.list("blockedModels", orElse: ["*"])
        policy.allowPersonalKeys = reader.flag("allowPersonalKeys", orElse: false)
        policy.allowPlans = reader.flag("allowPlans", orElse: false)
        policy.localOnly = reader.flag("localOnly", orElse: true)
        policy.allowMacControl = reader.flag("allowMacControl", orElse: false)
        policy.allowedApps = reader.list("allowedApps", orElse: [])
        policy.blockedApps = reader.list("blockedApps", orElse: ["*"])
        policy.allowedWebHosts = reader.list("allowedWebHosts", orElse: [])
        policy.blockedWebHosts = reader.list("blockedWebHosts", orElse: ["*"])
        policy.allowMCPServers = reader.flag("allowMCPServers", orElse: false)
        policy.allowedMCPServers = reader.list("allowedMCPServers", orElse: [])
        policy.allowLumi = reader.flag("allowLumi", orElse: false)
        policy.maximumAutonomy = reader.autonomy("maximumAutonomy")
        policy.alwaysAskForWrites = reader.flag("alwaysAskForWrites", orElse: true)
        policy.redactPersonalData = reader.flag("redactPersonalData", orElse: true)
        policy.monthlyBudgetUSD = reader.budget("monthlyBudgetUSD")
        policy.retentionDays = reader.days("retentionDays")
        policy.allowRemote = reader.flag("allowRemote", orElse: false)
        return Reading(policy: policy, problems: reader.problems)
    }

    private struct Reader {
        let values: [String: Any]
        var problems: [String: String] = [:]
        private func value(_ key: String) -> Any? { values[key.lowercased()] }
        private mutating func strictest<T>(_ key: String, _ value: T) -> T { problems[key] = L("No se entiende el valor. Se aplica lo más estricto."); return value }

        mutating func text(_ key: String) -> String? {
            guard let found = value(key) else { return nil }
            let text = (found as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty { problems[key] = L("Debe ser un texto. Se ignora.") }
            return text.isEmpty ? nil : text
        }
        mutating func address(_ key: String) -> String? {
            guard let text = text(key) else { return nil }
            if HubAddress.url(text) != nil { return text }
            problems[key] = L("Debe ser una dirección https. Se ignora.")
            return nil
        }
        mutating func flag(_ key: String, orElse strict: Bool) -> Bool? {
            guard let found = value(key) else { return nil }
            if let flag = found as? Bool { return flag }
            let text = (found as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? (found as? NSNumber)?.stringValue ?? ""
            if ["true", "yes", "1", "sí", "si", "on"].contains(text) { return true }
            if ["false", "no", "0", "off"].contains(text) { return false }
            return strictest(key, strict)
        }
        mutating func list(_ key: String, orElse strict: [String]) -> [String]? {
            guard let found = value(key) else { return nil }
            if let text = found as? String { return Self.clean(text.split(whereSeparator: { ",;\n".contains($0) }).map(String.init)) }
            guard let items = found as? [Any], items.allSatisfy({ $0 is String }) else { return strictest(key, strict) }
            return Self.clean(items.compactMap { $0 as? String })
        }
        private static func clean(_ items: [String]) -> [String] { items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        mutating func autonomy(_ key: String) -> Autonomy? {
            guard let found = value(key) else { return nil }
            return (found as? String).flatMap { Autonomy(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) } ?? strictest(key, .observe)
        }
        private func number(_ found: Any) -> Double? {
            (found as? NSNumber)?.doubleValue ?? (found as? Double) ?? (found as? Int).map(Double.init) ?? (found as? String).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")) }
        }
        mutating func budget(_ key: String) -> Double? {
            guard let found = value(key) else { return nil }
            guard let amount = number(found), amount.isFinite, amount >= 0 else { return strictest(key, 0) }
            return amount
        }
        /// Days before old conversations are erased. A mistake here would destroy data, so it is ignored instead.
        mutating func days(_ key: String) -> Int? {
            guard let found = value(key) else { return nil }
            guard let days = number(found), days >= 1, days <= 36_500 else { problems[key] = L("Debe ser un número de días mayor que cero. Se ignora y no se borra nada."); return nil }
            return Int(days)
        }
    }
}
