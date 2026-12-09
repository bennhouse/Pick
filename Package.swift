// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Pick",
    platforms: [.macOS(.v15)],
    targets: [
        // Data and file-system layer: indexing, preview extraction, cache, tags, XMP, batch actions.
        // No SwiftUI or AppKit in here.
        .target(name: "PickCore", path: "Sources/PickCore"),
        .executableTarget(name: "Pick", dependencies: ["PickCore"], path: "Sources/Pick"),
    ],
    swiftLanguageModes: [.v5]
)
