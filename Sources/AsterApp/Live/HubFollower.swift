import AsterMac
import AsterPolicy
import AsterStore
import Foundation

/// Keeps the company's policy fresh and hands in the audit. It only wakes up on a Mac that belongs to one.
actor HubFollower {
    private let hub: HubClient, policy: PolicyEngine, audit: AuditDatabase
    private var work: Task<Void, Never>?
    init(hub: HubClient, policy: PolicyEngine, audit: AuditDatabase) { self.hub = hub; self.policy = policy; self.audit = audit }

    /// Also after joining a company; does nothing when it already follows one.
    func start() {
        guard work == nil else { return }
        work = Task { await follow(); work = nil }
    }
    func stop() { work?.cancel(); work = nil }

    private func follow() async {
        while !Task.isCancelled, await hub.account() != nil {
            // Without the Hub the last signed policy goes on applying, so a failure only waits for the next round.
            if let fresh = try? await hub.refreshPolicy() { policy.update(hub: fresh.policy) }
            _ = try? await hub.uploadAudit(from: AuditFeed.source(audit))
            try? await Task.sleep(for: .seconds(900), tolerance: .seconds(300))
        }
    }
}
