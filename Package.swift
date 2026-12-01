// swift-tools-version: 6.0
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Sweep",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "sweep", targets: ["sweep"]),
    ],
    targets: [
        .target(name: "SweepCore", path: "Sources/SweepCore", swiftSettings: v5),
        .executableTarget(name: "sweep", dependencies: ["SweepCore"], path: "Sources/sweep", swiftSettings: v5),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"], path: "Tests/SweepCoreTests", swiftSettings: v5),
    ]
)
