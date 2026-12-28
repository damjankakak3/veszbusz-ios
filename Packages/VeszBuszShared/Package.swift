// swift-tools-version: 6.2
import PackageDescription

// What the app and its widgets both draw or need: colours, glass, badges, the
// Live Activity and the configuration.
let package = Package(
    name: "VeszBuszShared",
    platforms: [.iOS(.v18)],
    products: [.library(name: "VeszBuszShared", targets: ["VeszBuszShared"])],
    dependencies: [.package(path: "../VeszBuszCore")],
    targets: [
        .target(
            name: "VeszBuszShared",
            dependencies: [.product(name: "VeszBuszCore", package: "VeszBuszCore")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
