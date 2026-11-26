// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HarmonyDrop",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HarmonyDrop", targets: ["HarmonyDrop"]),
    ],
    targets: [
        // 主窗口 App 本体（Swift 6 语言模式，无第三方依赖）
        .executableTarget(
            name: "HarmonyDrop",
            path: "Sources/HarmonyDrop",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // 纯逻辑单元测试（Swift Testing）
        .testTarget(
            name: "HarmonyDropTests",
            dependencies: ["HarmonyDrop"],
            path: "Tests/HarmonyDropTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
