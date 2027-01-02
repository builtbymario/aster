import AsterKit
import Foundation

/// One thing drawn in a conversation. Equal rows are not redrawn.
nonisolated struct TranscriptRow: Identifiable, Hashable, Sendable {
    struct ID: Hashable, Sendable {
        var message: UUID
        var part: Part
        enum Part: Hashable, Sendable { case user, reasoning, answer, tools, media, sources, footer, approval, failure, activity }
    }
    struct File: Identifiable, Hashable, Sendable {
        /// Index of the part inside its message.
        var id: Int
        var name: String
        var mimeType: String
        var bytes: Int
        var isImage: Bool { mimeType.hasPrefix("image/") }
    }
    struct ToolLine: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        /// One line for the person when it ends.
        var summary: String?
        /// What the tool returned, cut for display.
        var output: String = ""
        var status: RunStatus = .running
        var milliseconds: Double?
    }
    struct Footer: Hashable, Sendable {
        var model: ModelRef?
        var date: Date
        /// The last answer always shows its actions; the others, under the pointer.
        var last: Bool
    }
    enum Content: Hashable, Sendable {
        /// `waiting`: sent while Aster was busy and not read yet.
        case user(text: String, files: [File], date: Date, waiting: Bool = false)
        case reasoning(text: String, live: Bool)
        /// While `live`, the text comes from `ChatModel.live` and is empty here.
        case answer(text: String, live: Bool)
        case tools([ToolLine])
        case media([File])
        case sources([Citation])
        case footer(Footer)
        case approval(ApprovalRequest)
        case failure(TurnFailure)
        case activity(String)
    }
    var id: ID
    /// The message that started the exchange: rows of one turn react to the pointer together.
    var turn: UUID
    var content: Content
}

/// What went wrong with a turn and the one thing to do about it.
nonisolated struct TurnFailure: Hashable, Sendable {
    enum Remedy: Hashable, Sendable { case retry, connections, model, usage }
    var message: String
    var remedy: Remedy
    init(message: String, remedy: Remedy) { self.message = message; self.remedy = remedy }
    init(_ error: Error) {
        message = error.localizedDescription
        remedy = switch (error as? AsterError)?.code {
        case .notConfigured, .unauthorized: .connections
        case .quotaExceeded, .modelUnavailable, .contextTooLong, .blockedByPolicy: .model
        case .budgetExceeded: .usage
        default: .retry
        }
    }
}

/// What is known of a tool call only while the app is open: its sentence, its time, its summary.
nonisolated struct ToolTrace: Hashable, Sendable {
    var title: String
    var started: Date?
    var ended: Date?
    var summary: String?
    var progress: String?
}

extension ChatMessage {
    /// Written by the person, not by Aster for the model.
    nonisolated var isFromPerson: Bool { role == .user && !isInternal }
}

/// Several tools in one line: the one running, or the first and how many more.
nonisolated struct ToolGroup {
    var title: String
    var milliseconds: Double?
    var isRunning = false
    var failures = 0
    init(_ lines: [TranscriptRow.ToolLine]) {
        let current = lines.last { $0.status == .running }
        isRunning = current != nil
        failures = lines.count { $0.status == .failed }
        let first = current ?? lines.first
        title = first?.title ?? ""
        let others = lines.count - 1
        if !isRunning, others > 0 { title = others == 1 ? LF("%@ y 1 paso más", title) : LF("%@ y %@ pasos más", title, "\(others)") }
        // Tools of one step run at the same time: the longest is what the person waited.
        if !isRunning { milliseconds = lines.compactMap(\.milliseconds).max() }
    }
}

/// Turns saved messages into rows. Pure, so it is tested without a window.
nonisolated struct TranscriptBuilder {
    var traces: [String: ToolTrace] = [:]
    /// The message being written, if any.
    var live: UUID?
    var liveHasText = false
    var liveHasReasoning = false
    var describe: (ToolCall) -> String

    func rows(_ messages: [ChatMessage], running: Bool, activity: String? = nil, failure: TurnFailure? = nil, queued: [ChatMessage] = []) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(messages.count * 2)
        var results: [String: (ToolResult, Date)] = [:]
        for message in messages where message.role == .tool { for result in message.toolResults { results[result.callID] = (result, message.date) } }

        var turn = messages.first?.id ?? UUID()
        var lines: [TranscriptRow.ToolLine] = [], linesOwner: UUID?
        var sources: [Citation] = [], answered: ChatMessage?

        func flushTools() {
            if let owner = linesOwner, !lines.isEmpty { rows.append(.init(id: .init(message: owner, part: .tools), turn: turn, content: .tools(lines))) }
            lines = []; linesOwner = nil
        }
        func closeTurn(last: Bool) {
            flushTools()
            guard let answered else { return }
            if !sources.isEmpty { rows.append(.init(id: .init(message: answered.id, part: .sources), turn: turn, content: .sources(sources))) }
            if !(last && running) { rows.append(.init(id: .init(message: answered.id, part: .footer), turn: turn, content: .footer(.init(model: answered.model, date: answered.date, last: last)))) }
        }

        for message in messages where !message.isInternal {
            switch message.role {
            case .user:
                closeTurn(last: false)
                turn = message.id; sources = []; answered = nil
                rows.append(.init(id: .init(message: message.id, part: .user), turn: turn, content: .user(text: message.text, files: files(message), date: message.date)))
            case .tool: continue
            case .assistant:
                let isLive = message.id == live
                let reasoning = message.parts.compactMap { if case .reasoning(let text) = $0 { return text }; return nil }.joined(separator: "\n\n")
                if !reasoning.isEmpty || (isLive && liveHasReasoning) {
                    flushTools()
                    rows.append(.init(id: .init(message: message.id, part: .reasoning), turn: turn, content: .reasoning(text: reasoning, live: isLive && !liveHasText)))
                }
                let text = message.text
                if !text.allSatisfy(\.isWhitespace) || (isLive && liveHasText) {
                    flushTools()
                    rows.append(.init(id: .init(message: message.id, part: .answer), turn: turn, content: .answer(text: isLive ? "" : text, live: isLive)))
                    answered = message
                }
                let media = files(message)
                if !media.isEmpty { rows.append(.init(id: .init(message: message.id, part: .media), turn: turn, content: .media(media))); answered = message }
                for call in message.toolCalls {
                    if linesOwner == nil { linesOwner = message.id }
                    lines.append(line(call, result: results[call.id], asked: message.date, running: running))
                }
                for case .citation(let source) in message.parts where !sources.contains(where: { $0.url == source.url }) { sources.append(source) }
            }
        }
        closeTurn(last: true)
        let owner = messages.last?.id ?? turn
        if let activity, running { rows.append(.init(id: .init(message: turn, part: .activity), turn: turn, content: .activity(activity))) }
        if let failure { rows.append(.init(id: .init(message: owner, part: .failure), turn: turn, content: .failure(failure))) }
        for message in queued { rows.append(.init(id: .init(message: message.id, part: .user), turn: message.id, content: .user(text: message.text, files: files(message), date: message.date, waiting: true))) }
        return rows
    }
    private func files(_ message: ChatMessage) -> [TranscriptRow.File] {
        message.parts.enumerated().compactMap { index, part in
            switch part {
            case .image(let blob), .file(let blob): .init(id: index, name: blob.name, mimeType: blob.mimeType, bytes: blob.data.count)
            default: nil
            }
        }
    }
    private func line(_ call: ToolCall, result: (ToolResult, Date)?, asked: Date, running: Bool) -> TranscriptRow.ToolLine {
        let trace = traces[call.id]
        var line = TranscriptRow.ToolLine(id: call.id, title: trace?.title ?? describe(call), summary: trace?.summary ?? trace?.progress)
        if let result {
            line.output = String(result.0.output.prefix(4000))
            line.status = result.0.isError ? .failed : .completed
        } else {
            line.status = trace?.ended != nil ? .completed : running ? .running : .stopped
        }
        if let start = trace?.started, let end = trace?.ended { line.milliseconds = end.timeIntervalSince(start) * 1000 }
        else if let result, result.1 > asked { line.milliseconds = result.1.timeIntervalSince(asked) * 1000 }
        return line
    }
}
