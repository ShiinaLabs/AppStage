// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "AppStage",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(name: "AppStage", targets: ["AppStage"]),
        .library(name: "AppStageMac", targets: ["AppStageMac"]),
        .library(name: "AppStageCapture", targets: ["AppStageCapture"]),
        .library(name: "AppStageControl", targets: ["AppStageControl"]),
        .library(name: "AppStageOrchestration", targets: ["AppStageOrchestration"]),
        .executable(name: "appstage", targets: ["AppStageCLI"]),
        .executable(name: "appstage-ios-proof", targets: ["AppStageiOSProof"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.7.0"),
        .package(url: "https://github.com/pointfreeco/swift-clocks", from: "1.1.1"),
        .package(url: "https://github.com/lnquy/axe.git", exact: "0.1.0"),
    ],
    targets: [
        .target(
            name: "AppStage",
            dependencies: [.product(name: "Clocks", package: "swift-clocks")]
        ),
        .target(name: "AppStageMac", dependencies: ["AppStage"]),
        .target(name: "AppStageCapture"),
        .target(name: "AppStageControl", dependencies: ["AppStage"]),
        .target(
            name: "AppStageOrchestration",
            dependencies: [
                "AppStage",
                "AppStageCapture",
                "AppStageControl",
                .product(name: "Axe", package: "axe"),
            ]
        ),
        .executableTarget(
            name: "AppStageCLI",
            dependencies: [
                "AppStage",
                "AppStageMac",
                "AppStageCapture",
                "AppStageControl",
                "AppStageOrchestration",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "AppStageiOSProof",
            dependencies: ["AppStage", "AppStageControl"],
            path: "Fixtures/AppStageiOSProof"
        ),
        .testTarget(
            name: "AppStageTests",
            dependencies: [
                "AppStage",
                .product(name: "Clocks", package: "swift-clocks"),
            ]
        ),
        .testTarget(
            name: "AppStageCaptureTests",
            dependencies: ["AppStageCapture"]
        ),
        .testTarget(name: "AppStageControlTests", dependencies: ["AppStageControl"]),
        .testTarget(
            name: "AppStageMacTests",
            dependencies: ["AppStageMac"]
        ),
        .testTarget(
            name: "AppStageCLITests",
            dependencies: ["AppStageCLI", "AppStageOrchestration"]
        ),
    ]
)
