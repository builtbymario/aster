import AsterKit
import Foundation

// Company policy can arrive from several places. Merging keeps the strictest value of each field,
// so the order never matters and no source can loosen another.

extension ManagedPolicy {
    /// Commutative, associative and idempotent. Lists come back in one canonical form.
    public static func merge(_ a: ManagedPolicy, _ b: ManagedPolicy) -> ManagedPolicy {
        var out = ManagedPolicy()
        out.organization = first(a.organization, b.organization)
        out.hubURL = first(a.hubURL, b.hubURL)
        out.allowedProviders = names(allowed: a.allowedProviders, b.allowedProviders)
        out.allowedModels = names(allowed: a.allowedModels, b.allowedModels)
        out.blockedModels = names(blocked: a.blockedModels, b.blockedModels)
        out.allowPersonalKeys = both(a.allowPersonalKeys, b.allowPersonalKeys)
        out.allowPlans = both(a.allowPlans, b.allowPlans)
        out.localOnly = either(a.localOnly, b.localOnly)
        out.allowMacControl = both(a.allowMacControl, b.allowMacControl)
        out.allowedApps = names(allowed: a.allowedApps, b.allowedApps)
        out.blockedApps = names(blocked: a.blockedApps, b.blockedApps)
        out.allowedWebHosts = hosts(allowed: a.allowedWebHosts, b.allowedWebHosts)
        out.blockedWebHosts = hosts(blocked: a.blockedWebHosts, b.blockedWebHosts)
        out.allowMCPServers = both(a.allowMCPServers, b.allowMCPServers)
        out.allowedMCPServers = names(allowed: a.allowedMCPServers, b.allowedMCPServers)
        out.allowLumi = both(a.allowLumi, b.allowLumi)
        out.maximumAutonomy = least(a.maximumAutonomy, b.maximumAutonomy)
        out.alwaysAskForWrites = either(a.alwaysAskForWrites, b.alwaysAskForWrites)
        out.redactPersonalData = either(a.redactPersonalData, b.redactPersonalData)
        out.monthlyBudgetUSD = least(budget(a.monthlyBudgetUSD), budget(b.monthlyBudgetUSD))
        out.retentionDays = least(days(a.retentionDays), days(b.retentionDays))
        out.allowRemote = both(a.allowRemote, b.allowRemote)
        return out
    }
    public static func merge(_ policies: [ManagedPolicy]) -> ManagedPolicy { policies.reduce(ManagedPolicy(), merge) }

    /// Used while a company's policy is expected but none has been verified yet.
    public static var careful: ManagedPolicy {
        var policy = ManagedPolicy()
        policy.alwaysAskForWrites = true
        policy.redactPersonalData = true
        policy.maximumAutonomy = .prepare
        return policy
    }

    private static func first(_ a: String?, _ b: String?) -> String? { [a, b].compactMap { $0 }.filter { !$0.isEmpty }.min() }
    private static func both(_ a: Bool?, _ b: Bool?) -> Bool? { a == false || b == false ? false : a ?? b }
    private static func either(_ a: Bool?, _ b: Bool?) -> Bool? { a == true || b == true ? true : a ?? b }
    private static func least<T: Comparable>(_ a: T?, _ b: T?) -> T? { if let a, let b { return min(a, b) }; return a ?? b }
    /// A budget that makes no sense spends nothing; an infinite one is no limit.
    private static func budget(_ value: Double?) -> Double? { value.flatMap { $0 == .infinity ? nil : $0 >= 0 ? $0 : 0 } }
    /// Zero or negative days would erase everything at once, which nobody means: no limit instead.
    private static func days(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

    private static func names(allowed a: [String]?, _ b: [String]?) -> [String]? {
        guard let a, let b else { return (a ?? b).map { globs($0).map(\.text) } }
        return Glob.intersection(globs(a), globs(b)).map(\.text)
    }
    private static func names(blocked a: [String]?, _ b: [String]?) -> [String]? {
        a == nil && b == nil ? nil : globs((a ?? []) + (b ?? [])).map(\.text)
    }
    private static func hosts(allowed a: [String]?, _ b: [String]?) -> [String]? {
        guard let a, let b else { return (a ?? b).map { HostPattern.texts(HostPattern.globs($0)) } }
        return HostPattern.texts(Glob.intersection(HostPattern.globs(a), HostPattern.globs(b)))
    }
    private static func hosts(blocked a: [String]?, _ b: [String]?) -> [String]? {
        a == nil && b == nil ? nil : HostPattern.texts(HostPattern.globs((a ?? []) + (b ?? [])))
    }
    static func globs(_ names: [String]) -> [Glob] {
        Glob.minimal(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }.map(Glob.init))
    }
}

/// A policy with its patterns ready to match, so asking costs nothing per action.
public struct CompiledPolicy: Sendable {
    public let policy: ManagedPolicy
    let allowedProviders, allowedModels, allowedApps, allowedMCPServers, allowedHosts: [Glob]?
    let blockedModels, blockedApps, blockedHosts: [Glob]

    public init(_ policy: ManagedPolicy) {
        self.policy = policy
        allowedProviders = policy.allowedProviders.map(ManagedPolicy.globs)
        allowedModels = policy.allowedModels.map(ManagedPolicy.globs)
        allowedApps = policy.allowedApps.map(ManagedPolicy.globs)
        allowedMCPServers = policy.allowedMCPServers.map(ManagedPolicy.globs)
        allowedHosts = policy.allowedWebHosts.map { HostPattern.globs($0) }
        blockedModels = ManagedPolicy.globs(policy.blockedModels ?? [])
        blockedApps = ManagedPolicy.globs(policy.blockedApps ?? [])
        blockedHosts = HostPattern.globs(policy.blockedWebHosts ?? [])
    }

    public func allowsApp(_ bundleID: String) -> Bool {
        if allowedApps == nil && blockedApps.isEmpty { return true }
        let id = bundleID.lowercased()
        return !blockedApps.matches(id) && allowedApps?.matches(id) ?? true
    }
    /// `host` in lowercase ASCII, as `WebAddress` gives it.
    public func allowsHost(_ host: String) -> Bool { !blockedHosts.matches(host) && allowedHosts?.matches(host) ?? true }
    public func allowsMCPServer(_ name: String) -> Bool { policy.allowMCPServers != false && allowedMCPServers?.matches(name.lowercased()) ?? true }

    /// Why this model cannot be used, or nil.
    public func refusal(model: ModelRef, vendor: String, kind: ConnectionKind) -> String? {
        let vendor = vendor.lowercased(), name = model.model.lowercased()
        // The Hub is one provider here; which vendors it offers is decided there.
        let provider = kind == .hub ? "hub" : vendor
        if let allowedProviders, !allowedProviders.matches(provider) {
            return LF("Tu organización no permite usar %@. Elige otra conexión.", provider)
        }
        if policy.localOnly == true, kind == .apiKey || kind == .plan { return L("Tu organización solo permite modelos en este Mac o en su Hub.") }
        if policy.allowPersonalKeys == false, kind == .apiKey { return L("Tu organización no permite claves personales. Usa la conexión de la empresa.") }
        if policy.allowPlans == false, kind == .plan { return L("Tu organización no permite usar planes personales. Usa la conexión de la empresa.") }
        // The person names their connections, so an allow list trusts only the vendor. Through the
        // Hub the model's own id already starts with the company's connection.
        let trusted = kind == .hub && name.contains("/") ? name : vendor + "/" + name
        if [name, model.provider.lowercased() + "/" + name, vendor + "/" + name].contains(where: blockedModels.matches) {
            return LF("Tu organización ha bloqueado el modelo %@. Elige otro.", model.model)
        }
        if let allowedModels, !allowedModels.matches(trusted) {
            return LF("El modelo %@ no está entre los que permite tu organización. Elige otro.", model.model)
        }
        return nil
    }
}
