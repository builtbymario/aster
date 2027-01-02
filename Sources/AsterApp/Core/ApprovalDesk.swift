import AsterKit
import Foundation
import Observation

/// Holds each question until the person answers it, wherever the card is shown: the conversation,
/// Today, the menu bar or Estela's bar.
@MainActor @Observable final class ApprovalDesk: ApprovalCenter {
    private(set) var pending: [ApprovalRequest] = []
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<ApprovalDecision, Never>] = [:]

    func ask(_ request: ApprovalRequest) async -> ApprovalDecision {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The same question asked twice replaces the first, which counts as not answered.
                waiting.updateValue(continuation, forKey: request.id)?.resume(returning: .deny)
                pending.removeAll { $0.id == request.id }
                pending.append(request)
            }
        } onCancel: {
            Task { @MainActor in self.decide(request.id, .deny) }
        }
    }

    func decide(_ id: UUID, _ decision: ApprovalDecision) {
        guard let continuation = waiting.removeValue(forKey: id) else { return }
        pending.removeAll { $0.id == id }
        continuation.resume(returning: decision)
    }
    func pending(in conversation: UUID) -> [ApprovalRequest] { pending.filter { $0.conversation == conversation } }
}
