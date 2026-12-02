// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MemoryPressureDock",
    platforms: [.macOS(.v13)],
    dependencies: [
        // 設定アプリ風のUI部品（別リポジトリ）
        .package(url: "https://github.com/knk1313/mac-settings-ui", from: "0.1.1"),
    ],
    targets: [
        .executableTarget(
            name: "MemoryPressureDock",
            dependencies: [.product(name: "MacSettingsUI", package: "mac-settings-ui")],
            path: "Sources/MemoryPressureDock",
            linkerSettings: [.linkedFramework("CoreWLAN")]
        ),
        .testTarget(
            name: "MemoryPressureDockTests",
            dependencies: ["MemoryPressureDock"],
            path: "Tests/MemoryPressureDockTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
