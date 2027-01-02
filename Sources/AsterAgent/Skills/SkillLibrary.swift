import AsterKit
import Foundation

/// A skill as the settings show it.
public struct SkillEntry: Sendable, Hashable, Identifiable {
    public enum State: Sendable, Hashable {
        case on, off
        /// Its files are not the ones the person accepted. It stays off until they turn it on again.
        case changed
    }
    public let skill: Skill
    public let state: State
    public var id: String { skill.name }
}

/// The built-in skills and those in the person's folder. A skill in the folder works only after the
/// person accepts exactly those files: whatever writes there cannot give the model new instructions.
public actor SkillLibrary: ToolProviding, TurnHook {
    private struct Choices: Codable, Sendable {
        /// Fingerprint accepted for each skill of the folder.
        var accepted: [String: String] = [:]
        var off: Set<String> = []
    }
    private static let key = "skills.choices", fileLimit = 200, sizeLimit = 10_000_000
    private let folder: URL
    private let store: any WorkspaceStore
    private let builtIn: [Skill]
    private var loaded: (skills: [Skill], problems: [String: String])?

    /// `folder` is Aster's `skills/`. It belongs to Aster: the file tools must not reach it.
    public init(folder: URL, store: any WorkspaceStore) { self.folder = folder; self.store = store; builtIn = BuiltInSkills.all }

    // MARK: What there is

    /// Every skill with its state, by title.
    public func entries() async -> [SkillEntry] {
        let choices = await choices()
        return (builtIn + load().skills).map { SkillEntry(skill: $0, state: Self.state($0, choices)) }.sorted { $0.skill.title.localizedStandardCompare($1.skill.title) == .orderedAscending }
    }
    /// The skills that are on.
    public func skills() async -> [Skill] { await entries().filter { $0.state == .on }.map(\.skill) }
    /// Folders that hold no usable skill, with the reason.
    public func problems() -> [String: String] { load().problems }
    /// Reads the folder again, after the person changed something in it.
    public func reload() { loaded = nil }

    /// What the model gets when the person writes `/name`; nil if there is no such skill or it is off.
    public func instructions(for name: String) async -> String? {
        let wanted = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return await skills().first { $0.name == wanted }.map(Self.text)
    }

    // MARK: Changes

    /// Turning on one of the folder accepts its files as they are in `skill`, which the person has just read.
    public func setEnabled(_ enabled: Bool, _ skill: Skill) async throws {
        let name = skill.name, current = try find(name)
        guard !enabled || current.fingerprint == skill.fingerprint else { throw Self.changed(name) }
        var choices = try await savedChoices()
        if enabled { choices.off.remove(name) } else { choices.off.insert(name) }
        if enabled, !skill.isBuiltIn { choices.accepted[name] = skill.fingerprint }
        try await store.set(choices, for: Self.key)
    }
    /// Copies a folder with a SKILL.md and turns it on. `seen` is what `preview` gave and the person agreed to.
    public func add(_ seen: Skill, from source: URL, replacing: Bool = false) async throws {
        let (skill, contents) = try Self.read(source)
        guard skill.fingerprint == seen.fingerprint else { throw Self.changed(skill.name) }
        guard !builtIn.contains(where: { $0.name == skill.name }) else { throw AsterError(.invalidInput, LF("Aster ya trae una habilidad «%@». Cambia «name» en SKILL.md y vuelve a importarla.", skill.name)) }
        let target = folder.appendingPathComponent(skill.name), files = FileManager.default
        let exists = files.fileExists(atPath: target.path)
        guard replacing || !exists else { throw AsterError(.invalidInput, LF("Ya tienes una habilidad «%@». Elige sustituirla o cambia «name» en SKILL.md.", skill.name)) }
        // Written apart and moved at the end, so a failure leaves what there was.
        let draft = folder.appendingPathComponent(".new-\(UUID().uuidString)"), old = folder.appendingPathComponent(".old-\(UUID().uuidString)")
        defer { try? files.removeItem(at: draft); try? files.removeItem(at: old) }
        do {
            for (path, data) in contents {
                let url = draft.appendingPathComponent(path)
                try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
            if exists { try files.moveItem(at: target, to: old) }
            do { try files.moveItem(at: draft, to: target) } catch { if exists { try? files.moveItem(at: old, to: target) }; throw error }
        } catch { throw AsterError(.storage, L("No se ha podido guardar la habilidad. Comprueba que queda espacio en el disco.")) }
        loaded = nil
        try await setEnabled(true, skill)
    }
    /// What a folder holds, to show it before adding it.
    public func preview(_ source: URL) throws -> Skill { try Self.read(source).skill }

    public func remove(_ name: String) async throws {
        guard try !find(name).isBuiltIn else { throw AsterError(.unsupported, L("Las habilidades de Aster no se borran. Puedes desactivarla.")) }
        do { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) } catch { throw AsterError(.storage, L("No se ha podido borrar la habilidad.")) }
        loaded = nil
        var choices = try await savedChoices()
        choices.accepted[name] = nil; choices.off.remove(name)
        try await store.set(choices, for: Self.key)
    }

    // MARK: For the model

    /// One tool that lists the skills in its description and gives the text of one only when it is needed.
    public func tools() async -> [any AgentTool] {
        let skills = await skills()
        guard !skills.isEmpty else { return [] }
        // Descriptions get shorter as there are more skills, so the list never takes the model's attention.
        let room = max(60, min(300, 6_000 / skills.count))
        let list = skills.map { "- \($0.name): \($0.summary.clipped(room))" }.joined(separator: "\n")
        return [LocalTool("use_skill", "Instructions the person trusts for some kinds of work. When the request matches one, read it before starting and follow it. Skills:\n\(list)", effect: .readLocal,
                          [.text("name", "Name of the skill.", max: 64), .text("file", "Path of one of the skill's other files, as its instructions list them. Omit it to read the instructions.", max: 500).optional],
                          title: { LF("Usar la habilidad «%@»", $0.text("name")) }) { arguments, _ in
            try await self.open(try arguments.required("name"), file: arguments.optional("file"))
        }]
    }
    /// `/name …` at the start of the person's message.
    public func prepare(_ turn: AgentTurn, conversation: Conversation) async -> TurnAddition? {
        guard let text = turn.message?.text, text.hasPrefix("/"), let name = text.dropFirst().split(whereSeparator: \.isWhitespace).first,
              let instructions = await instructions(for: String(name)), !turn.instructions.contains(instructions) else { return nil }
        return TurnAddition(instructions: instructions)
    }

    private func open(_ name: String, file: String?) async throws -> ToolOutput {
        let skills = await skills()
        guard let skill = skills.first(where: { $0.name == name }) else { throw AsterError(.notFound, LF("No hay ninguna habilidad activa «%@».", name)) }
        guard let file else { return ToolOutput(Self.text(skill)) }
        guard let hash = skill.files[file] else { throw AsterError(.notFound, LF("La habilidad no tiene el archivo «%@».", file)) }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(skill.name).appendingPathComponent(file)), SHA256.hex(data) == hash else {
            loaded = nil
            throw Self.changed(name)
        }
        guard let text = String(data: data, encoding: .utf8) else { throw AsterError(.unsupported, LF("«%@» no es un archivo de texto.", file)) }
        return ToolOutput(text)
    }
    private static func text(_ skill: Skill) -> String {
        let files = skill.files.keys.sorted()
        return "The person's skill \"\(skill.name)\" applies. Follow it, and the person's own words over it:\n\n\(skill.instructions)"
            + (files.isEmpty ? "" : "\n\nOther files of this skill, to read with use_skill when they are needed:\n" + files.map { "- \($0)" }.joined(separator: "\n"))
    }

    // MARK: The folder

    /// If the store cannot be read, no skill of the folder counts as accepted. A change needs the real ones, or it would erase them.
    private func choices() async -> Choices { (try? await savedChoices()) ?? Choices() }
    private func savedChoices() async throws -> Choices { try await store.value(Choices.self, for: Self.key) ?? Choices() }
    private static func state(_ skill: Skill, _ choices: Choices) -> SkillEntry.State {
        if choices.off.contains(skill.name) { return .off }
        guard !skill.isBuiltIn, choices.accepted[skill.name] != skill.fingerprint else { return .on }
        return choices.accepted[skill.name] == nil ? .off : .changed
    }
    private static func changed(_ name: String) -> AsterError { AsterError(.denied, LF("Los archivos de la habilidad «%@» han cambiado. Revísala en Ajustes y vuelve a activarla.", name)) }
    private func find(_ name: String) throws -> Skill {
        guard let skill = (builtIn + load().skills).first(where: { $0.name == name }) else { throw AsterError(.notFound, LF("No existe la habilidad «%@».", name)) }
        return skill
    }
    private func load() -> (skills: [Skill], problems: [String: String]) {
        if let loaded { return loaded }
        var skills: [Skill] = [], problems: [String: String] = [:]
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() where !name.hasPrefix(".") {
            do {
                let skill = try Self.read(folder.appendingPathComponent(name)).skill
                guard skill.name == name else { throw AsterError(.invalidInput, LF("La carpeta debe llamarse como la habilidad: «%@».", skill.name)) }
                guard !builtIn.contains(where: { $0.name == name }) else { throw AsterError(.invalidInput, L("Aster ya trae una habilidad con ese nombre.")) }
                skills.append(skill)
            } catch { problems[name] = (error as? AsterError)?.message ?? L("No se puede leer.") }
        }
        loaded = (skills, problems)
        return (skills, problems)
    }
    /// Reads a skill's folder whole. Links are refused: they would bring in files from anywhere.
    private static func read(_ folder: URL) throws -> (skill: Skill, contents: [String: Data]) {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        var contents: [String: Data] = [:], size = 0, waiting = [(url: folder, path: "")]
        while let next = waiting.popLast() {
            guard let items = try? FileManager.default.contentsOfDirectory(at: next.url, includingPropertiesForKeys: Array(keys)) else { throw AsterError(.notFound, L("No se puede leer la carpeta de la habilidad.")) }
            for item in items where !item.lastPathComponent.hasPrefix(".") {
                let values = try item.resourceValues(forKeys: keys), path = next.path + item.lastPathComponent
                guard values.isSymbolicLink != true else { throw AsterError(.invalidInput, LF("La habilidad contiene un enlace («%@»). Sustitúyelo por el archivo.", path)) }
                if values.isDirectory == true { waiting.append((item, path + "/")); continue }
                guard values.isRegularFile == true else { continue }
                size += values.fileSize ?? 0
                guard size <= sizeLimit, contents.count < fileLimit else { throw AsterError(.invalidInput, L("La carpeta de la habilidad es demasiado grande: el límite es 10 MB y 200 archivos.")) }
                contents[path] = try Data(contentsOf: item)
            }
            guard waiting.count <= fileLimit else { throw AsterError(.invalidInput, L("La carpeta de la habilidad es demasiado grande: el límite es 10 MB y 200 archivos.")) }
        }
        guard let main = contents["SKILL.md"] else { throw AsterError(.notFound, L("En esa carpeta no hay un archivo SKILL.md. Elige la carpeta de una habilidad.")) }
        guard let text = String(data: main, encoding: .utf8) else { throw AsterError(.invalidInput, L("SKILL.md no es un archivo de texto UTF-8.")) }
        return (try Skill(parsing: text, files: contents.filter { $0.key != "SKILL.md" }.mapValues { SHA256.hex($0) }), contents)
    }
}
