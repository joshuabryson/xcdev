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
        .package(url: "https://github.com/grpc/grpc-swift-2", from: "2.4.4"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport", from: "2.13.2"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf", from: "2.5.0"),
        .package(url: "https://github.com/apple/swift-protobuf", from: "1.41.0"),
    ],
    targets: [
        .target(
            name: "XcdevKit",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCNIOTransportHTTP2", package: "grpc-swift-nio-transport"),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            exclude: ["UIRunner/Project", "SimDriver/UPSTREAM.md", "Idb/idb.proto", "Idb/UPSTREAM.md"],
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
            dependencies: [
                "XcdevKit", "XcdevTestSupport",
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCInProcessTransport", package: "grpc-swift-2"),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            resources: [.copy("Fixtures")],
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        .testTarget(
            name: "IntegrationTests",
            dependencies: [
                "XcdevKit", "XcdevTestSupport",
                // The idb tests connect to idb's companion with a client of their own.
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCNIOTransportHTTP2", package: "grpc-swift-nio-transport"),
            ],
            // The saved runner trees are read from the source tree by path, not from a bundle.
            exclude: ["RunnerTrees"]
        ),
    ]
)
