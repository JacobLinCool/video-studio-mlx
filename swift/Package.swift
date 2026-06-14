// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "VideoStudio",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "vsm-server", targets: ["VSMServer"]),
        .executable(name: "video-studio-mlx", targets: ["MonitorApp"]),
        .library(name: "StudioCore", targets: ["StudioCore"]),
        .library(name: "AudioEngine", targets: ["AudioEngine"]),
        .library(name: "APIServer", targets: ["APIServer"]),
    ],
    dependencies: [
        .package(path: "../vendor/mlx-audio-swift"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.5.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        // Shared DTOs + job tracking, no MLX dependency (also used by the macOS app)
        .target(name: "StudioCore"),
        .target(
            name: "AudioEngine",
            dependencies: [
                "StudioCore",
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTS", package: "mlx-audio-swift"),
            ]
        ),
        .target(
            name: "APIServer",
            dependencies: [
                "StudioCore",
                "AudioEngine",
                .product(name: "Hummingbird", package: "hummingbird"),
            ]
        ),
        .executableTarget(
            name: "VSMServer",
            dependencies: [
                "APIServer",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "MonitorApp",
            dependencies: ["StudioCore"]
        ),
        .executableTarget(
            name: "VSMDebug",
            dependencies: [
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioTTS", package: "mlx-audio-swift"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
    ]
)
