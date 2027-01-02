import Foundation

/// What a person does with a shortcut.
public enum HotKeyPress: Sendable, Hashable {
    /// The key went down. Answering here, and not when it is released, is what makes it feel instant.
    case pressed
    /// Still down after a moment: from here on it is push-to-talk.
    case held
    /// The key came up. `wasHeld` tells the end of push-to-talk from an ordinary press.
    case released(wasHeld: Bool)
}

/// Tells a press from a hold.
struct HoldDetector: Sendable {
    static let threshold = Duration.milliseconds(300)
    private enum State { case up, down, held }
    private var state = State.up
    /// Changes with each press, so a late timer of an earlier one does nothing.
    private(set) var press = 0

    /// nil when the key was already down: keyboards repeat.
    mutating func down() -> HotKeyPress? {
        guard case .up = state else { return nil }
        state = .down; press += 1
        return .pressed
    }
    /// The threshold of one press has passed.
    mutating func waited(for press: Int) -> HotKeyPress? {
        guard case .down = state, press == self.press else { return nil }
        state = .held
        return .held
    }
    mutating func up() -> HotKeyPress? {
        defer { state = .up }
        switch state { case .up: return nil; case .down: return .released(wasHeld: false); case .held: return .released(wasHeld: true) }
    }
}
