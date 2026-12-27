// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LauncherKit",
    platforms: [.macOS("27.0")],
    products: [.library(name: "LauncherKit", targets: ["LauncherKit", "WindowKit"])],
    targets: [
        .target(name: "WindowKit"),
        .target(name: "LauncherKit", dependencies: ["WindowKit"]),
        .testTarget(name: "LauncherKitTests", dependencies: ["LauncherKit"]),
        .testTarget(name: "WindowKitTests", dependencies: ["WindowKit"]),
    ]
)
