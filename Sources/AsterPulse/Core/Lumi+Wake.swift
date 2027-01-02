import AsterKit
import Foundation

extension Lumi {
    // MARK: What wakes it

    func signalChanged(_ kind: SignalKind) async {
        guard started, preferences.signals.contains(kind) else { return }
        let now = host.now()
        for r in items.values where r.enabled && watched(r).contains(kind) {
            if pending[r.id] == nil { pending[r.id] = PendingSignal(first: now, last: now) } else { pending[r.id]?.again(now) }
        }
        await tick()
    }
    func environmentChanged() async {
        returned = true
        // Notifications are lost while the Mac sleeps, so what waits for a signal looks once after a while.
        let now = host.now()
        for r in items.values where r.enabled && pending[r.id] == nil {
            if case .signal = r.trigger, now.timeIntervalSince(r.lastRun ?? r.created) > 1800 { pending[r.id] = PendingSignal(first: now, last: now) }
        }
        await tick()
    }
    func responsibilitiesChanged() async { await reload(); await tick() }

    /// The signals a responsibility looks at; empty when it does its work each time.
    func watched(_ r: Responsibility) -> [SignalKind] {
        let kinds: [SignalKind] = if case .signal(let own) = r.trigger { own } else if let own = r.scope?.signals { own } else if case .adaptive = r.trigger { SignalKind.allCases } else { [] }
        return kinds.filter { preferences.signals.contains($0) }
    }

    /// Reads the responsibilities again and gives a first wake-up to the new and the edited ones.
    func reload() async {
        // The company's Hub does the others.
        guard let list = try? await store.responsibilities().filter({ $0.hub != true }) else { return }
        let now = host.now()
        for id in Set(items.keys).subtracting(list.map(\.id)) {
            items[id] = nil; pending[id] = nil; ledger.inFlight[id] = nil
            if let run = active[id] { run.consumer?.cancel() }
            try? await store.set(nil as WatchState?, for: WatchState.key(id))
        }
        for var r in list {
            let old = items[r.id]
            if case .signal = r.trigger {
                // The first look takes note of what is already there.
                if r.enabled, old == nil || old?.enabled == false, r.lastRun == nil { pending[r.id] = PendingSignal(first: now, last: now) }
            } else if r.enabled {
                let edited = old.map { ($0.trigger != r.trigger || $0.scope != r.scope) && $0.nextRun == r.nextRun } ?? false
                let clockWentBack = r.lastRun.map { $0 > now.addingTimeInterval(300) } ?? false
                if r.nextRun == nil || edited || clockWentBack {
                    if clockWentBack { r.lastRun = now }
                    if case .adaptive = r.trigger, r.lastRun == nil { r.nextRun = now } else { r.nextRun = Cadence.next(r, after: now, anchor: edited || clockWentBack ? now : r.created, zone: planner.zone) }
                    if r.nextRun == nil { r.enabled = false }
                    try? await store.save(r)
                }
            }
            items[r.id] = r
        }
    }

    // MARK: The one alarm

    /// Looks at everything once: what is due starts, and one alarm is set for the earliest of the rest.
    /// Calls that arrive meanwhile are folded into one more look.
    func tick() async {
        tickAgain = true
        guard !ticking else { return }
        ticking = true
        while tickAgain { tickAgain = false; await look() }
        ticking = false
        publishStatus()
    }

    private func look() async {
        guard started else { return }
        planner.power = await host.power(); planner.presence = await host.presence(); policy = await gate.managed()
        guard started else { return }
        let zone = host.timeZone(), now = host.now(), back = returned
        returned = false
        planner.zone = zone; ledger.roll(to: today)
        await expire(now)

        var wakes = active.values.filter { $0.limit < .distantFuture }.map { Wake(date: $0.limit, tolerance: 30) }
        defer { arm(wakes, now: now) }
        guard policy.allowLumi != false, preferences.enabled else { return }
        if ledger.paused {
            guard let until = ledger.pausedUntil else { return }
            guard until <= now else { wakes.append(Wake(date: until, tolerance: 60)); return }
            ledger.paused = false; ledger.pausedUntil = nil
            try? await saveLedger()
        }
        wakes += await briefs(now)
        wakes += await reconsider(now, everything: back)
        if budgetStop == today { wakes.append(Wake(date: civil.startOfDay(now, adding: 1), tolerance: 300)); return }
        await retire(now)
        await proposeHabit(now)
        wakes += startDue(now)
    }

    /// The timed ones end with their last run; one that waits for signals ends by its date.
    private func retire(_ now: Date) async {
        for var r in items.values where r.enabled && r.ends.map({ $0 < now }) ?? false {
            guard case .signal = r.trigger else { continue }
            r.enabled = false; items[r.id] = r; pending[r.id] = nil
            try? await store.save(r)
        }
    }

    /// Starts the first responsibility that is due. The next one starts when it ends: one at a time keeps
    /// the Mac cool and the order clear. Returns the wake-ups of the others.
    private func startDue(_ now: Date) -> [Wake] {
        var wakes: [Wake] = [], due: [(id: UUID, date: Date)] = [], near: [(id: UUID, date: Date)] = []
        for r in items.values where active[r.id] == nil {
            guard var wake = planner.wake(r, pending: pending[r.id]) else { continue }
            // Yesterday's nine o'clock is not worth running at half past eight.
            if case .schedule = r.trigger, now.timeIntervalSince(wake.date) > 3600, let next = Cadence.next(r, after: now, zone: planner.zone), next.timeIntervalSince(now) < 3600 {
                items[r.id]?.nextRun = next; wake.date = next
            }
            if wake.date <= now { due.append((r.id, wake.date)) }
            else if wake.flexible, r.lastRun != nil, wake.date.addingTimeInterval(-min(wake.tolerance, 600)) <= now { near.append((r.id, wake.date)); wakes.append(wake) }
            else { wakes.append(wake) }
        }
        // Already awake for something: what may run a little early goes too and saves another wake-up.
        let busy = active.values.contains { $0.background && $0.held == nil }
        guard !busy, let next = due.min(by: { $0.date < $1.date }) ?? (due.isEmpty && justRan(now) ? near.min { $0.date < $1.date } : nil) else { return wakes }
        begin(next.id, manual: false)
        wakes.append(Wake(date: active[next.id]?.limit ?? now, tolerance: 30))
        return wakes
    }
    private func justRan(_ now: Date) -> Bool { items.values.contains { $0.lastRun.map { now.timeIntervalSince($0) < 60 && now >= $0 } ?? false } }

    private func arm(_ wakes: [Wake], now: Date) {
        guard started, let wake = Planner.alarm(wakes) else { alarm?.task.cancel(); alarm = nil; return }
        // Never two alarms, and never a loop: something due that could not start waits at least a second.
        let next = Wake(date: max(wake.date, now.addingTimeInterval(1)), tolerance: wake.tolerance)
        if let alarm, alarm.wake == next { return }
        alarm?.task.cancel()
        alarm = (next, Task { [weak self, host] in
            do { try await host.sleep(until: next.date, tolerance: next.tolerance) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.rang(next)
        })
    }
    private func rang(_ wake: Wake) async {
        guard alarm?.wake == wake else { return }
        alarm = nil
        await tick()
    }

    /// Cuts runs that passed their time.
    private func expire(_ now: Date) async {
        for (id, run) in active where run.limit <= now {
            active[id]?.limit = .distantFuture; active[id]?.timedOut = true
            run.consumer?.cancel()
            if let conversation = run.conversation { await agent.stop(conversation: conversation) }
        }
    }

    @discardableResult func begin(_ id: UUID, manual: Bool) -> Task<RunRecord, Never> {
        if let task = active[id]?.task { return task }
        let run = UUID()
        let now = host.now()
        active[id] = Active(run: run, planned: items[id]?.nextRun ?? now, background: !manual, limit: now.addingTimeInterval(Double(preferences.maximumRunMinutes) * 60))
        pending[id] = nil
        let task = Task { let record = await self.execute(id, run: run, manual: manual); await self.ended(id, record); return record }
        active[id]?.task = task
        publishStatus()
        return task
    }
    func ended(_ id: UUID, _ record: RunRecord) async {
        active[id] = nil
        publish(.finished(record))
        await tick()
    }
}
