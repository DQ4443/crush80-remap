// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "crush80-remap",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "Crush80Core"),
        .executableTarget(name: "crush80", dependencies: ["Crush80Core"]),
        .executableTarget(name: "logic-tests", dependencies: ["Crush80Core"]),
    ]
)
