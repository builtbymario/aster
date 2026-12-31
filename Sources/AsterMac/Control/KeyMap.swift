@preconcurrency import Carbon.HIToolbox
import AsterFlow
import CoreGraphics
import Foundation
import os

/// Which physical key writes each character on the person's keyboard: ⌘Z is not the same key on a
/// Spanish, a German and a French layout.
struct KeyMap: Sendable {
    struct Stroke: Sendable, Hashable { var code: CGKeyCode; var flags: CGEventFlags.RawValue = 0 }
    var plain: [String: Stroke] = [:]
    /// The same with Command held, which some layouts change (Dvorak-QWERTY, Cyrillic).
    var command: [String: Stroke] = [:]

    static let named: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "forwarddelete": 117, "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111,
    ]
    func stroke(for chord: KeyChord) -> Stroke? {
        var flags: CGEventFlags = []
        if chord.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if chord.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if chord.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if chord.modifiers.contains(.control) { flags.insert(.maskControl) }
        let key = chord.key.lowercased()
        if let code = Self.named[key] { return Stroke(code: code, flags: flags.rawValue) }
        let shifted = chord.key == " " ? Stroke(code: 49) : (chord.modifiers.contains(.command) ? command[key] ?? plain[key] : plain[key] ?? command[key])
        return shifted.map { Stroke(code: $0.code, flags: $0.flags | flags.rawValue) }
    }

    // MARK: Current layout

    private static let cache = OSAllocatedUnfairLock<KeyMap?>(initialState: nil)
    static func current() async -> KeyMap {
        if let map = cache.withLock({ $0 }) { return map }
        return await MainActor.run { load() }
    }
    /// The input source functions accept only the main thread.
    @MainActor private static func load() -> KeyMap {
        watch()
        let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        var map = source.flatMap(read) ?? KeyMap()
        // A layout without Latin letters still has shortcuts on them.
        if map.command["a"] == nil, map.plain["a"] == nil, let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let other = read(latin) {
            map.plain.merge(other.plain) { mine, _ in mine }; map.command.merge(other.command) { mine, _ in mine }
        }
        let result = map
        cache.withLock { $0 = result }
        return result
    }
    @MainActor private static var isWatching = false
    @MainActor private static func watch() {
        guard !isWatching else { return }
        isWatching = true
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"), object: nil, queue: nil) { _ in
            cache.withLock { $0 = nil }
        }
    }
    @MainActor private static func read(_ source: TISInputSource) -> KeyMap? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let type = UInt32(LMGetKbdType())
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            func character(_ code: Int, _ modifiers: Int) -> String? {
                var dead: UInt32 = 0, length = 0, units = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, type, OptionBits(1), &dead, 4, &length, &units)
                guard status == noErr, length > 0, units[0] > 32, units[0] != 127 else { return nil }
                return String(utf16CodeUnits: units, count: length).lowercased()
            }
            var map = KeyMap()
            // The keypad repeats digits and signs on other keys.
            let codes = (0..<128).filter { !(65...92).contains($0) && !Self.named.values.contains(CGKeyCode($0)) }
            for (modifiers, flags) in [(0, CGEventFlags()), (shiftKey, .maskShift), (optionKey, .maskAlternate), (shiftKey | optionKey, [.maskShift, .maskAlternate])] {
                for code in codes {
                    let stroke = Stroke(code: CGKeyCode(code), flags: flags.rawValue)
                    if let text = character(code, modifiers), map.plain[text] == nil { map.plain[text] = stroke }
                    if modifiers & optionKey == 0, let text = character(code, modifiers | cmdKey), map.command[text] == nil { map.command[text] = stroke }
                }
            }
            return map
        }
    }
}
