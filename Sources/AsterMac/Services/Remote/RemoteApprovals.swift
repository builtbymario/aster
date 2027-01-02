import AsterKit
import Foundation

/// Lets the paired iPhone answer the same questions as the Mac: whoever answers first counts, and
/// the other card disappears. Give this one to the agent in place of the Mac's own.
public final class RemoteApprovals: ApprovalCenter {
    private struct Question { var request: ApprovalRequest; var answer: Reply<ApprovalDecision> }
    private let local: any ApprovalCenter
    private let questions = Protected<[Question]>([])
    private let changed = Broadcaster<Void> { _ in {} }

    public init(_ local: any ApprovalCenter) { self.local = local }

    public func ask(_ request: ApprovalRequest) async -> ApprovalDecision {
        let question = Question(request: request, answer: Reply())
        questions.withLock { $0.append(question) }
        changed.emit(())
        let onMac = Task { question.answer.resolve(.success(await local.ask(request))) }
        // Cancelled means that nobody is waiting for the answer any more.
        let decision = (try? await question.answer.value()) ?? .deny
        // Takes the card away from the Mac when the iPhone was first.
        onMac.cancel()
        questions.withLock { $0.removeAll { $0.answer === question.answer } }
        changed.emit(())
        return decision
    }

    func pending() -> [ApprovalRequest] { questions.withLock { $0.map(\.request) } }
    func changes() -> AsyncStream<Void> { changed.stream() }

    /// The longest explanation the iPhone gets. A longer one is not cut: it is answered on the Mac.
    static let longestDetail = 60_000
    static func canAllowRemotely(_ request: ApprovalRequest) -> Bool { request.title.utf8.count + request.detail.utf8.count + request.reason.utf8.count <= longestDetail }

    /// The iPhone can allow something once or refuse it. Permanent permissions are only given on the Mac.
    func answer(_ id: UUID, allow: Bool) throws {
        guard let question = questions.withLock({ $0.first { $0.request.id == id } }) else { throw AsterError(.notFound, L("Esa pregunta ya se ha contestado.")) }
        guard !allow || Self.canAllowRemotely(question.request) else { throw AsterError(.denied, L("Es demasiado largo para leerlo aquí. Contesta en el Mac.")) }
        guard question.answer.resolve(.success(allow ? .allowOnce : .deny)) else { throw AsterError(.notFound, L("Esa pregunta ya se ha contestado.")) }
    }
}
