// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MinusEmailCore",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "MinusEmailCore", targets: ["MinusEmailCore"]),
    ],
    targets: [
        // Thin module map over the system SQLite. FTS5 ships with the system
        // SQLite on macOS 14 and with libsqlite3 on Linux.
        .systemLibrary(
            name: "CSQLite",
            providers: [
                .apt(["libsqlite3-dev"]),
                .brew(["sqlite3"]),
            ]
        ),
        .target(
            name: "MinusEmailCore",
            dependencies: ["CSQLite"]
        ),
        .testTarget(
            name: "MinusEmailCoreTests",
            dependencies: ["MinusEmailCore"]
        ),
    ]
)
