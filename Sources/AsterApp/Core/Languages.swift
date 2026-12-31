import AsterKit
import Foundation

/// Loads the translation once, at launch. Spanish is the source and needs no file.
nonisolated enum Languages {
    static let available = [("es", "Español"), ("en", "English")]

    /// `chosen` nil follows the system: Spanish for its speakers, English for everybody else.
    static func resolve(_ chosen: String?, preferred: [String] = Locale.preferredLanguages) -> String {
        if let chosen, available.contains(where: { $0.0 == chosen }) { return chosen }
        for language in preferred {
            let code = String(language.prefix(2))
            if available.contains(where: { $0.0 == code }) { return code }
        }
        return preferred.isEmpty ? "es" : "en"
    }
    static func apply(_ chosen: String?) {
        let language = resolve(chosen)
        Localization.use(language: language, table: language == "es" ? [:] : table(language))
    }
    static func table(_ language: String) -> [String: String] {
        guard let url = ResourceLocator.url(language + ".json", in: "AsterApp"), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}
