// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ratehdr-swift",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .watchOS(.v9), .visionOS(.v1)],
    products: [
        .library(name: "RateHdr", targets: ["RateHdr"]),
        .library(name: "RateHdrURLSession", targets: ["RateHdrURLSession"]),
    ],
    targets: [
        .target(name: "RateHdr"),
        .target(name: "RateHdrURLSession", dependencies: ["RateHdr"]),
        .testTarget(name: "RateHdrTests", dependencies: ["RateHdr"]),
        .testTarget(name: "RateHdrURLSessionTests", dependencies: ["RateHdrURLSession"]),
    ],
    swiftLanguageModes: [.v6]
)
