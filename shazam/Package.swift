// swift-tools-version: 6.2
import PackageDescription
import Foundation

// Hosted builds use only the checked-out library and need no SekaiKit provider.
let libraryOnly = ProcessInfo.processInfo.environment["SHAZAM_LIBRARY_ONLY"] == "true"
let sekaiKitPath = ProcessInfo.processInfo.environment["SEKAIKIT_PATH"] ?? "../../SekaiKit"

let package = Package(
    name: "SekaiShazam",
    platforms: [.macOS(.v15)],
    dependencies: libraryOnly ? [] : [.package(name: "SekaiKit", path: sekaiKitPath)],
    targets: [
        .executableTarget(name: "Matcher", dependencies: libraryOnly ? [] : [
            .product(name: "SekaiKit", package: "SekaiKit")
        ]),
        .testTarget(name: "MatcherTests", dependencies: ["Matcher"])
    ],
    swiftLanguageModes: [.v5]
)
