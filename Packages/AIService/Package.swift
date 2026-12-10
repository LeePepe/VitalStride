// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIService",
    platforms: [.iOS("26.0"), .macOS("26.0"), .watchOS("26.0")],
    products: [
        .library(name: "AIService", targets: ["AIService"]),
    ],
    dependencies: [
        .package(path: "../MicroRSIKit"),
    ],
    targets: [
        .target(
            name: "AIService",
            dependencies: [
                .product(name: "MicroRSIKit", package: "MicroRSIKit"),
            ]
        ),
        .testTarget(
            name: "AIServiceTests",
            dependencies: [
                "AIService",
                .product(name: "MicroRSIKit", package: "MicroRSIKit"),
            ],
            exclude: ["Fixtures"]
        ),
    ]
)
