// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "petstore-SPM-imports-linux",
    platforms: [.iOS(.v13), .macCatalyst(.v13), .macOS(.v10_15), .watchOS(.v6), .tvOS(.v13)],
    products: [
        .library(name: "petstore-SPM-imports-linux", targets: ["petstore-SPM-imports-linux"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log", branch: "main"),
        .package(url: "https://github.com/apple/swift-numerics", revision: "7f2d022d3d9b55bf812814f5d01896cbfa0fd4da"),
        .package(url: "https://github.com/jfd02/swift-typed-api", revision: "ca78b3aaa136d7ad19f7225b13e9051235d919cd"),
        .package(url: "https://github.com/CreateAPI/HTTPHeaders", from: "0.1.0"),
        .package(url: "https://github.com/CreateAPI/URLQueryEncoder", from: "0.2.0")
    ],
    targets: [
        .target(name: "petstore-SPM-imports-linux", dependencies: [
            .product(name: "Logging", package: "swift-log"),
            .product(name: "RealModule", package: "swift-numerics"),
            .product(name: "ComplexModule", package: "swift-numerics"),
            .product(name: "TypedAPI", package: "swift-typed-api"),
            .product(name: "HTTPHeaders", package: "HTTPHeaders"),
            .product(name: "URLQueryEncoder", package: "URLQueryEncoder")
        ], path: "Sources")
    ]
)