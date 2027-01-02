// The smallest SwiftUI app with a split window. CI launches it beside Aster: the time it takes is what macOS
// needs on that Mac, whatever the app, and the difference is Aster's own.
import Darwin
import Foundation
import SwiftUI

@main struct EmptyApp: App {
    var body: some Scene {
        Window("Empty", id: "main") {
            NavigationSplitView { List { Text(verbatim: "One") } } detail: { Text(verbatim: "Empty") }
                .frame(minWidth: 760, minHeight: 520).onAppear(perform: report)
        }
        .defaultSize(width: 1080, height: 720)
    }
    private func report() {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return }
        let start = info.kp_proc.p_un.__p_starttime
        let seconds = Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000
        FileHandle.standardError.write(Data("launch-to-window-ms \(Int(seconds * 1000))\n".utf8))
    }
}
