// swift-tools-version: 6.2
import PackageDescription

// Everything that does not need an Apple UI framework: models, routing and
// tracking logic, API clients, storage. Builds and tests on Linux as well.
let package = Package(
    name: "VeszBuszCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "VeszBuszCore", targets: ["VeszBuszCore"])],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(
            name: "VeszBuszCore",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "VeszBuszCoreTests",
            dependencies: ["VeszBuszCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
