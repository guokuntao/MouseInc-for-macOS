// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MouseIncMac",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MouseIncMac", targets: ["MouseIncMac"])
    ],
    targets: [
        .executableTarget(
            name: "MouseIncMac",
            path: "Sources/MouseIncMac"
        )
    ]
)
