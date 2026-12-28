// swift-tools-version: 6.2
import PackageDescription

// Builds the app without Xcode: xtool on Linux and scripts/ios-check.sh use
// this, Xcode uses project.yml.
let settings: [SwiftSetting] = [.swiftLanguageMode(.v6)]
let shared: [Target.Dependency] = [
    .product(name: "VeszBuszCore", package: "VeszBuszCore"),
    .product(name: "VeszBuszShared", package: "VeszBuszShared"),
]

let package = Package(
    name: "VeszBusz",
    defaultLocalization: "hu",
    platforms: [.iOS(.v18)],
    products: [
        .library(name: "VeszBusz", targets: ["VeszBusz"]),
        .library(name: "VeszBuszWidgets", targets: ["VeszBuszWidgets"]),
    ],
    dependencies: [.package(path: "Packages/VeszBuszCore"), .package(path: "Packages/VeszBuszShared")],
    targets: [
        .target(name: "VeszBusz", dependencies: shared, path: "App", exclude: ["Support", "Icons"], swiftSettings: settings),
        .target(name: "VeszBuszWidgets", dependencies: shared, path: "Widgets", exclude: ["Support"], swiftSettings: settings),
    ]
)
