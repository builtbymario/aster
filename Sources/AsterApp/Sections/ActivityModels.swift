import AsterKit
import AsterStore
import Foundation
import Observation

/// Finished and running work, newest first, a page at a time.
@Observable final class ActivityLog {
    nonisolated enum Feature: String, CaseIterable, Identifiable, Sendable {
        case all, mission, lumi, flow
        var id: String { rawValue }
        var key: String? { self == .all ? nil : rawValue }
    }
    nonisolated struct Day: Identifiable, Hashable, Sendable { var id: Date; var runs: [RunRecord] }

    private(set) var days: [Day] = []
    private(set) var loaded = false
    private(set) var hasMore = false
    var problem: String?
    var feature = Feature.all
    @ObservationIgnored private var runs: [RunRecord] = []
    @ObservationIgnored private let store: any WorkspaceStore
    @ObservationIgnored private let page: Int
    init(store: any WorkspaceStore, page: Int = 60) { self.store = store; self.page = page }

    func follow() async {
        let changes = store.changes()
        await reload()
        for await change in changes { if case .run = change { await reload() } }
    }
    func reload() async { await load(limit: max(page, runs.count), before: nil) }
    func loadMore() async { await load(limit: page, before: runs.last?.started) }
    private func load(limit: Int, before: Date?) async {
        let wanted = feature
        do {
            let found = try await store.runs(feature: wanted.key, limit: limit, before: before)
            guard wanted == feature else { return }
            runs = before == nil ? found : runs + found
            hasMore = found.count == limit; loaded = true
            let grouped = Self.group(runs)
            if grouped != days { days = grouped }
        } catch { problem = error.localizedDescription }
    }
    /// Runs already sorted, cut at each midnight.
    nonisolated static func group(_ runs: [RunRecord], calendar: Calendar = .current) -> [Day] {
        var days: [Day] = []
        for run in runs {
            let day = calendar.startOfDay(for: run.started)
            if days.last?.id == day { days[days.count - 1].runs.append(run) } else { days.append(Day(id: day, runs: [run])) }
        }
        return days
    }
}

nonisolated enum UsagePeriod: String, CaseIterable, Identifiable, Sendable {
    case week, month, quarter
    var id: String { rawValue }
    var days: Int { switch self { case .week: 7; case .month: 30; case .quarter: 90 } }
}

/// Spending and tokens of a period.
@Observable final class UsageModel {
    nonisolated struct Point: Identifiable, Hashable, Sendable { var id: Date; var cost: Double; var tokens: Int; var requests: Int }
    nonisolated struct Share: Identifiable, Hashable, Sendable { var id: String; var name: String; var cost: Double; var tokens: Int; var requests: Int }

    var period = UsagePeriod.month
    var grouping = UsageGrouping.model
    private(set) var points: [Point] = []
    private(set) var shares: [Share] = []
    private(set) var loaded = false
    private(set) var problem: String?
    @ObservationIgnored private let store: any WorkspaceStore
    @ObservationIgnored private let name: @MainActor (UsageGrouping, String) -> String
    init(store: any WorkspaceStore, name: @escaping @MainActor (UsageGrouping, String) -> String) { self.store = store; self.name = name }

    var cost: Double { points.reduce(0) { $0 + $1.cost } }
    var tokens: Int { points.reduce(0) { $0 + $1.tokens } }
    var requests: Int { points.reduce(0) { $0 + $1.requests } }

    func load(now: Date = Date(), calendar: Calendar = .current) async {
        guard let first = calendar.date(byAdding: .day, value: 1 - period.days, to: calendar.startOfDay(for: now)) else { return }
        do {
            let byDay = try await store.usage(from: first, to: now, by: .day)
            let byKey = try await store.usage(from: first, to: now, by: grouping)
            points = Self.fill(byDay, from: first, days: period.days, calendar: calendar)
            shares = byKey.map { Share(id: $0.key, name: name(grouping, $0.key), cost: $0.cost, tokens: $0.usage.input + $0.usage.output, requests: $0.requests) }.sorted { ($0.cost, $0.tokens) > ($1.cost, $1.tokens) }
            loaded = true; problem = nil
        } catch { problem = error.localizedDescription }
    }
    /// One point a day, also for days without use, so the chart does not hide them.
    nonisolated static func fill(_ totals: [UsageTotal], from first: Date, days: Int, calendar: Calendar) -> [Point] {
        let format = DateFormatter()
        format.calendar = calendar; format.timeZone = calendar.timeZone; format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd"
        let known = Dictionary(totals.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        return (0..<days).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else { return nil }
            let total = known[format.string(from: day)]
            return Point(id: day, cost: total?.cost ?? 0, tokens: (total?.usage.input ?? 0) + (total?.usage.output ?? 0), requests: total?.requests ?? 0)
        }
    }
    func csv() -> String {
        let format = ISO8601DateFormatter(); format.formatOptions = [.withFullDate]; format.timeZone = .current
        return CSV.text(header: ["date", "cost_usd", "tokens", "requests"], rows: points.map { [format.string(from: $0.id), String(format: "%.6f", $0.cost), "\($0.tokens)", "\($0.requests)"] })
    }
}

nonisolated enum CSV {
    static func text(header: [String], rows: [[String]]) -> String { ([header] + rows).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n" }
    static func field(_ value: String) -> String {
        // A spreadsheet runs a cell that starts like a formula: a project's name must not become one.
        let risky = value.first.map { "=+-@\t\r".contains($0) } ?? false
        let safe = risky && Double(value) == nil ? "'" + value : value
        return safe.contains { ",\"\n\r".contains($0) } ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
    }
}

/// The chained record of what Aster did.
@Observable final class AuditModel {
    private(set) var entries: [AuditEntry] = []
    private(set) var health: AuditVerification?
    private(set) var checking = false
    private(set) var hasMore = false
    private(set) var loaded = false
    var problem: String?
    var actor = ""
    var text = ""
    @ObservationIgnored private let reader: any AuditReading
    @ObservationIgnored private let page: Int
    init(reader: any AuditReading, page: Int = 100) { self.reader = reader; self.page = page }

    private var filter: AuditFilter {
        let words = text.trimmingCharacters(in: .whitespaces)
        return AuditFilter(actor: actor.isEmpty ? nil : actor, target: words.isEmpty ? nil : words)
    }
    func load() async { await fetch(before: nil) }
    func loadMore() async { await fetch(before: entries.last?.sequence) }
    private func fetch(before: Int?) async {
        let asked = (actor, text)
        do {
            let found = try await reader.entries(filter, limit: page, before: before)
            guard asked == (actor, text), !Task.isCancelled else { return }
            entries = before == nil ? found : entries + found
            hasMore = found.count == page; loaded = true
        } catch { problem = error.localizedDescription }
    }
    func verify() async {
        guard !checking else { return }
        checking = true; defer { checking = false }
        do { health = try await reader.verify() } catch { problem = error.localizedDescription }
    }
    func export(_ format: AuditExportFormat, to url: URL) async { do { try await reader.export(format, to: url, filter: filter) } catch { problem = error.localizedDescription } }
}

nonisolated extension AuditEvent {
    /// The action in words; an unknown one keeps its own name.
    var actionTitle: String {
        switch action {
        case "tool.run": L("Usó una herramienta")
        case "approval.decision": L("Decisión sobre un permiso")
        case "flow.step": L("Paso en el Mac")
        case "policy.block": L("Bloqueado por una regla")
        case "model.request": L("Consulta a un modelo")
        case "settings.change": L("Cambio de ajustes")
        case "lumi.run": L("Revisó un encargo")
        case "lumi.notify": L("Te avisó")
        case _ where action.hasPrefix("mission."): L("Misión")
        case _ where action.hasPrefix("audit."): L("Mantenimiento del registro")
        default: action
        }
    }
    var actorTitle: String { AuditEvent.actorTitle(actor) }
    static func actorTitle(_ actor: String) -> String {
        switch actor { case "user": L("Tú"); case "aster": "Aster"; case "lumi": "Lumi"; case "flow": "Estela"; case "hub": L("Empresa"); default: actor }
    }
}
