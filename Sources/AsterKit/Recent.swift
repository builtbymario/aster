/// The last things worked out, so that the same file is read once however many times it is sent.
public final class Recent<Value: Sendable>: Sendable {
    private let most: Int
    private let values = Locked<[(key: String, value: Value)]>([])
    public init(most: Int = 40) { self.most = most }

    /// The known value for that key, or the one `make` gives. A failure is not remembered.
    public func value(for key: String, _ make: () async throws -> Value) async rethrows -> Value {
        if let known = values.withLock({ $0.first { $0.key == key }?.value }) { return known }
        let value = try await make()
        values.withLock { values in
            values.append((key, value))
            if values.count > most { values.removeFirst() }
        }
        return value
    }
}
