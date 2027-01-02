import AsterKit
import AsterPolicy
import Foundation

/// A company policy in a file: a configuration profile, a property list or JSON.
struct PolicyFile {
    let reading: MDMPolicy.Reading

    init(_ path: String) throws {
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch { throw AsterError(.notFound, LF("No se puede leer %@.", path)) }
        let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) ?? (try? JSONSerialization.jsonObject(with: data))
        guard let root = root as? [String: Any] else { throw AsterError(.invalidInput, L("El archivo no es un perfil, una lista de propiedades ni JSON. Si el perfil está firmado, usa el original sin firmar.")) }
        guard let values = Self.settings(in: root) else { throw AsterError(.invalidInput, LF("El perfil no tiene ajustes para %@.", MDMPolicy.domain)) }
        reading = MDMPolicy.parse(values)
    }

    /// Profiles carry the settings directly or inside Apple's older "managed preferences" payload.
    private static func settings(in root: [String: Any]) -> [String: Any]? {
        guard let payloads = root["PayloadContent"] as? [[String: Any]] else { return root }
        for payload in payloads {
            if payload["PayloadType"] as? String == MDMPolicy.domain { return payload.filter { !$0.key.hasPrefix("Payload") } }
            let domains = payload["PayloadContent"] as? [String: Any]
            let forced = (domains?[MDMPolicy.domain] as? [String: Any])?["Forced"] as? [[String: Any]]
            if let settings = forced?.first?["mcx_preference_settings"] as? [String: Any] { return settings }
        }
        return nil
    }
}

struct PolicyCommand {
    private let file: PolicyFile
    init(_ arguments: inout Arguments) throws {
        guard arguments.next() == "check", case let path = try arguments.text(), !path.isEmpty else { throw AsterError(.invalidInput, L("Escribe: aster policy check archivo")) }
        file = try PolicyFile(path)
    }

    func run() throws -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        Terminal.line(String(decoding: try encoder.encode(file.reading.policy), as: UTF8.self))
        for (key, problem) in file.reading.problems.sorted(by: { $0.key < $1.key }) { Terminal.note("\(key): \(problem)") }
        return file.reading.problems.isEmpty ? 0 : 1
    }
}
