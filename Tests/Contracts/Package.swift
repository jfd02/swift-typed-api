// swift-tools-version: 6.0
import PackageDescription

// The runner stages this package under <checkout>/.build/<temporary directory>.
// Test the actual working tree, including runtime changes awaiting publication.
let package = Package(
    name: "Contracts",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(name: "swift-typed-api", path: "../.."),
        .package(url: "https://github.com/CreateAPI/URLQueryEncoder", from: "0.2.0")
    ],
    targets: [
        .target(name: "ContractClient", dependencies: [
            .product(name: "TypedAPI", package: "swift-typed-api"),
            "URLQueryEncoder"
        ]),
        .executableTarget(name: "Probe", dependencies: [
            "ContractClient",
            .product(name: "TypedAPI", package: "swift-typed-api")
        ])
    ]
)
