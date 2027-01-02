import AsterKit
import AsterMac
import Foundation
import Observation

/// A file or picture ready to send.
nonisolated struct Attachment: Identifiable, Hashable, Sendable {
    var id = UUID()
    var blob: Blob
    var isImage: Bool { blob.mimeType.hasPrefix("image/") }
    static let limit = 25 << 20

    /// Reads a file away from the main thread.
    @concurrent static func read(_ url: URL) async throws -> Attachment {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        guard values.isDirectory != true else { throw AsterError(.invalidInput, LF("«%@» es una carpeta. Adjunta sus archivos.", url.lastPathComponent)) }
        guard (values.fileSize ?? 0) <= limit else { throw AsterError(.invalidInput, LF("«%@» supera los 25 MB. Adjunta una versión más pequeña.", url.lastPathComponent)) }
        return try Attachment(ready: Blob(name: url.lastPathComponent, mimeType: MimeType.of(url), data: try Data(contentsOf: url, options: .mappedIfSafe)))
    }
    /// The same for a picture that was pasted.
    @concurrent static func read(_ blob: Blob) async throws -> Attachment { try Attachment(ready: blob) }

    init(blob: Blob) { self.blob = blob }
    /// Pictures leave here in a format and size that models accept.
    private init(ready blob: Blob) throws { self.blob = blob.mimeType.hasPrefix("image/") ? try MacDocuments.picture(blob) : blob }
}

/// Something of the workspace named with "@" in a message.
nonisolated struct Mention: Hashable, Sendable {
    enum Kind: String, Sendable { case project, conversation, file }
    var kind: Kind
    var id: String
    var title: String
}

/// What the person has written but not sent.
nonisolated struct ComposerDraft: Hashable, Sendable {
    var text = ""
    var attachments: [Attachment] = []
    var mentions: [Mention] = []
    /// Set while correcting a sent message: sending replaces it and what came after.
    var editing: UUID?
    /// For the model only: the card or the screen this message answers.
    var context = ""
    var isEmpty: Bool { attachments.isEmpty && text.allSatisfy(\.isWhitespace) }
}

/// The word being typed after "/" or "@".
nonisolated struct ComposerToken: Hashable, Sendable {
    enum Kind: Sendable { case skill, mention }
    var kind: Kind
    var query: String
    /// In UTF-16 units, sign included.
    var range: Range<Int>

    /// "/" counts only at the start of the message; "@" after a space or at the start of a line.
    static func at(_ caret: Int, in text: String) -> ComposerToken? {
        let units = Array(text.utf16)
        guard caret <= units.count, caret > 0 else { return nil }
        var start = caret
        while start > 0 {
            let unit = units[start - 1]
            if unit == 0x20 || unit == 0x0A || unit == 0x09 { return nil }
            start -= 1
            guard caret - start <= 40 else { return nil }
            let kind: Kind
            if unit == 0x2F, start == 0 { kind = .skill }
            else if unit == 0x40, start == 0 || [0x20, 0x0A, 0x09, 0x28].contains(units[start - 1]) { kind = .mention }
            else { continue }
            return ComposerToken(kind: kind, query: String(decoding: units[(start + 1)..<caret], as: UTF16.self), range: start..<caret)
        }
        return nil
    }
}

nonisolated struct ComposerSuggestion: Identifiable, Hashable, Sendable {
    enum Value: Hashable, Sendable { case skill(SkillInfo), request(ReadyRequest), mention(Mention) }
    var id: String
    var title: String
    var detail: String
    var symbol: String
    var value: Value
}

@Observable final class ComposerModel {
    var draft = ComposerDraft()
    /// nil follows the preference.
    var route: ModelRoute?
    var effort: Effort?
    var mission = false
    /// Where the caret is, in UTF-16 units; the editor keeps it up to date.
    var caret = 0 { didSet { if caret != oldValue { refreshSuggestions() } } }
    private(set) var token: ComposerToken?
    private(set) var suggestions: [ComposerSuggestion] = []
    var highlighted = 0
    /// Set when the text changes from code, so the editor moves the caret there.
    private(set) var caretRequest: Int?
    private(set) var reading = 0
    var problem: String?
    private(set) var dictating = false
    var pickerOpen = false

    @ObservationIgnored private let core: AppCore
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var dictation: Task<Void, Never>?
    @ObservationIgnored private var dismissed: Range<Int>?
    @ObservationIgnored private var requests: [ReadyRequest] = []
    init(core: AppCore) { self.core = core }

    var currentRoute: ModelRoute { route ?? core.preferences.route }
    var currentEffort: Effort? { effort ?? core.preferences.effort }
    var canSend: Bool { !draft.isEmpty && reading == 0 }
    var canDictate: Bool { core.services.dictation != nil }

    func take() -> ComposerDraft {
        let taken = draft
        draft = ComposerDraft(); caretRequest = 0; close(); dismissed = nil; problem = nil
        return taken
    }
    func edited(_ text: String, caret: Int) {
        draft.text = text
        draft.mentions.removeAll { !text.contains("@" + $0.title) }
        if text.isEmpty { dismissed = nil }
        self.caret = caret
        refreshSuggestions()
    }
    /// Writes for the person, with the caret at the end.
    func replaceText(_ text: String) { caretRequest = text.utf16.count; edited(text, caret: text.utf16.count) }
    func caretMoved() { caretRequest = nil }

    // MARK: Attachments

    func attach(_ urls: [URL]) { read(urls) { try await Attachment.read($0) } }
    func attach(_ picture: Blob) { read([picture]) { try await Attachment.read($0) } }
    private func read<Source: Sendable>(_ sources: [Source], _ body: @escaping @Sendable (Source) async throws -> Attachment) {
        problem = nil
        reading += 1
        Task {
            defer { reading -= 1 }
            for source in sources {
                do { add(try await body(source)) } catch { problem = error.localizedDescription }
            }
        }
    }
    private func add(_ attachment: Attachment) {
        if !draft.attachments.contains(where: { $0.blob == attachment.blob }) { draft.attachments.append(attachment) }
    }
    func remove(_ attachment: Attachment) { draft.attachments.removeAll { $0.id == attachment.id } }

    // MARK: "/" and "@"

    private func refreshSuggestions() {
        let found = ComposerToken.at(caret, in: draft.text)
        guard found != token else { return }
        token = found
        guard let found, found.range.lowerBound != dismissed?.lowerBound else { lookup?.cancel(); suggestions = []; return }
        highlighted = 0
        if found.kind == .skill, found.query.isEmpty { askConnectors() }
        look(for: found)
    }
    /// They may take a while to answer, so Aster's own skills do not wait for them.
    private func askConnectors() {
        Task {
            let found = await core.services.skills.requests()
            guard found != requests else { return }
            requests = found
            if let token, token.kind == .skill, token.range.lowerBound != dismissed?.lowerBound { look(for: token) }
        }
    }
    private func look(for found: ComposerToken) {
        lookup?.cancel()
        lookup = Task {
            let options = await options(for: found.kind)
            guard !Task.isCancelled else { return }
            suggestions = Array(Fuzzy.rank(options, query: found.query) { $0.title + " " + $0.detail }.prefix(7))
        }
    }
    private func options(for kind: ComposerToken.Kind) async -> [ComposerSuggestion] {
        switch kind {
        case .skill:
            let skills = await core.services.skills.skills().map { ComposerSuggestion(id: $0.id, title: $0.id, detail: $0.title, symbol: "text.badge.star", value: .skill($0)) }
            return skills + requests.map { ComposerSuggestion(id: $0.connector.uuidString + $0.name, title: $0.title, detail: $0.summary, symbol: "puzzlepiece.extension", value: .request($0)) }
        case .mention:
            let projects = core.library.projects
            var files: [FileEntry] = []
            if let project = core.currentChat?.conversation.project { files = await core.services.files.files(project: project) }
            var found = projects.map { mention(.project, $0.id.uuidString, $0.name, L("Proyecto"), "folder") }
            found += files.map { mention(.file, $0.url.path, $0.name, L("Archivo"), "doc") }
            found += core.library.visible.filter { !$0.title.isEmpty }.map { mention(.conversation, $0.id.uuidString, $0.title, L("Conversación"), "bubble.left") }
            return found
        }
    }
    private func mention(_ kind: Mention.Kind, _ id: String, _ title: String, _ detail: String, _ symbol: String) -> ComposerSuggestion {
        ComposerSuggestion(id: kind.rawValue + id, title: title, detail: detail, symbol: symbol, value: .mention(Mention(kind: kind, id: id, title: title)))
    }
    func moveHighlight(_ offset: Int) { if !suggestions.isEmpty { highlighted = (highlighted + offset + suggestions.count) % suggestions.count } }
    func acceptHighlighted() { if suggestions.indices.contains(highlighted) { accept(suggestions[highlighted]) } }
    func accept(_ suggestion: ComposerSuggestion) {
        guard let token else { return }
        let inserted: String
        switch suggestion.value {
        case .skill(let skill): inserted = "/" + skill.id + " "
        case .request(let request): return fill(in: request)
        case .mention(let mention): inserted = "@" + mention.title + " "; draft.mentions.append(mention)
        }
        var units = Array(draft.text.utf16)
        units.replaceSubrange(token.range.clamped(to: 0..<units.count), with: Array(inserted.utf16))
        draft.text = String(decoding: units, as: UTF16.self)
        caret = token.range.lowerBound + inserted.utf16.count
        caretRequest = caret
        close()
    }
    private func fill(in request: ReadyRequest) {
        let command = token.map { String(decoding: Array(draft.text.utf16)[$0.range.clamped(to: 0..<draft.text.utf16.count)], as: UTF16.self) } ?? ""
        dismissSuggestions()
        problem = nil; reading += 1
        Task {
            defer { reading -= 1 }
            do {
                let text = try await core.services.skills.text(of: request)
                // What the person has written meanwhile stays.
                let rest = (draft.text.hasPrefix(command) ? String(draft.text.dropFirst(command.count)) : draft.text).trimmingCharacters(in: .whitespacesAndNewlines)
                replaceText(rest.isEmpty ? text : text + "\n\n" + rest)
            } catch { problem = error.localizedDescription }
        }
    }
    func dismissSuggestions() { dismissed = token?.range; close() }
    private func close() { lookup?.cancel(); token = nil; suggestions = []; highlighted = 0 }

    // MARK: Dictation

    func toggleDictation() {
        guard let service = core.services.dictation else { return }
        if dictating { Task { await service.stop() }; return }
        dictating = true; problem = nil
        let before = draft.text.isEmpty || draft.text.hasSuffix(" ") ? draft.text : draft.text + " "
        dictation = Task {
            do { for try await heard in service.listen() { draft.text = before + heard; caretRequest = draft.text.utf16.count } } catch { problem = error.localizedDescription }
            dictating = false
        }
    }
}

nonisolated enum MimeType {
    private static let known = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "heic": "image/heic", "heif": "image/heif", "tiff": "image/tiff", "tif": "image/tiff", "bmp": "image/bmp",
        "pdf": "application/pdf", "txt": "text/plain", "md": "text/markdown", "csv": "text/csv", "html": "text/html", "json": "application/json", "xml": "application/xml",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation", "mp3": "audio/mpeg", "wav": "audio/wav", "m4a": "audio/mp4",
        "swift": "text/x-swift", "py": "text/x-python", "js": "text/javascript", "ts": "text/x-typescript", "yml": "text/yaml", "yaml": "text/yaml", "log": "text/plain"]
    static func of(_ url: URL) -> String { known[url.pathExtension.lowercased()] ?? "application/octet-stream" }
}
