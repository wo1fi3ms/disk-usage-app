// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ChartLayout", targets: ["ChartLayout"]),
        .library(name: "FileAccess", targets: ["FileAccess"]),
        .library(name: "ScanCore", targets: ["ScanCore"]),
    ],
    targets: [
        .target(name: "FileAccess"),
        .target(name: "ScanCore", dependencies: ["FileAccess"]),
        .target(name: "ChartLayout", dependencies: ["ScanCore"]),
        // Yalnızca testlerin kullandığı fixture üreteci / The fixture generator, used by tests only
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "ChartLayoutTests", dependencies: ["ChartLayout", "ScanCore"]),
        .testTarget(name: "FileAccessTests", dependencies: ["FileAccess"]),
        .testTarget(
            name: "ScanCoreTests", dependencies: ["FileAccess", "ScanCore", "TestSupport"]),
    ],
    swiftLanguageModes: [.v6]
)
