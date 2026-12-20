// swift-tools-version:6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "edgecases-indent-with-two-width-spaces",
    platforms: [.iOS(.v13), .macCatalyst(.v13), .macOS(.v10_15), .watchOS(.v6), .tvOS(.v13)],
    products: [
        .library(name: "edgecases-indent-with-two-width-spaces", targets: ["edgecases-indent-with-two-width-spaces"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jfd02/swift-typed-api", revision: "9b161367166c538fefb3c0c0ff3d5c7ab3528284"),
        .package(url: "https://github.com/CreateAPI/HTTPHeaders", from: "0.1.0"),
        .package(url: "https://github.com/CreateAPI/NaiveDate", from: "1.0.0"),
        .package(url: "https://github.com/CreateAPI/URLQueryEncoder", from: "0.2.0")
    ],
    targets: [
        .target(name: "edgecases-indent-with-two-width-spaces", dependencies: [
            .product(name: "TypedAPI", package: "swift-typed-api"),
            .product(name: "HTTPHeaders", package: "HTTPHeaders"),
            .product(name: "NaiveDate", package: "NaiveDate"),
            .product(name: "URLQueryEncoder", package: "URLQueryEncoder")
        ], path: "Sources")
    ]
)