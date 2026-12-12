// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "AdrenoGPU", platforms: [.macOS(.v26)],
  products: [.library(name: "AdrenoGPU", targets: ["AdrenoGPU"])],
  targets: [
    .target(name: "AdrenoGPU"),
    .testTarget(
      name: "AdrenoGPUTests",
      dependencies: ["AdrenoGPU"],
      path: "tests/AdrenoGPUTests"),
  ])
