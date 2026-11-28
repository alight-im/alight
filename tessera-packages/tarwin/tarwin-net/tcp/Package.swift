// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinTCP",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinTCP", targets: ["TarwinTCP"])
  ],
  targets: [
    .target(name: "TarwinTCP", path: "Sources/TarwinTCP"),
    .testTarget(
      name: "TarwinTCPTests", dependencies: ["TarwinTCP"], path: "Tests/TarwinTCPTests"),
  ]
)
