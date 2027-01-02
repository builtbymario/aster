import Foundation

/// Follows a sentence while it is being said. Speech recognition rewrites its last words all the
/// time, so a step is only committed when the next command has already begun, and a committed step
/// never comes out twice, whatever later versions of the text say.
public struct ReflexSession: Sendable {
    private let parser = ReflexParser()
    /// Steps already handed out, in order.
    public private(set) var committed: [FlowStep] = []
    public private(set) var latest = ReflexResult()
    public init() {}

    /// The steps that can start now. `allowed` decides which ones may run before the sentence ends.
    public mutating func hear(_ partial: String, context: ReflexContext, allowed: (FlowStep) -> Bool) -> [FlowStep] {
        latest = parser.parse(partial, context: context)
        let closed = latest.steps.prefix(latest.closed)
        // The recogniser changed its mind about something already done: wait for the final text.
        guard latest.confidence >= ReflexParser.certain, closed.count > committed.count, closed.starts(with: committed) else { return [] }
        let new = Array(closed.dropFirst(committed.count).prefix(while: allowed))
        committed += new
        return new
    }

    /// The final text: what is left to do, without what was already done.
    public mutating func finish(_ text: String, context: ReflexContext) -> (result: ReflexResult, pending: [FlowStep]) {
        latest = parser.parse(text, context: context)
        var pending: [FlowStep] = [], done = committed[...]
        for step in latest.steps {
            if let i = done.firstIndex(of: step) { done = done[(i + 1)...] } else { pending.append(step) }
        }
        return (latest, pending)
    }
}
