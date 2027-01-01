// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MinusEmailDesign",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "MinusEmailDesign", targets: ["MinusEmailDesign"]),
    ],
    targets: [
        .target(name: "MinusEmailDesign"),
        .testTarget(name: "MinusEmailDesignTests", dependencies: ["MinusEmailDesign"]),
    ]
)
