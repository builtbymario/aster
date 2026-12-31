import AppKit
import ApplicationServices
print("trusted", AXIsProcessTrusted(), "screen", CGPreflightScreenCaptureAccess(), "post", CGPreflightPostEventAccess())
print("screens", NSScreen.screens.map { "\($0.frame) scale \($0.backingScaleFactor) inset \($0.safeAreaInsets.top)" })
let url = URL(fileURLWithPath: "/System/Applications/Calculator.app")
let done = DispatchSemaphore(value: 0)
var pid: pid_t = 0
NSWorkspace.shared.openApplication(at: url, configuration: .init()) { app, error in pid = app?.processIdentifier ?? 0; print("open", pid, error as Any); done.signal() }
done.wait(); Thread.sleep(forTimeInterval: 3)
let app = AXUIElementCreateApplication(pid)
func attr(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; let r = AXUIElementCopyAttributeValue(e, n as CFString, &v); return r == .success ? v : nil }
var count = 0
func walk(_ e: AXUIElement, _ d: Int) {
    count += 1
    if count < 45 { print(String(repeating: " ", count: d), attr(e, "AXRole") ?? "-" as AnyObject, attr(e, "AXTitle") ?? "" as AnyObject, attr(e, "AXDescription") ?? "" as AnyObject, attr(e, "AXIdentifier") ?? "" as AnyObject) }
    for c in (attr(e, "AXChildren") as? [AXUIElement] ?? []) where d < 12 { walk(c, d + 1) }
}
let t = Date(); if let w = attr(app, "AXWindows") as? [AXUIElement] { w.forEach { walk($0, 0) } }
print("nodes", count, "ms", Date().timeIntervalSince(t) * 1000)
