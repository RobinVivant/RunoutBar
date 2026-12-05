// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RunoutDomain",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(name: "RunoutDomain", targets: ["RunoutDomain"]),
    ],
    targets: [
        .target(name: "RunoutDomain"),
        .testTarget(
            name: "RunoutDomainTests",
            dependencies: ["RunoutDomain"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
