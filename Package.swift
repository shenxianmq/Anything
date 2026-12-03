// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Anything",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AnythingCore", targets: ["AnythingCore"]),
        .library(name: "AnythingUI", targets: ["AnythingUI"]),
        .executable(name: "Anything", targets: ["Anything"])
    ],
    targets: [
        .target(
            name: "AnythingCore",
            linkerSettings: [
                .linkedFramework("PDFKit")
            ]
        ),
        .target(
            name: "AnythingUI",
            dependencies: ["AnythingCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "Anything",
            dependencies: ["AnythingCore", "AnythingUI"],
            path: "Sources/Anything"
        ),
        .testTarget(
            name: "AnythingCoreTests",
            dependencies: ["AnythingCore"]
        ),
        .testTarget(
            name: "AnythingUITests",
            dependencies: ["AnythingUI", "AnythingCore"]
        ),
        .testTarget(
            name: "AnythingBenchmarkTests",
            dependencies: ["AnythingCore"]
        )
    ]
)
