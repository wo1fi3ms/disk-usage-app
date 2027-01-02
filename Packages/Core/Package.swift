// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AdminScan", targets: ["AdminScan"]),
        .library(name: "AdminScanHelper", targets: ["AdminScanHelper"]),
        .library(name: "BrowseCore", targets: ["BrowseCore"]),
        .library(name: "ChartLayout", targets: ["ChartLayout"]),
        .library(name: "FileAccess", targets: ["FileAccess"]),
        .library(name: "LeasedAccess", targets: ["LeasedAccess"]),
        .library(name: "ScanCore", targets: ["ScanCore"]),
        .library(name: "TrashCore", targets: ["TrashCore"]),
        .library(name: "UpdateCheck", targets: ["UpdateCheck"]),
        .library(name: "VolumeInfo", targets: ["VolumeInfo"]),
    ],
    targets: [
        // Kira, pencere kütüphanesi olmadan: yönetici yardımcısı da buna bağlanır
        // The lease, without a window framework: the administrator helper links this too
        .target(name: "LeasedAccess"),
        .target(name: "FileAccess", dependencies: ["LeasedAccess"]),
        .target(name: "VolumeInfo"),
        // Uygulamanın ağa çıkan tek parçası; mağaza derlemesi onu hiç almaz
        // The only part of the app that uses the network; a store build leaves it out
        .target(name: "UpdateCheck"),
        .target(name: "ScanCore", dependencies: ["LeasedAccess", "VolumeInfo"]),
        // Yönetici olarak tarama; mağaza derlemesi ikisini de almaz. Uygulama yalnızca ilkine
        // bağlanır: klasör açan yardımcı mantığı ayrı ürünün içindedir.
        // The administrator scan; a store build takes neither. The app links only the first: the
        // helper logic, which opens folders, is in a product of its own.
        .target(name: "AdminScan", dependencies: ["ScanCore"]),
        .target(
            name: "AdminScanHelper", dependencies: ["AdminScan", "ScanCore", "VolumeInfo"]),
        .target(name: "ChartLayout", dependencies: ["ScanCore"]),
        // Ekranların penceresiz sınanabilen mantığı / The testable logic behind the screens
        .target(
            name: "BrowseCore",
            dependencies: [
                "ChartLayout", "FileAccess", "LeasedAccess", "ScanCore", "TrashCore", "VolumeInfo",
            ]),
        .target(name: "TrashCore", dependencies: ["LeasedAccess", "ScanCore", "VolumeInfo"]),
        // Yerel ölçüm aracı; ürün değildir / A local measurement tool; not a product
        .executableTarget(name: "scan-bench", dependencies: ["LeasedAccess", "ScanCore"]),
        .executableTarget(
            name: "admin-scan-bench",
            dependencies: ["AdminScan", "AdminScanHelper", "LeasedAccess", "ScanCore"]),
        // Yalnızca testlerin kullandığı fixture üreteci / The fixture generator, used by tests only
        .target(
            name: "TestSupport", dependencies: ["LeasedAccess", "ScanCore", "TrashCore"],
            path: "Tests/TestSupport"),
        .testTarget(
            name: "AdminScanTests",
            dependencies: [
                "AdminScan", "AdminScanHelper", "BrowseCore", "LeasedAccess", "ScanCore",
                "TestSupport", "TrashCore", "VolumeInfo",
            ]),
        .testTarget(
            name: "BrowseCoreTests",
            dependencies: [
                "BrowseCore", "FileAccess", "LeasedAccess", "ScanCore", "TestSupport", "TrashCore",
                "VolumeInfo",
            ]),
        .testTarget(name: "ChartLayoutTests", dependencies: ["ChartLayout", "ScanCore"]),
        .testTarget(name: "FileAccessTests", dependencies: ["FileAccess"]),
        .testTarget(name: "LeasedAccessTests", dependencies: ["LeasedAccess"]),
        .testTarget(name: "UpdateCheckTests", dependencies: ["UpdateCheck"]),
        .testTarget(
            name: "ScanCoreTests",
            dependencies: ["LeasedAccess", "ScanCore", "TestSupport", "VolumeInfo"]),
        .testTarget(
            name: "TrashCoreTests",
            dependencies: ["LeasedAccess", "ScanCore", "TestSupport", "TrashCore", "VolumeInfo"]),
    ],
    swiftLanguageModes: [.v6]
)
