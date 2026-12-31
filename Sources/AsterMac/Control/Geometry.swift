import AppKit
import AsterFlow

extension UIRect {
    init(_ rect: CGRect) { self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height) }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var isEmpty: Bool { width <= 0 || height <= 0 }
    func intersects(_ other: UIRect) -> Bool { x < other.x + other.width && other.x < x + width && y < other.y + other.height && other.y < y + height }
    func intersection(_ other: UIRect) -> UIRect {
        let left = max(x, other.x), top = max(y, other.y)
        return UIRect(x: left, y: top, width: max(0, min(x + width, other.x + other.width) - left), height: max(0, min(y + height, other.y + other.height) - top))
    }
    func moved(_ dx: Double, _ dy: Double) -> UIRect { UIRect(x: x + dx, y: y + dy, width: width, height: height) }
}

/// The screens and the two coordinate systems of the Mac. Everything in `DesktopDriver` uses points
/// from the top left of the main screen; AppKit windows use points from its bottom left.
public struct ScreenGeometry: Sendable, Hashable {
    public struct Display: Sendable, Hashable, Identifiable {
        public var id: UInt32
        public var frame: UIRect
        /// Pixels per point.
        public var scale: Double
    }
    /// The main screen first.
    public var displays: [Display]
    public init(displays: [Display]) { self.displays = displays }

    /// The current screens. Cheap; ask again after `NSApplication.didChangeScreenParametersNotification`.
    public static func current() -> ScreenGeometry {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return .init(displays: []) }
        let main = CGMainDisplayID()
        let sorted = ids.prefix(Int(count)).sorted { a, b in a == main && b != main }
        return .init(displays: sorted.map { id in
            let frame = CGDisplayBounds(id)
            let scale = CGDisplayCopyDisplayMode(id).map { $0.width > 0 ? Double($0.pixelWidth) / Double($0.width) : 1 } ?? 1
            return Display(id: id, frame: UIRect(frame), scale: scale)
        })
    }
    /// For an overlay window: the same rectangle in AppKit coordinates.
    public func cocoa(_ rect: UIRect) -> CGRect { CGRect(x: rect.x, y: mainHeight - rect.y - rect.height, width: rect.width, height: rect.height) }
    public func screen(_ rect: CGRect) -> UIRect { UIRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height) }
    /// The display showing most of the rectangle.
    public func display(for rect: UIRect) -> Display? {
        let best = displays.max { area($0, rect) < area($1, rect) }
        return best.flatMap { area($0, rect) > 0 ? $0 : displays.first }
    }
    private var mainHeight: Double { displays.first?.frame.height ?? 0 }
    private func area(_ display: Display, _ rect: UIRect) -> Double { let shared = display.frame.intersection(rect); return shared.width * shared.height }
}

/// Puts the children of one control in the order a person reads them.
enum ReadingOrder {
    /// Rows from top to bottom, and inside a row from left to right. Boxes that share more than half
    /// their height are in the same row.
    static func sorted(_ frames: [UIRect]) -> [Int] {
        let vertical = frames.indices.sorted { (frames[$0].y, $0) < (frames[$1].y, $1) }
        var result: [Int] = [], row: [Int] = []; result.reserveCapacity(frames.count)
        var top = 0.0, bottom = 0.0
        func close() { result += row.sorted { (frames[$0].x, $0) < (frames[$1].x, $1) }; row.removeAll(keepingCapacity: true) }
        for index in vertical {
            let frame = frames[index]
            let shared = min(bottom, frame.y + frame.height) - max(top, frame.y)
            if !row.isEmpty, shared <= 0.5 * min(bottom - top, frame.height) { close() }
            if row.isEmpty { top = frame.y; bottom = frame.y + frame.height }
            row.append(index)
        }
        close()
        return result
    }
}
