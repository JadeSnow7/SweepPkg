// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SweepPkg",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SweepPkgCore", targets: ["SweepPkgCore"]),
        .executable(name: "sweep-pkg", targets: ["SweepPkgCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "SweepPkgCore"),
        .executableTarget(
            name: "SweepPkgCLI",
            dependencies: [
                "SweepPkgCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "SweepPkgCoreTests", dependencies: ["SweepPkgCore"], resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "SweepPkgCLITests", dependencies: ["SweepPkgCLI", "SweepPkgCore"]),
    ]
)
