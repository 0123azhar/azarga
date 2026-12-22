// swift-tools-version:6.0
import PackageDescription

// The SwilChain framework is its own package (github.com/0123azhar/swilchain-public, studio/FRAMEWORK.md step 14).
// Studio pins its release (Package.resolved is tracked). SWILCHAIN_PATH=<checkout> builds against a local checkout instead,
// for developing both together; a relative path is relative to this folder. SwiftPM names a local package after its folder,
// so the products come from that name (`swilchain`, `swilchain-public` or any other). check.sh local sets it for one run only.
let frameworkLibraries = ["SwilChainCore", "SwilChainStore", "SwilChainTrace", "SwilChainBackends", "SwilChainTools", "SwilChainHTTP",
                          "SwilChainMCP", "SwilChainEmbed", "SwilChainRAG", "SwilChainMemory", "SwilChainAgents", "SwilChainA2A"]
let swilchainPath = Context.environment["SWILCHAIN_PATH"] ?? ""
let swilchainIdentity = swilchainPath.isEmpty ? "swilchain-public" : (swilchainPath.split(separator: "/").last.map { $0.lowercased() } ?? "swilchain")

// check.sh sets STUDIO_STRICT=1: a warning in Studio's own code is then an error. Other builds only show it, so an Xcode with new
// warnings can still build and install the app.
let strict: [SwiftSetting] = Context.environment["STUDIO_STRICT"] == "1" ? [.unsafeFlags(["-warnings-as-errors"])] : []

let package = Package(
    name: "Studio",
    platforms: [.macOS(.v14)],
    dependencies: [
        swilchainPath.isEmpty ? .package(url: "https://github.com/0123azhar/swilchain-public.git", exact: "0.4.1") : .package(path: swilchainPath),
    ],
    targets: [
        .target(name: "StudioCore", dependencies: frameworkLibraries.map { .product(name: $0, package: swilchainIdentity) }, swiftSettings: strict),
        .executableTarget(name: "studio", dependencies: ["StudioCore"], swiftSettings: strict),
        .executableTarget(name: "StudioApp", dependencies: ["StudioCore"], swiftSettings: strict),
        .testTarget(name: "StudioCoreTests", dependencies: ["StudioCore"], swiftSettings: strict),
    ],
    swiftLanguageModes: [.v5]
)
