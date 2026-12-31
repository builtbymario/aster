import Foundation
import Observation

/// Gathers the pieces of an answer and hands them over at most once per frame, so a fast model
/// costs the same to draw as a slow one.
final class StreamCoalescer {
    typealias Scheduler = @MainActor (@escaping @MainActor () -> Void) -> Void
    /// One frame at 60 Hz. A one-shot sleep, only while text is arriving.
    static let nextFrame: Scheduler = { work in Task { try? await Task.sleep(for: .milliseconds(16)); work() } }

    private var buffer = ""
    private var scheduled = false
    private let schedule: Scheduler
    private let deliver: (String) -> Void
    init(schedule: @escaping Scheduler = StreamCoalescer.nextFrame, deliver: @escaping (String) -> Void) { self.schedule = schedule; self.deliver = deliver }

    func append(_ piece: String) {
        guard !piece.isEmpty else { return }
        buffer += piece
        guard !scheduled else { return }
        scheduled = true
        schedule { [weak self] in self?.scheduled = false; self?.flush() }
    }
    /// Delivers what is left now, without waiting for the frame.
    func flush() {
        guard !buffer.isEmpty else { return }
        let text = buffer; buffer = ""
        deliver(text)
    }
}

/// The answer being written. The view that shows it registers as `sink` and receives only the new
/// text, so the rest of the transcript is not touched while a model writes.
@Observable final class LiveText {
    private(set) var message: UUID?
    @ObservationIgnored private(set) var text = ""
    /// Grows once per frame at most, for the opened reasoning summary.
    private(set) var reasoning = ""
    @ObservationIgnored var sink: ((String) -> Void)?
    @ObservationIgnored private var answer: StreamCoalescer?
    @ObservationIgnored private var thought: StreamCoalescer?
    @ObservationIgnored private let schedule: StreamCoalescer.Scheduler

    init(schedule: @escaping StreamCoalescer.Scheduler = StreamCoalescer.nextFrame) { self.schedule = schedule }

    func begin(_ id: UUID) {
        end()
        message = id
        answer = StreamCoalescer(schedule: schedule) { [weak self] piece in self?.text += piece; self?.sink?(piece) }
        thought = StreamCoalescer(schedule: schedule) { [weak self] piece in self?.reasoning += piece }
    }
    func append(_ piece: String) { answer?.append(piece) }
    func think(_ piece: String) { thought?.append(piece) }
    /// Delivers what is pending and returns the whole answer.
    @discardableResult func end() -> String {
        answer?.flush(); thought?.flush()
        let whole = text
        answer = nil; thought = nil; message = nil; text = ""; reasoning = ""
        return whole
    }
}
