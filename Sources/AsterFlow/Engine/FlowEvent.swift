import AsterKit
import Foundation

/// Where the time of a step went, without the person's or the model's thinking time.
public struct StepTiming: Sendable, Codable, Hashable {
    public var find = 0.0, review = 0.0, act = 0.0, verify = 0.0
    public var total: Double { find + review + act + verify }
    public init() {}
}

public enum StepOutcome: Sendable, Hashable {
    /// The change it had to produce was seen.
    case verified
    /// The app accepted it, but nothing on screen confirms it. Never shown as a success.
    case unverified(String)
    /// The control already was as asked: nothing was done.
    case alreadyDone
    /// The policy or the person said no.
    case refused(String)
    /// The person did it.
    case handedOff
    case failed(String)
    case stopped
    public var succeeded: Bool {
        switch self { case .verified, .unverified, .alreadyDone, .handedOff: true; case .refused, .failed, .stopped: false }
    }
}

public struct StepReport: Sendable, Hashable {
    public var number: Int
    public var step: FlowStep
    /// "Pulsar «Guardar»". Says what it does, never the text it types.
    public var title: String
    public var outcome: StepOutcome
    public var timing: StepTiming
    public init(number: Int, step: FlowStep, title: String, outcome: StepOutcome, timing: StepTiming) {
        self.number = number; self.step = step; self.title = title; self.outcome = outcome; self.timing = timing
    }
}

/// Something only the person can settle.
public struct FlowQuestion: Sendable, Hashable, Identifiable {
    public var id = UUID()
    public var text: String
    public var options: [String]
    public init(id: UUID = UUID(), text: String, options: [String]) { self.id = id; self.text = text; self.options = options }
}
public enum FlowAnswer: Sendable, Hashable {
    case option(Int)
    case text(String)
    case cancel
}

public enum FlowSource: String, Sendable, Codable, Hashable { case reflex, recipe, model }

public struct FlowResult: Sendable, Hashable {
    public var status: RunStatus
    /// For the person, in one line.
    public var message: String
    public var record: RunRecord
    public init(status: RunStatus, message: String, record: RunRecord) { self.status = status; self.message = message; self.record = record }
}

public enum FlowEvent: Sendable, Hashable {
    case started(run: UUID, command: String)
    /// Who is writing the steps, and how long it took to know it.
    case understood(FlowSource, milliseconds: Double)
    case thinking(round: Int)
    case stepStarted(number: Int, title: String)
    /// Where the step acts, to point at it on screen.
    case target(number: Int, name: String, frame: UIRect)
    case stepFinished(StepReport)
    case say(String)
    case question(FlowQuestion)
    case waitingApproval(ApprovalRequest)
    /// The person has to do this step; `resume()` continues after it.
    case handOff(reason: String)
    /// The person took the mouse or the keyboard. Nothing moves until `resume()`.
    case paused
    case resumed
    case usage(TokenUsage)
    case learned(Recipe)
    /// Always the last one.
    case finished(FlowResult)
}
