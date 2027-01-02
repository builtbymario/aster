import AsterKit
import Foundation
import Testing
@testable import AsterPolicy

/// Repeatable random numbers, so a failure can be reproduced.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct PolicyMergeTests {
    static let models = ["anthropic/*", "*/claude-*", "openai/gpt-5*", "*mini*", "ollama/*", "anthropic/claude-opus", "*", "o*/*5*", "*a*b*"]
    static let hosts = ["empresa.com", "*.empresa.com", "=empresa.com", "docs.empresa.com", "*.com", "*", "example.org", "a.*", "señal.es"]
    static let apps = ["com.apple.*", "com.apple.mail", "*.mail", "com.microsoft.Word", "com.microsoft.*"]

    static func policy(_ dice: inout Dice) -> ManagedPolicy {
        func maybe<T>(_ make: (inout Dice) -> T) -> T? { Bool.random(using: &dice) ? make(&dice) : nil }
        func some(_ list: [String]) -> (inout Dice) -> [String] { { dice in (0..<Int.random(in: 0...3, using: &dice)).map { _ in list.randomElement(using: &dice) ?? "" } } }
        var p = ManagedPolicy()
        p.organization = maybe { $0.next() % 2 == 0 ? "Acme" : "Zeta" }
        p.hubURL = maybe { $0.next() % 2 == 0 ? "https://a.example" : "https://b.example" }
        p.allowedProviders = maybe(some(["anthropic", "OpenAI", "ollama", "hub"]))
        p.allowedModels = maybe(some(models)); p.blockedModels = maybe(some(models))
        p.allowedApps = maybe(some(apps)); p.blockedApps = maybe(some(apps))
        p.allowedWebHosts = maybe(some(hosts)); p.blockedWebHosts = maybe(some(hosts))
        p.allowedMCPServers = maybe(some(["github", "g*", "*hub", "files"]))
        for flag in [\ManagedPolicy.allowPersonalKeys, \.allowPlans, \.localOnly, \.allowMacControl, \.allowMCPServers, \.allowLumi, \.alwaysAskForWrites, \.redactPersonalData, \.allowRemote] { p[keyPath: flag] = maybe { Bool.random(using: &$0) } }
        p.maximumAutonomy = maybe { Autonomy.allCases.randomElement(using: &$0) ?? .observe }
        p.monthlyBudgetUSD = maybe { [0, 10, 25.5, -3, .infinity].randomElement(using: &$0) ?? 0 }
        p.retentionDays = maybe { [0, -1, 30, 365].randomElement(using: &$0) ?? 0 }
        return p
    }

    @Test func orderAndGroupingNeverMatter() {
        var dice = Dice(1)
        for _ in 0..<400 {
            let a = Self.policy(&dice), b = Self.policy(&dice), c = Self.policy(&dice)
            let ab = ManagedPolicy.merge(a, b)
            #expect(ab == ManagedPolicy.merge(b, a))
            #expect(ManagedPolicy.merge(ab, c) == ManagedPolicy.merge(a, ManagedPolicy.merge(b, c)))
            #expect(ManagedPolicy.merge(ab, ab) == ab)
            #expect(ManagedPolicy.merge(ab, ManagedPolicy()) == ab)
        }
    }

    /// The merged lists allow exactly what every source allows: nothing more, and nothing lost.
    @Test func mergedListsAllowExactlyWhatEverySourceAllows() {
        var dice = Dice(2)
        let hosts = ["empresa.com", "docs.empresa.com", "x.docs.empresa.com", "notempresa.com", "example.org", "a.com", "a.empresa.com", "xn--seal-hqa.es", "www.xn--seal-hqa.es"]
        let models = ["claude-opus", "claude-mini", "gpt-5", "gpt-5-mini", "qwen", "ab", "xaxbx"]
        for _ in 0..<400 {
            let a = Self.policy(&dice), b = Self.policy(&dice)
            let ca = CompiledPolicy(a), cb = CompiledPolicy(b), merged = CompiledPolicy(ManagedPolicy.merge(a, b))
            for host in hosts { #expect(merged.allowsHost(host) == (ca.allowsHost(host) && cb.allowsHost(host)), "\(host) \(a.allowedWebHosts ?? []) \(b.allowedWebHosts ?? [])") }
            for app in ["com.apple.mail", "com.apple.Safari", "org.x.mail", "com.microsoft.word"] { #expect(merged.allowsApp(app) == (ca.allowsApp(app) && cb.allowsApp(app))) }
            for name in ["github", "gitlab", "files", "myhub"] { #expect(merged.allowsMCPServer(name) == (ca.allowsMCPServer(name) && cb.allowsMCPServer(name))) }
            for vendor in ["anthropic", "openai", "ollama"] {
                for model in models {
                    for kind in [ConnectionKind.apiKey, .plan, .local, .hub] {
                        let ref = ModelRef(provider: "mine", model: model)
                        func ok(_ p: CompiledPolicy) -> Bool { p.refusal(model: ref, vendor: vendor, kind: kind) == nil }
                        #expect(ok(merged) == (ok(ca) && ok(cb)))
                    }
                }
            }
        }
    }

    @Test func scalarsTakeTheStrictestAndNonsenseNeverLoosens() {
        var dice = Dice(3)
        for _ in 0..<400 {
            let a = Self.policy(&dice), b = Self.policy(&dice), m = ManagedPolicy.merge(a, b)
            for flag in [\ManagedPolicy.allowPersonalKeys, \.allowPlans, \.allowMacControl, \.allowMCPServers, \.allowLumi, \.allowRemote] { if a[keyPath: flag] == false || b[keyPath: flag] == false { #expect(m[keyPath: flag] == false) } }
            for flag in [\ManagedPolicy.localOnly, \.alwaysAskForWrites, \.redactPersonalData] { if a[keyPath: flag] == true || b[keyPath: flag] == true { #expect(m[keyPath: flag] == true) } }
            for p in [a, b] {
                if let top = p.maximumAutonomy { #expect((m.maximumAutonomy ?? .act) <= top) }
                if let budget = p.monthlyBudgetUSD { #expect((m.monthlyBudgetUSD ?? .infinity) <= max(0, budget)) }
                if let days = p.retentionDays, days > 0 { #expect((m.retentionDays ?? .max) <= days) }
            }
        }
        var zero = ManagedPolicy(); zero.retentionDays = 0
        #expect(ManagedPolicy.merge(zero, ManagedPolicy()).retentionDays == nil, "Zero days would erase everything")
    }

    @Test func globsIntersectExactly() {
        var budget = 10_000
        #expect(Glob.intersection(Glob("anthropic/*"), Glob("*claude*"), budget: &budget).contains(Glob("anthropic/*claude*")))
        #expect(Glob.intersection(Glob("a*"), Glob("b*"), budget: &budget).isEmpty)
        #expect(Glob("a**b") == Glob("a*b"))
        let long = String(repeating: "a", count: 5_000)
        #expect(!Glob("*a*a*a*a*a*b").matches(long), "Many stars against a long name stays quick")
        let wild = Glob(String(repeating: "*a", count: 30))
        #expect(!Glob.intersection([wild], [Glob(String(repeating: "*b", count: 30))]).contains(Glob("*")), "Absurd patterns end, and only get stricter")
    }

    @Test func hostListsReadLikeAnAdministratorWritesThem() {
        func allows(_ pattern: String, _ host: String) -> Bool { var p = ManagedPolicy(); p.allowedWebHosts = [pattern]; return CompiledPolicy(p).allowsHost(host) }
        #expect(allows("empresa.com", "empresa.com") && allows("empresa.com", "a.b.empresa.com") && !allows("empresa.com", "miempresa.com"))
        #expect(!allows("*.empresa.com", "empresa.com") && allows("*.empresa.com", "a.empresa.com"))
        #expect(allows("=empresa.com", "empresa.com") && !allows("=empresa.com", "a.empresa.com"))
        #expect(allows("https://Empresa.com:443/ruta", "empresa.com") && allows(".empresa.com", "a.empresa.com") && allows("señal.es", "xn--seal-hqa.es"))
        #expect(!allows("", "empresa.com"), "An empty allow list allows nothing")
    }

    @Test func modelsAreRefusedForClearReasons() {
        var p = ManagedPolicy()
        p.allowedProviders = ["anthropic", "hub"]; p.allowedModels = ["anthropic/claude-*"]; p.blockedModels = ["*/claude-old"]
        let policy = CompiledPolicy(p)
        #expect(policy.refusal(model: .init(provider: "x", model: "Claude-New"), vendor: "Anthropic", kind: .apiKey) == nil)
        #expect(policy.refusal(model: .init(provider: "anthropic", model: "claude-new"), vendor: "custom", kind: .apiKey) != nil, "Naming a connection like a vendor does not help")
        #expect(policy.refusal(model: .init(provider: "x", model: "claude-old"), vendor: "anthropic", kind: .apiKey) != nil)
        #expect(policy.refusal(model: .init(provider: "hub", model: "anthropic/claude-new"), vendor: "hub", kind: .hub) == nil)
        #expect(policy.refusal(model: .init(provider: "hub", model: "openai/gpt"), vendor: "hub", kind: .hub) != nil)
        var local = ManagedPolicy(); local.localOnly = true
        #expect(CompiledPolicy(local).refusal(model: .init(provider: "x", model: "m"), vendor: "ollama", kind: .local) == nil)
        #expect(CompiledPolicy(local).refusal(model: .init(provider: "x", model: "m"), vendor: "openai", kind: .plan) != nil)
    }
}
