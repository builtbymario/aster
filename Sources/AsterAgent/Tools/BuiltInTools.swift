import AsterKit
import Foundation

/// The tools Aster has on every platform.
public struct BuiltInTools: ToolProviding {
    private let fixed: [any AgentTool]
    private let web: WebTools?
    private let search: @Sendable () async -> (any WebSearchProvider)?

    /// - Parameters:
    ///   - search: the search service to offer now, or nil when the model has its own or none is set up.
    ///   - readers, exporters: more file formats by lowercase extension, such as "pdf" on the Mac.
    public init(store: any WorkspaceStore, files: FileAccess, web: WebAccess?, search: @escaping @Sendable () async -> (any WebSearchProvider)? = { nil },
                readers: [String: DocumentReader] = [:], exporters: [String: DocumentExporter] = [:],
                managed: @escaping @Sendable () async -> ManagedPolicy = { ManagedPolicy() }, zone: TimeZone = .current, now: @escaping @Sendable () -> Date = { Date() }) {
        let groups: [[any AgentTool]] = [WorkspaceTools(store: store, managed: managed, zone: zone).tools, FileTools(access: files, readers: readers).tools, SpreadsheetTools(access: files).tools,
                                         DocumentTools(access: files, exporters: exporters).tools, BasicTools(now: now, zone: zone).tools]
        fixed = groups.flatMap { $0 }
        self.web = web.map { WebTools(access: $0, readers: readers) }
        self.search = search
    }
    public func tools() async -> [any AgentTool] {
        guard var web else { return fixed }
        web.search = await search()
        return fixed + web.tools
    }
}
