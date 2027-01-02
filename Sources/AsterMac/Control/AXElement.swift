import ApplicationServices
import AsterFlow
import Foundation

/// A control in another process. `AXUIElement` is an immutable token that Apple has not annotated:
/// it never changes after creation and every call on it is a message, valid from any thread.
struct AXElement: @unchecked Sendable, Hashable {
    let raw: AXUIElement
    init(_ raw: AXUIElement) { self.raw = raw }
    /// Handles are new on every read, so identity is CFEqual, never the pointer.
    static func == (a: Self, b: Self) -> Bool { CFEqual(a.raw, b.raw) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(raw)) }

    static func application(_ pid: pid_t) -> AXElement { .init(AXUIElementCreateApplication(pid)) }
    /// Default for every call of this process: a hung app costs at most this long.
    static func setProcessTimeout(_ seconds: Float) { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds) }

    /// The process behind it: for web content, the page's own. Answered without a message.
    var pid: pid_t { var pid: pid_t = 0; AXUIElementGetPid(raw, &pid); return pid }
    /// Longest wait for an answer, for this handle only.
    func limit(_ seconds: Float) { AXUIElementSetMessagingTimeout(raw, seconds) }

    /// One message for all the attributes.
    func read(_ list: AXAttributes) -> AXReply {
        var out: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(raw, list.array, AXCopyMultipleAttributeOptions(), &out)
        guard error == .success, let values = out as [AnyObject]?, values.count == list.names.count else {
            return AXReply(error: error == .success ? .failure : error, names: list.names, values: [])
        }
        return AXReply(error: .success, names: list.names, values: values)
    }
    func read(_ name: String) -> AXReply {
        var out: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(raw, name as CFString, &out)
        guard let out, error == .success else { return AXReply(error: error, names: [name], values: []) }
        return AXReply(error: .success, names: [name], values: [out])
    }
    func canSet(_ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(raw, name as CFString, &settable) == .success && settable.boolValue
    }
    @discardableResult func set(_ name: String, _ value: CFTypeRef) -> AXError { AXUIElementSetAttributeValue(raw, name as CFString, value) }
    @discardableResult func set(_ name: String, _ value: Bool) -> AXError { set(name, value as CFBoolean) }
    func set(_ name: String, range: CFRange) -> AXError {
        var range = range
        guard let value = AXValueCreate(.cfRange, &range) else { return .failure }
        return set(name, value)
    }
    func text(in range: CFRange) -> String? {
        var range = range, out: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(raw, "AXStringForRange" as CFString, parameter, &out) == .success else { return nil }
        return out as? String
    }
    var actions: [String] {
        var out: CFArray?
        return AXUIElementCopyActionNames(raw, &out) == .success ? out as? [String] ?? [] : []
    }
    func element(at point: UIPoint) -> AXElement? {
        var out: AXUIElement?
        return AXUIElementCopyElementAtPosition(raw, Float(point.x), Float(point.y), &out) == .success ? out.map(AXElement.init) : nil
    }
}

/// A fixed list of attribute names, kept as a CFArray so that reading it allocates nothing.
/// The array is immutable and holds only strings.
struct AXAttributes: @unchecked Sendable {
    let names: [String]
    let array: CFArray
    init(_ names: [String]) { self.names = names; array = names as CFArray }
    static func + (a: Self, b: Self) -> Self { .init(a.names + b.names) }
}

/// The answer to one batched read. A missing attribute reads as nil; a failed message sets `error`.
struct AXReply {
    let error: AXError
    let names: [String]
    let values: [AnyObject]

    subscript(name: String) -> AnyObject? {
        guard !values.isEmpty, let index = names.firstIndex(of: name) else { return nil }
        let value = values[index]
        if value is NSNull { return nil }
        if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
        return value
    }
    /// The attribute exists but could not be read: its value is unknown, which is not the same as absent.
    func isUnknown(_ name: String) -> Bool {
        guard let index = names.firstIndex(of: name), values.indices.contains(index) else { return true }
        guard CFGetTypeID(values[index]) == AXValueGetTypeID(), AXValueGetType(values[index] as! AXValue) == .axError else { return false }
        var error = AXError.success
        AXValueGetValue(values[index] as! AXValue, .axError, &error)
        return error != .noValue && error != .attributeUnsupported
    }
    func string(_ name: String) -> String { AXReply.text(self[name]) }
    func bool(_ name: String) -> Bool? { (self[name] as? NSNumber)?.boolValue }
    func number(_ name: String) -> Double? { (self[name] as? NSNumber)?.doubleValue }
    func element(_ name: String) -> AXElement? {
        guard let value = self[name], CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }
    func elements(_ name: String) -> [AXElement]? { (self[name] as? [AXUIElement])?.map(AXElement.init) }
    func range(_ name: String) -> CFRange? {
        var range = CFRange()
        guard let value = self[name], CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }
    /// From AXPosition and AXSize; nil when the element has no geometry.
    var frame: UIRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = self["AXPosition"], let s = self["AXSize"], CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return UIRect(x: point.x, y: point.y, width: size.width, height: size.height)
    }

    static func text(_ value: AnyObject?) -> String {
        switch value {
        case let text as String: AXText.clean(text)
        case let text as NSAttributedString: AXText.clean(text.string)
        case let number as NSNumber: number.stringValue
        case let url as URL: url.absoluteString
        default: ""
        }
    }
}

enum AXText {
    /// Longest text kept in a snapshot. Whole documents are read only to verify an edit.
    static let limit = 4000
    /// Direction marks are invisible and break comparisons: Calculator shows "\u{200E}56".
    static func clean(_ text: String) -> String {
        guard text.utf8.contains(0xE2) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !isDirectionMark($0.value) }))
    }
    private static func isDirectionMark(_ v: UInt32) -> Bool { v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) }
    static func short(_ text: String, _ count: Int = AXText.limit) -> String { text.utf16.count <= count ? text : String(text.prefix(count)) }
    /// What a person means by "the same name": case, accents, spaces and a final ellipsis do not count.
    static func key(_ text: String) -> String {
        var key = clean(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines)
        while key.hasSuffix("…") || key.hasSuffix(".") { key.removeLast() }
        return key.trimmingCharacters(in: .whitespaces)
    }
    /// Whether a field now holds what was written; editors normalise line ends.
    static func same(_ a: String, _ b: String) -> Bool {
        func plain(_ s: String) -> String { clean(s).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return plain(a) == plain(b)
    }
}

/// Why an app could not be read.
enum AXFault: Error, Equatable {
    /// The control no longer exists.
    case gone
    /// The app did not answer in time.
    case unresponsive
    /// The person has not allowed Aster to control this app.
    case notAllowed
    init?(_ error: AXError) {
        switch error {
        case .success: return nil
        case .invalidUIElement: self = .gone
        case .cannotComplete: self = .unresponsive
        case .apiDisabled: self = .notAllowed
        default: return nil
        }
    }
}
