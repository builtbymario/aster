// swift-tools-version:6.2
import PackageDescription

// The core (AsterKit … AsterPulse and the `aster` command) has no Apple-only imports and no
// third-party dependencies: it builds and is tested on Linux and macOS. The Mac layer and the
// app exist only on macOS.
let strict: [SwiftSetting] = [.swiftLanguageMode(.v6)]

var targets: [Target] = [
    .systemLibrary(name: "CSQLite", path: "Sources/CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
    .target(name: "AsterKit", swiftSettings: strict),
    .target(name: "AsterStore", dependencies: ["AsterKit", "CSQLite"], swiftSettings: strict),
    .target(name: "AsterPolicy", dependencies: ["AsterKit"], swiftSettings: strict),
    .target(name: "AsterAI", dependencies: ["AsterKit"], resources: [.process("Resources")], swiftSettings: strict),
    .target(name: "AsterFlow", dependencies: ["AsterKit", "AsterPolicy"], swiftSettings: strict),
    .target(name: "AsterAgent", dependencies: ["AsterKit", "AsterPolicy"], swiftSettings: strict),
    .target(name: "AsterPulse", dependencies: ["AsterKit", "AsterPolicy", "AsterAgent"], swiftSettings: strict),
    .executableTarget(name: "AsterCLI", dependencies: ["AsterKit", "AsterStore", "AsterPolicy", "AsterAI", "AsterFlow", "AsterAgent", "AsterPulse"], swiftSettings: strict),
    .testTarget(name: "AsterKitTests", dependencies: ["AsterKit"], swiftSettings: strict),
    .testTarget(name: "AsterStoreTests", dependencies: ["AsterStore"], resources: [.copy("Fixtures")], swiftSettings: strict),
    .testTarget(name: "AsterPolicyTests", dependencies: ["AsterAI", "AsterPolicy", "AsterStore"], swiftSettings: strict),
    .testTarget(name: "AsterAITests", dependencies: ["AsterAI"], resources: [.copy("Fixtures")], swiftSettings: strict),
    .testTarget(name: "AsterFlowTests", dependencies: ["AsterFlow"], swiftSettings: strict),
    .testTarget(name: "AsterAgentTests", dependencies: ["AsterAgent"], swiftSettings: strict),
    .testTarget(name: "AsterPulseTests", dependencies: ["AsterPulse"], swiftSettings: strict),
]

var products: [Product] = [.executable(name: "aster", targets: ["AsterCLI"])]

#if os(macOS)
products.append(.executable(name: "AsterApp", targets: ["AsterApp"]))
targets += [
    .target(name: "AsterMac", dependencies: ["AsterKit", "AsterPolicy", "AsterFlow", "AsterAgent", "AsterPulse"], swiftSettings: strict),
    .executableTarget(
        name: "AsterApp",
        dependencies: ["AsterKit", "AsterStore", "AsterPolicy", "AsterAI", "AsterFlow", "AsterAgent", "AsterPulse", "AsterMac"],
        resources: [.process("Resources")],
        swiftSettings: strict + [.defaultIsolation(MainActor.self)]
    ),
    .testTarget(name: "AsterMacTests", dependencies: ["AsterMac"], swiftSettings: strict),
    .testTarget(name: "AsterAppTests", dependencies: ["AsterApp"], swiftSettings: strict + [.defaultIsolation(MainActor.self)]),
]
#endif

// ASTER_SCOPE=mac builds only the Mac layer and what it needs, for its own CI job.
if Context.environment["ASTER_SCOPE"] == "mac" {
    products = []
    targets.removeAll { !["AsterKit", "AsterPolicy", "AsterFlow", "AsterAgent", "AsterPulse", "AsterMac", "AsterMacTests"].contains($0.name) }
}

let package = Package(
    name: "Aster",
    defaultLocalization: "es",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
