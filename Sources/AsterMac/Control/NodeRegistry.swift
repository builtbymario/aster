import AsterFlow

/// Gives every control a number that stays the same while the control lives, even when it leaves
/// the window's visible part and comes back.
struct NodeRegistry {
    private struct Slot { var id: NodeID; var lastUse: UInt64 }
    private var slots: [AXElement: Slot] = [:]
    private var elements: [NodeID: AXElement] = [:]
    private var next: UInt32 = 1
    private var clock: UInt64 = 0
    let capacity: Int
    init(capacity: Int = 12_000) { self.capacity = capacity }

    mutating func id(for element: AXElement) -> NodeID {
        clock += 1
        if let slot = slots[element] { slots[element]?.lastUse = clock; return slot.id }
        let id = fresh()
        slots[element] = Slot(id: id, lastUse: clock); elements[id] = element
        if slots.count > capacity { prune() }
        return id
    }
    /// A number for something without a control behind it, such as text found in a picture.
    mutating func fresh() -> NodeID { defer { next &+= 1 }; return NodeID(next) }
    func element(_ id: NodeID) -> AXElement? { elements[id] }
    mutating func forget(_ element: AXElement) { if let slot = slots.removeValue(forKey: element) { elements[slot.id] = nil } }
    /// Drops the half used longest ago.
    private mutating func prune() {
        let limit = slots.values.map(\.lastUse).sorted()[slots.count / 2]
        for (element, slot) in slots where slot.lastUse < limit { slots[element] = nil; elements[slot.id] = nil }
    }
    var count: Int { slots.count }
}
