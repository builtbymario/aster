import AppKit
import AsterKit
@preconcurrency import Carbon.HIToolbox
import Foundation

/// A shortcut that works in every app: a physical key and its modifiers.
public struct HotKey: Sendable, Codable, Hashable {
    public struct Modifiers: OptionSet, Sendable, Codable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2), control = Modifiers(rawValue: 4), shift = Modifiers(rawValue: 8)
    }
    /// The virtual key code, the same on every layout.
    public var code: UInt16
    public var modifiers: Modifiers
    public init(code: UInt16, modifiers: Modifiers) { self.code = code; self.modifiers = modifiers }
    /// ⌥ Space.
    public static let standard = HotKey(code: 49, modifiers: .option)

    /// From a key pressed in Settings. nil for one that would get in the way of typing.
    @MainActor public init?(_ event: NSEvent) {
        var modifiers: Modifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        self.init(code: event.keyCode, modifiers: modifiers)
        guard isUsable else { return nil }
    }
    private static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    /// A letter alone, or with Shift, is typing.
    var isUsable: Bool { !modifiers.isDisjoint(with: [.command, .control, .option]) || Self.functionKeys.contains(code) }

    var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        return UInt32(flags)
    }

    private static let names: [UInt16: String] = [49: "Espacio", 36: "↩", 48: "⇥", 53: "⎋", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
                                                  98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"]
    /// As macOS writes it: "⌥Espacio", "⇧⌘K".
    @MainActor public var title: String {
        let signs = [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { modifiers.contains($0.0) }.map(\.1).joined()
        return signs + (Self.names[code].map { L($0) } ?? Self.letter(code) ?? LF("tecla %@", "\(code)"))
    }
    /// What the key writes on the keyboard in use.
    @MainActor private static func letter(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var dead: UInt32 = 0, length = 0, units = [UniChar](repeating: 0, count: 4)
            guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &units) == noErr, length > 0, units[0] > 32 else { return nil }
            return String(utf16CodeUnits: units, count: length).uppercased()
        }
    }
}

/// Shortcuts that work in any app, through Carbon: the only way that needs no Accessibility
/// permission and does not see the rest of what the person types.
@MainActor public final class HotKeys {
    private struct Entry { var key: HotKey; var reference: EventHotKeyRef; var detector = HoldDetector(); var action: (HotKeyPress) -> Void }
    private var entries: [UInt32: Entry] = [:]
    private var numbers: [String: UInt32] = [:]
    private var last: UInt32 = 0
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x4153_5452

    public init() {}

    /// Sets the key of an action, in place of the one it had. When macOS or Aster already uses it, it
    /// throws and the earlier key keeps working.
    public func register(_ name: String, _ key: HotKey, action: @escaping (HotKeyPress) -> Void) throws {
        if let number = numbers[name], entries[number]?.key == key { entries[number]?.action = action; return }
        guard key.isUsable else { throw AsterError(.invalidInput, L("Añade ⌘, ⌥ o ⌃ al atajo.")) }
        guard !entries.contains(where: { $0.value.key == key && $0.key != numbers[name] }) else { throw AsterError(.invalidInput, LF("%@ ya hace otra cosa en Aster. Elige otro atajo.", key.title)) }
        guard !Self.isUsedByMacOS(key) else { throw AsterError(.invalidInput, LF("macOS ya usa %@. Elige otro atajo o quítalo en Ajustes del Sistema → Teclado → Funciones rápidas.", key.title)) }
        try listen()
        last += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.code), key.carbonModifiers, EventHotKeyID(signature: Self.signature, id: last), GetEventDispatcherTarget(), 0, &reference)
        guard status == noErr, let reference else { throw AsterError(.invalidInput, LF("Otra app ya usa %@. Elige otro atajo.", key.title)) }
        unregister(name)
        numbers[name] = last; entries[last] = Entry(key: key, reference: reference, action: action)
    }
    public func unregister(_ name: String) {
        guard let number = numbers.removeValue(forKey: name), let entry = entries.removeValue(forKey: number) else { return }
        UnregisterEventHotKey(entry.reference)
    }
    public func key(of name: String) -> HotKey? { numbers[name].flatMap { entries[$0]?.key } }

    /// The shortcuts of Mission Control, Spotlight, screenshots… that are switched on.
    static func isUsedByMacOS(_ key: HotKey) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        let mask = cmdKey | optionKey | controlKey | shiftKey
        return entries.contains { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true, let code = entry[kHISymbolicHotKeyCode as String] as? Int, let flags = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            return code == Int(key.code) && UInt32(flags & mask) == key.carbonModifiers
        }
    }

    // MARK: Events

    private func listen() throws {
        guard handler == nil else { return }
        let types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)), EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        // Unretained: this object lives as long as the app, and `deinit` could not run before the handler is removed.
        let status = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let event, let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed), number = id.id, signature = id.signature
            let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            // Carbon delivers its events on the main thread.
            return MainActor.assumeIsolated { signature == HotKeys.signature && keys.received(number, isDown: isDown) ? noErr : OSStatus(eventNotHandledErr) }
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw AsterError(.internalError, L("macOS no permite registrar atajos ahora. Reinicia Aster.")) }
    }
    private func received(_ number: UInt32, isDown: Bool) -> Bool {
        guard var entry = entries[number] else { return false }
        let press = isDown ? entry.detector.down() : entry.detector.up()
        entries[number] = entry
        guard let press else { return true }
        if press == .pressed { wait(number, entry.detector.press) }
        entry.action(press)
        return true
    }
    private func wait(_ number: UInt32, _ press: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: HoldDetector.threshold)
            guard let self, let held = self.entries[number]?.detector.waited(for: press) else { return }
            self.entries[number]?.action(held)
        }
    }
}
