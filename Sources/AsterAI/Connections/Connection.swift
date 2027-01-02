import AsterKit
import Foundation

/// A provider the person has connected. Holds no secrets: the key lives in the `SecretStore`.
public struct Connection: Sendable, Codable, Hashable, Identifiable {
    /// Goes into `ModelRef.provider`: "anthropic", "openai-2".
    public var id: String
    /// `ProviderPreset.id`, and the vendor for the company's policy.
    public var preset: String
    public var name: String
    public var kind: ConnectionKind
    /// Replaces the preset's address.
    public var baseURL: String?
    /// Extra headers. Values that look like credentials are kept in the `SecretStore` and are empty here.
    public var headers: [String: String]
    /// Values for the preset's fields (account, region…).
    public var fields: [String: String]
    /// Model names the person added by hand.
    public var models: [String]
    public var enabled: Bool
    public var created: Date
    /// Where the key is kept when something else manages it (the Hub's token).
    public var secretAccount: String?
    public init(id: String, preset: String, name: String, kind: ConnectionKind, baseURL: String? = nil, headers: [String: String] = [:], fields: [String: String] = [:],
                models: [String] = [], enabled: Bool = true, created: Date = Date(), secretAccount: String? = nil) {
        self.id = id; self.preset = preset; self.name = name; self.kind = kind; self.baseURL = baseURL; self.headers = headers; self.fields = fields
        self.models = models; self.enabled = enabled; self.created = created; self.secretAccount = secretAccount
    }
    public init(preset: ProviderPreset, id: String? = nil) {
        self.init(id: id ?? preset.id, preset: preset.id, name: preset.name, kind: preset.kind)
    }
    public var keyAccount: String { secretAccount ?? "connection." + id }
    var headersAccount: String { "connection." + id + ".headers" }
}
