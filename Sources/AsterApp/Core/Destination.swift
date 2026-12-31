import Foundation

/// What the content area shows.
nonisolated enum Destination: Hashable, Codable, Sendable {
    case today, responsibilities, activity, search
    case conversation(UUID)
    case project(UUID)
}

/// The pages of Settings, to open one directly.
nonisolated enum SettingsPane: String, CaseIterable, Sendable { case general, models, lumi, estela, voice, privacy, connectors, iphone, company }

/// Switches read once from the command line.
nonisolated struct LaunchOptions: Sendable {
    /// Sample workspace in memory; nothing on disk, no network.
    var demo = false
    /// Saves a picture of every main screen in this folder and quits.
    var shots: String?
    var language: String?
    init(_ arguments: [String] = CommandLine.arguments) {
        func value(after flag: String) -> String? { arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } }
        shots = value(after: "--shots")
        language = value(after: "--language")
        demo = arguments.contains("--demo") || shots != nil
    }
}
