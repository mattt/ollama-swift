// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Ollama",
    platforms: [
        .macOS(.v13),
        .macCatalyst(.v16),
        .iOS(.v16),
        .watchOS(.v9),
        .tvOS(.v16),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "Ollama",
            targets: ["Ollama"])
    ],
    targets: [
        .target(
            name: "Ollama",
            dependencies: []),
        .testTarget(
            name: "OllamaTests",
            dependencies: ["Ollama"]),
    ]
)
