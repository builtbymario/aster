import AsterFlow
import AsterKit
import CoreGraphics
import Foundation

/// Mouse and keyboard events, for what accessibility cannot reach. Every event carries a tag so that
/// our own tap does not mistake it for the person.
struct EventPoster {
    static let tag: Int64 = 0x4153544552
    /// Most units one keyboard event carries.
    static let chunk = 20
    private let source: CGEventSource?
    /// Checked before each event of a long action: the person's hand stops it at once.
    private let mayContinue: @Sendable () -> Bool

    init(mayContinue: @escaping @Sendable () -> Bool = { true }) {
        // Private state: keys the person is holding do not leak into our events.
        source = CGEventSource(stateID: .privateState)
        source?.userData = Self.tag
        source?.localEventsSuppressionInterval = 0
        self.mayContinue = mayContinue
    }
    static func isOurs(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUserData) == tag }

    private func post(_ event: CGEvent?, flags: CGEventFlags = []) {
        guard let event else { return }
        event.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }
    private func check() throws { if Task.isCancelled || !mayContinue() { throw CancellationError() } }

    // MARK: Mouse

    func click(_ point: UIPoint, count: Int, secondary: Bool) throws {
        try check()
        let place = CGPoint(x: point.x, y: point.y), button: CGMouseButton = secondary ? .right : .left
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: button))
        for number in 1...max(1, min(count, 3)) {
            for type in secondary ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: button)
                event?.setIntegerValueField(.mouseEventClickState, value: Int64(number))
                post(event)
            }
        }
    }

    /// Many apps ignore a drag without a path, so it moves in steps like a hand would.
    func drag(from start: UIPoint, to end: UIPoint) async throws {
        try check()
        var last = CGPoint(x: start.x, y: start.y)
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: last, mouseButton: .left))
        post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: last, mouseButton: .left))
        // The button is always released, also when the person takes over halfway.
        defer { post(CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: last, mouseButton: .left)) }
        let steps = max(6, min(60, Int(hypot(end.x - start.x, end.y - start.y) / 12)))
        for step in 1...steps {
            try await Task.sleep(for: .milliseconds(8))
            try check()
            let t = Double(step) / Double(steps)
            last = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            post(CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: last, mouseButton: .left))
        }
        // Drop targets need a moment over them before the release.
        try? await Task.sleep(for: .milliseconds(30))
    }

    func scroll(at point: UIPoint, dx: Double, dy: Double) async throws {
        var left = (x: dx, y: dy)
        let place = CGPoint(x: point.x, y: point.y)
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left))
        while abs(left.x) >= 1 || abs(left.y) >= 1 {
            try check()
            let x = max(-600, min(600, left.x)), y = max(-600, min(600, left.y))
            let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0)
            event?.location = place
            post(event)
            left = (left.x - x, left.y - y)
            if abs(left.x) >= 1 || abs(left.y) >= 1 { try await Task.sleep(for: .milliseconds(8)) }
        }
    }

    // MARK: Keyboard

    func press(_ stroke: KeyMap.Stroke) throws {
        try check()
        let flags = CGEventFlags(rawValue: stroke.flags)
        for down in [true, false] { post(CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: down), flags: flags) }
    }

    /// Writes any text whatever the keyboard layout. Line ends and tabs are sent as keys.
    func type(_ text: String) async throws {
        for (index, piece) in Self.pieces(text).enumerated() {
            try check()
            switch piece {
            case .key(let code): try press(.init(code: code))
            case .text(let units):
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    units.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                    post(event)
                }
            }
            // A long text must not fill the app's queue: it would also delay the person's Escape.
            if index % 16 == 15 { try await Task.sleep(for: .milliseconds(4)) }
        }
    }

    enum Piece: Equatable { case text([UniChar]), key(CGKeyCode) }
    /// Splits without cutting a character in two.
    static func pieces(_ text: String) -> [Piece] {
        var result: [Piece] = [], units: [UniChar] = []
        func flush() { if !units.isEmpty { result.append(.text(units)); units = [] } }
        for character in text {
            switch character {
            case "\n", "\r", "\r\n": flush(); result.append(.key(36))
            case "\t": flush(); result.append(.key(48))
            default:
                let next = Array(character.utf16)
                if units.count + next.count > chunk { flush() }
                // A cluster longer than an event travels in parts at scalar boundaries.
                if next.count > chunk {
                    for scalar in character.unicodeScalars {
                        let part = Array(String(scalar).utf16)
                        if units.count + part.count > chunk { flush() }
                        units += part
                    }
                } else { units += next }
            }
        }
        flush()
        return result
    }
}
