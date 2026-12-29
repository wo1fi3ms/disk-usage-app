// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "FileAccess", targets: ["FileAccess"]),
        .library(name: "ScanCore", targets: ["ScanCore"]),
        .library(name: "VolumeInfo", targets: ["VolumeInfo"]),
    ],
    targets: [
        .target(name: "FileAccess"),
        .target(name: "VolumeInfo"),
        .target(name: "ScanCore", dependencies: ["FileAccess", "VolumeInfo"]),
        // Yalnızca testlerin kullandığı fixture üreteci / The fixture generator, used by tests only
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "FileAccessTests", dependencies: ["FileAccess"]),
        .testTarget(
            name: "ScanCoreTests",
            dependencies: ["FileAccess", "ScanCore", "TestSupport", "VolumeInfo"]),
    ],
    swiftLanguageModes: [.v6]
)
