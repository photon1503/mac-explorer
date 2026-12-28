// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "SimpleExplorer",
    platforms: [.macOS(.v12)],
    targets: [
        .target(name: "ExplorerKit"),
        .executableTarget(name: "SimpleExplorer", dependencies: ["ExplorerKit"]),
        .testTarget(name: "ExplorerKitTests", dependencies: ["ExplorerKit"], exclude: ["Fixtures"]),
    ]
)
