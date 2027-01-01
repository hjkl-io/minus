// swift-tools-version: 5.9
import PackageDescription

// The shared logic target is Foundation + MinusEmailCore only, so it builds and
// tests on Linux (CI runs it there). The SwiftUI shell and the app entry point
// are only declared where SwiftUI exists; no iOS toolchain is needed for the
// logic suite.
var dependencies: [Package.Dependency] = [
    .package(name: "MinusEmailCore", path: "../core"),
]

#if canImport(SwiftUI)
dependencies.append(.package(name: "MinusEmailDesign", path: "../swift"))
#endif

var targets: [Target] = [
    .target(
        name: "MinusEmailIOS",
        dependencies: [
            .product(name: "MinusEmailCore", package: "MinusEmailCore"),
        ]
    ),
    .testTarget(
        name: "MinusEmailIOSTests",
        dependencies: ["MinusEmailIOS"]
    ),
]

#if canImport(SwiftUI)
targets.append(
    .target(
        name: "MinusEmailIOSUI",
        dependencies: [
            "MinusEmailIOS",
            .product(name: "MinusEmailDesign", package: "MinusEmailDesign"),
        ]
    )
)
targets.append(
    .executableTarget(
        name: "MinusEmailIOSApp",
        dependencies: ["MinusEmailIOSUI"]
    )
)
#endif

var products: [Product] = [
    .library(name: "MinusEmailIOS", targets: ["MinusEmailIOS"]),
]

#if canImport(SwiftUI)
products.append(.library(name: "MinusEmailIOSUI", targets: ["MinusEmailIOSUI"]))
#endif

let package = Package(
    name: "MinusEmailIOS",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: products,
    dependencies: dependencies,
    targets: targets
)
