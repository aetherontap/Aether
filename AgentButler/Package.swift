// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AgentButler",
    platforms: [
        .iOS(.v18)
    ],
    products: [
        .library(
            name: "AgentButler",
            targets: ["AgentButler"]
        )
    ],
    targets: [
        .target(
            name: "AgentButler",
            path: "AgentButler"
        )
    ]
)
