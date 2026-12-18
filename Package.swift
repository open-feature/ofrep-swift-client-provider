// swift-tools-version: 5.5
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "OFREPClientProvider",
    platforms: [
        .iOS(.v15),
        .tvOS(.v15),
        .macOS(.v12),
        .watchOS("9.0"),
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "OFREPClientProvider",
            targets: ["OFREPClientProvider"]),
    ],
    dependencies: [
        .package(url: "https://github.com/open-feature/swift-sdk.git", .upToNextMinor(from: "0.7.1")),
        .package(url: "https://github.com/launchdarkly/swift-eventsource.git", .upToNextMajor(from: "3.4.0"))
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "OFREPClientProvider",
            dependencies: [
                .product(name: "OpenFeature", package: "swift-sdk"),
                .product(name: "LDSwiftEventSource", package: "swift-eventsource")
            ]
        ),
        .testTarget(
            name: "OFREPClientProviderTests",
            dependencies: [
                "OFREPClientProvider",
                .product(name: "LDSwiftEventSource", package: "swift-eventsource")
            ]
        ),
    ]
)
