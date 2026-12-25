// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "ExecutableTests",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "t_executable", targets: ["ExecutableTests"]),
        .executable(name: "t_executable_frame", targets: ["ExecutableFrameTests"]),
        .executable(name: "t_executable_flows", targets: ["ExecutableTestFlows"]),
    ],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/lco-langs/Frame.git", branch: "master"),
        .package(url: "https://github.com/swift-tooling/Testing.git", branch: "master"),
        .package(url: "https://github.com/swift-tooling/TestFlows.git", branch: "master"),
        .package(url: "https://github.com/swift-dist/Distribution.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/IO.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Readers.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Writers.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Processes.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Primitives.git", branch: "master"),
    ],
    targets: [
        .executableTarget(
            name: "ExecutableTests",
            dependencies: [
                .product(name: "Executable", package: "Executable"),
                .product(name: "ExecutableLegacy", package: "Executable"),
                .product(name: "Testing", package: "Testing"),
            ]
        ),
        .executableTarget(
            name: "ExecutableFrameTests",
            dependencies: [
                .product(name: "Executable", package: "Executable"),
                .product(name: "Frame", package: "Frame"),
                .product(name: "Roots", package: "Frame"),
                .product(name: "Testing", package: "Testing"),
            ]
        ),
        .executableTarget(
            name: "ExecutableTestFlows",
            dependencies: [
                .product(name: "Executable", package: "Executable"),
                .product(name: "ExecutableLegacy", package: "Executable"),
                .product(name: "TestFlows", package: "TestFlows"),
                .product(name: "Distribution", package: "Distribution"),
                .product(name: "IO", package: "IO"),
                .product(name: "Readers", package: "Readers"),
                .product(name: "Writers", package: "Writers"),
                .product(name: "Processes", package: "Processes"),
                .product(name: "Primitives", package: "Primitives"),
            ]
        ),
    ]
)
