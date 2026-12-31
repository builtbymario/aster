import Foundation

/// Finds a module's resources in every place they can be. SwiftPM's `Bundle.module` looks beside the
/// executable or in the build folder of the machine that compiled it, so it traps inside Aster.app.
public enum ResourceLocator {
    /// `module` is the target's name: "AsterAI".
    public static func url(_ file: String, in module: String) -> URL? {
        let name = "Aster_" + module
        let direct = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent(),
                      // Contents/Helpers/aster finds the app's resources.
                      Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")].compactMap { $0 }
        if let found = find(file, bundle: name, in: direct) { return found }
        // Under `swift test` the main bundle is the test runner; the resources sit next to the test bundle.
        // Asked last: on Linux, listing the bundles while another thread loads one can crash.
        return find(file, bundle: name, in: Bundle.allBundles.map { $0.bundleURL.deletingLastPathComponent() })
    }
    private static func find(_ file: String, bundle name: String, in places: [URL]) -> URL? {
        for place in places {
            for ending in [".bundle", ".resources"] {
                let bundle = place.appendingPathComponent(name + ending)
                for candidate in [bundle.appendingPathComponent(file), bundle.appendingPathComponent("Contents/Resources").appendingPathComponent(file)] where FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        return nil
    }
}
