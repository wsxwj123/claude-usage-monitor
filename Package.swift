// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClaudeUsageMonitor",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ClaudeUsageMonitor",
            // 0.2.8 旧文件在切换前不 import UsageCore，同名类型（Fmt、UsageStore 等）互不可见
            dependencies: ["UsageCore"],
            path: "Sources/ClaudeUsageMonitor"
        ),
        .target(
            // 第三方 zstd v1.5.7 单文件解码器，来源与校验见 Sources/CZstd/README.md
            name: "CZstd",
            path: "Sources/CZstd",
            exclude: ["LICENSE", "README.md"]
        ),
        .target(
            name: "UsageCore",
            dependencies: ["CZstd"],
            path: "Sources/UsageCore"
        ),
        .testTarget(
            name: "AcceptanceTests",
            dependencies: ["UsageCore"],
            path: "tests/acceptance"
        ),
        .testTarget(
            name: "UnitTests",
            dependencies: ["UsageCore", "CZstd"],
            path: "tests/unit"
        )
    ]
)
