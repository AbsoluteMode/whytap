// swift-tools-version: 5.9
import PackageDescription

// Standalone research package for the smart layout switcher. The core has no
// AppKit or Carbon dependency so it can later move into Whytap as is.
let package = Package(
    name: "LayoutSwitcher",
    platforms: [.macOS(.v14)],
    products: [.library(name: "LayoutSwitcherCore", targets: ["LayoutSwitcherCore"])],
    targets: [
        .target(name: "LayoutSwitcherCore"),
        .executableTarget(name: "lsw", dependencies: ["LayoutSwitcherCore"]),
        .testTarget(name: "LayoutSwitcherCoreTests", dependencies: ["LayoutSwitcherCore"]),
    ]
)
