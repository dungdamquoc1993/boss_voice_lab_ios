// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "BossVoiceLabFeatures",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "SharedBetaCore", targets: ["SharedBetaCore"]),
        .library(name: "OpenAIRealtimeFeature", targets: ["OpenAIRealtimeFeature"]),
        .library(name: "CustomPipelineFeature", targets: ["CustomPipelineFeature"]),
    ],
    dependencies: [
        .package(url: "https://github.com/stasel/WebRTC.git", exact: "150.0.0"),
    ],
    targets: [
        .target(name: "SharedBetaCore"),
        .target(
            name: "OpenAIRealtimeFeature",
            dependencies: [
                "SharedBetaCore",
                .product(name: "WebRTC", package: "WebRTC"),
            ]
        ),
        .target(
            name: "CustomPipelineFeature",
            dependencies: [
                "SharedBetaCore",
                .product(name: "WebRTC", package: "WebRTC"),
            ]
        ),
        .testTarget(name: "SharedBetaCoreTests", dependencies: ["SharedBetaCore"]),
        .testTarget(name: "OpenAIRealtimeFeatureTests", dependencies: ["OpenAIRealtimeFeature", "SharedBetaCore"]),
        .testTarget(name: "CustomPipelineFeatureTests", dependencies: ["CustomPipelineFeature", "SharedBetaCore"]),
    ]
)
