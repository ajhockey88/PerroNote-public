// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "wordtest",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7")],
    targets: [.executableTarget(name: "wordtest", dependencies: ["FluidAudio"])]
)
