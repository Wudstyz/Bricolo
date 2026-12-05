// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Bricolo",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Bricolo", targets: ["Bricolo"])],
    targets: [
        .target(name: "BricoloCore", path: "Sources/BricoloCore"),
        .executableTarget(name: "Bricolo", dependencies: ["BricoloCore"], path: "Sources/Bricolo"),
        .testTarget(name: "BricoloCoreTests", dependencies: ["BricoloCore"], path: "Tests/BricoloCoreTests"),
    ]
)
