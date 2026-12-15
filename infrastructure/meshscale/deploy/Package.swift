// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "MeshScaleInstaller",
  platforms: [.macOS(.v26)],
  products: [.executable(name: "meshscale-install", targets: ["MeshScaleInstaller"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2")
  ],
  targets: [
    .executableTarget(name: "MeshScaleInstaller", dependencies: [
      .product(name: "ArgumentParser", package: "swift-argument-parser")
    ]),
    .testTarget(name: "MeshScaleInstallerTests", dependencies: ["MeshScaleInstaller"])
  ])
