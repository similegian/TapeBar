// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TapeBar",
    platforms: [.macOS("14.2")],
    products: [.executable(name: "TapeBar", targets: ["TapeBar"])],
    targets: [
        .target(name: "RecorderCore"),
        .executableTarget(name: "TapeBar", dependencies: ["RecorderCore"]),
        .testTarget(name: "RecorderCoreTests", dependencies: ["RecorderCore"])
    ]
)
