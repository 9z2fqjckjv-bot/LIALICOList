// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KMZViewer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "KMZViewer", targets: ["KMZViewer"])
    ],
    targets: [
        .executableTarget(
            name: "KMZViewer",
            path: "Sources/KMZViewer"
        )
    ]
)
