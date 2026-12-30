// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KaraokeCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "KaraokeCore", targets: ["KaraokeCore"])],
    targets: [
        .target(name: "KaraokeCore"),
        .testTarget(name: "KaraokeCoreTests", dependencies: ["KaraokeCore"], resources: [.copy("Fixtures")]),
    ]
)
