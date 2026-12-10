// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MicroRSIKit",
    platforms: [.iOS("26.0"), .macOS("26.0"), .watchOS("26.0")],
    products: [
        .library(name: "MicroRSIKit", targets: ["MicroRSIKit"]),
    ],
    targets: [
        .target(
            name: "MicroRSIKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MicroRSIKitTests",
            dependencies: ["MicroRSIKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
