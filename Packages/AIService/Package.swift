// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIService",
    platforms: [.iOS("26.0"), .macOS("26.0"), .watchOS("26.0")],
    products: [
        .library(name: "AIService", targets: ["AIService"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/LeePepe/shared-swift-kits.git",
            revision: "f8cc358a3e594369e3a66833673a99414d3f05df"
        ),
    ],
    targets: [
        .target(
            name: "AIService",
            dependencies: [
                .product(name: "MicroRSIKit", package: "shared-swift-kits"),
            ]
        ),
        .testTarget(
            name: "AIServiceTests",
            dependencies: [
                "AIService",
                .product(name: "MicroRSIKit", package: "shared-swift-kits"),
            ],
            exclude: ["Fixtures"]
        ),
    ]
)
