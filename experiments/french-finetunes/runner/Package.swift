// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ffrunner",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../../build/SourcePackages/checkouts/FluidAudio")],
    targets: [
        .executableTarget(name: "ffrunner", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")])
    ]
)
