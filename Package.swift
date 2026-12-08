// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Recall",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "RecallKit", targets: ["RecallKit"]),
        .executable(name: "RecallApp", targets: ["RecallApp"]),
        .executable(name: "recall-cli", targets: ["RecallCLI"])
    ],
    targets: [
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite",
            pkgConfig: "sqlite3",
            providers: [
                .brew(["sqlite3"]),
                .apt(["libsqlite3-dev"])
            ]
        ),
        .target(
            name: "RecallKit",
            dependencies: ["CSQLite"],
            path: "Sources/RecallKit"
        ),
        .target(
            name: "RecallAppCore",
            dependencies: ["RecallKit"],
            path: "Sources/RecallAppCore"
        ),
        .executableTarget(
            name: "RecallApp",
            dependencies: ["RecallKit", "RecallAppCore"],
            path: "Sources/RecallApp"
        ),
        .executableTarget(
            name: "RecallAppVerifier",
            dependencies: ["RecallKit", "RecallAppCore"],
            path: "VerificationApp"
        ),
        .executableTarget(
            name: "RecallCLI",
            dependencies: ["RecallKit"],
            path: "Sources/RecallCLI"
        ),
        .target(
            name: "RecallEvalCore",
            dependencies: ["RecallKit"],
            path: "Evaluation/Core"
        ),
        .executableTarget(
            name: "RecallEval",
            dependencies: ["RecallEvalCore", "RecallKit"],
            path: "Evaluation/CLI"
        ),
        .executableTarget(
            name: "RecallVerifier",
            dependencies: ["RecallKit", "RecallEvalCore"],
            path: "Verification"
        )
    ]
)
