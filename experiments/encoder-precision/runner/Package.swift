// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "precisionbench",
    platforms: [.macOS(.v26)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.3")],
    targets: [
        .executableTarget(
            name: "precisionbench",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]
        )
    ]
)
