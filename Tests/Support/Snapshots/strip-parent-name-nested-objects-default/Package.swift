// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "strip-parent-name-nested-objects-default",
    platforms: [.iOS(.v13), .macCatalyst(.v13), .macOS(.v10_15), .watchOS(.v6), .tvOS(.v13)],
    products: [
        .library(name: "strip-parent-name-nested-objects-default", targets: ["strip-parent-name-nested-objects-default"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jfd02/swift-typed-api", revision: "ca78b3aaa136d7ad19f7225b13e9051235d919cd")
    ],
    targets: [
        .target(name: "strip-parent-name-nested-objects-default", dependencies: [
            .product(name: "TypedAPI", package: "swift-typed-api")
        ], path: "Sources")
    ]
)