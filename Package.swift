// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RunoutBar",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "RunoutBar", targets: ["RunoutBar"]),
    ],
    dependencies: [
        .package(path: "Packages/RunoutDomain"),
    ],
    targets: [
        .target(
            name: "RunoutCore",
            dependencies: [
                .product(name: "RunoutDomain", package: "RunoutDomain"),
            ]
        ),
        .executableTarget(
            name: "RunoutBar",
            dependencies: ["RunoutCore"]
        ),
        .testTarget(
            name: "RunoutCoreTests",
            dependencies: ["RunoutCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
