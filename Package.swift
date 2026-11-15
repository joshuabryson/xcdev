// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "xcdev",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "xcd", targets: ["xcd"]),
        .library(name: "XcdevKit", targets: ["XcdevKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.8.2"),
        .package(url: "https://github.com/jpsim/Yams", from: "6.2.2"),
    ],
    targets: [
        .target(
            name: "XcdevKit",
            dependencies: [.product(name: "Yams", package: "Yams")],
            exclude: ["UIRunner/Project", "SimDriver/UPSTREAM.md"],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .executableTarget(
            name: "xcd",
            dependencies: [
                "XcdevKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(
            name: "XcdevTestSupport",
            dependencies: ["XcdevKit", "XcdevTestEnvironment"],
            path: "Tests/XcdevTestSupport"
        ),
        .target(
            name: "XcdevTestEnvironment",
            path: "Tests/XcdevTestEnvironment"
        ),
        .testTarget(
            name: "XcdevKitTests",
            dependencies: ["XcdevKit", "XcdevTestSupport"],
            resources: [.copy("Fixtures")],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .testTarget(
            name: "IntegrationTests",
            dependencies: ["XcdevKit", "XcdevTestSupport"],
            // The saved runner trees are read from the source tree by path, not from a bundle.
            exclude: ["RunnerTrees"]
        ),
    ]
)
