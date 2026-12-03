// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AnythingE2E",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "..")
    ],
    targets: [
        .target(
            name: "E2ETestSupport",
            dependencies: [
                .product(name: "AnythingCore", package: "Anything"),
                .product(name: "AnythingUI", package: "Anything")
            ]
        ),
        .testTarget(
            name: "Tier1FeatureTests",
            dependencies: [
                "E2ETestSupport",
                .product(name: "AnythingCore", package: "Anything"),
                .product(name: "AnythingUI", package: "Anything")
            ]
        ),
        .testTarget(
            name: "Tier2BoundaryTests",
            dependencies: [
                "E2ETestSupport",
                .product(name: "AnythingCore", package: "Anything"),
                .product(name: "AnythingUI", package: "Anything")
            ]
        ),
        .testTarget(
            name: "Tier3CombinationTests",
            dependencies: [
                "E2ETestSupport",
                .product(name: "AnythingCore", package: "Anything"),
                .product(name: "AnythingUI", package: "Anything")
            ]
        ),
        .testTarget(
            name: "Tier4ScenarioTests",
            dependencies: [
                "E2ETestSupport",
                .product(name: "AnythingCore", package: "Anything"),
                .product(name: "AnythingUI", package: "Anything")
            ]
        )
    ]
)
