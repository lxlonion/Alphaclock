// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Alphaclock",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Alphaclock", targets: ["Alphaclock"])],
    targets: [
        .target(name: "ClockCore"),
        .executableTarget(name: "Alphaclock", dependencies: ["ClockCore"]),
        .testTarget(name: "ClockCoreTests", dependencies: ["ClockCore"]),
        .testTarget(name: "AlphaclockTests", dependencies: ["Alphaclock", "ClockCore"])
    ]
)
