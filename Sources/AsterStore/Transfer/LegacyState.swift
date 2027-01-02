import Foundation

/// `state.json` of Aster 0.6, read with patience: a field with the wrong type counts as absent, and
/// an element that is not even an object is counted instead of failing the whole file.
struct LegacyState: Decodable, Sendable {
    struct List<Element: Decodable & Sendable>: Decodable, Sendable {
        var items: [Element] = []
        var unreadable = 0
        init() {}
        init(from decoder: Decoder) throws {
            if let value = try? decoder.singleValueContainer(), value.decodeNil() { return }
            guard var container = try? decoder.unkeyedContainer() else { unreadable = 1; return }
            while !container.isAtEnd {
                let position = container.currentIndex
                if let item = try container.decode(Attempt<Element>.self).value { items.append(item) } else { unreadable += 1 }
                if container.currentIndex == position { break }
            }
        }
    }
    private struct Attempt<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    struct Company: Decodable {
        var id: UUID?, name: String?, goal: String?, notes: String?, archived: Bool?, kind: String?
    }
    struct Message: Decodable { var id: UUID?, role: String?, text: String?, date: Date? }
    struct Mission: Decodable {
        var id: UUID?, title: String?, companyID: UUID?, messages: List<Message>?, status: String?, updated: Date?, started: Date?, archived: Bool?, pinned: Bool?, engine: String?
    }
    struct Note: Decodable { var id: UUID?, title: String?, text: String?, date: Date?, read: Bool?, fingerprint: String?, missionID: UUID? }
    struct MemoryEntry: Decodable { var id: UUID?, text: String?, date: Date?, companyID: UUID?, learned: Bool? }
    struct WorkTask: Decodable { var id: UUID?, title: String?, companyID: UUID?, done: Bool?, created: Date?, due: Date?, missionID: UUID? }
    struct Alert: Decodable { var id: UUID?, text: String?, date: Date?, recurrence: String? }
    struct Routine: Decodable {
        var id: UUID?, title: String?, instruction: String?, companyID: UUID?, enabled: Bool?, cadence: String?, hour: Int?, minute: Int?, timeZone: String?, nextRun: Date?, lastMissionID: UUID?
    }
    struct Specialist: Decodable { var id: String?, name: String?, role: String?, personality: String? }
    struct Intelligence: Decodable { var userName: String?, instructions: String?, tone: String?, detail: String?, responseLanguage: String? }
    struct Preferences: Decodable {
        var autonomous: Bool?, intervalHours: Int?, lastAutonomous: Date?, autonomousCompanyID: UUID?, autonomousBrief: String?, intelligence: Intelligence?
    }
    struct Anything: Decodable { init(from decoder: Decoder) throws {} }

    var specialists: List<Specialist>?
    var companies: List<Company>?
    var missions: List<Mission>?
    var inbox: List<Note>?
    var preferences: Preferences?
    var memories: List<MemoryEntry>?
    var tasks: List<WorkTask>?
    var alerts: List<Alert>?
    var routines: List<Routine>?
    var computerRuns: List<Anything>?
    var toolReceipts: List<Anything>?
    var health: Anything?

    var isEmpty: Bool { companies == nil && missions == nil && memories == nil && tasks == nil && preferences == nil && specialists == nil }
}

/// The synthesized decoders of this file call these instead of the standard ones, so a value of the
/// wrong type becomes nil.
extension KeyedDecodingContainer {
    fileprivate func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? { (try? decode(type, forKey: key)) ?? nil }
    fileprivate func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? { try? decode(type, forKey: key) }
    fileprivate func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? { try? decode(type, forKey: key) }
    fileprivate func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? { try? decode(type, forKey: key) }
}
