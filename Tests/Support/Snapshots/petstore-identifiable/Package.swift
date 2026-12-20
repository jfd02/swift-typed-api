// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "petstore-identifiable",
    platforms: [.iOS(.v13), .macCatalyst(.v13), .macOS(.v10_15), .watchOS(.v6), .tvOS(.v13)],
    products: [
        .library(name: "petstore-identifiable", targets: ["petstore-identifiable"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jfd02/swift-typed-api", revision: "db40296454263526d5347392678349ea0b78179f")
    ],
    targets: [
        .target(name: "petstore-identifiable", dependencies: [
            .product(name: "TypedAPI", package: "swift-typed-api")
        ], path: "Sources")
    ]
)