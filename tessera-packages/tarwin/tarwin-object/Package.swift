// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinObject", platforms: [.macOS(.v15)],
  products: [
    .library(name: "TarwinObject", targets: ["TarwinObject"]),
    .executable(name: "object-coverage", targets: ["object-coverage"]),
  ],
  targets: [
    .target(name: "TarwinObject"),
    .target(name: "TarwinObjectCoverage", dependencies: ["TarwinObject"]),
    .executableTarget(name: "object-coverage", dependencies: ["TarwinObjectCoverage"]),
    .testTarget(
      name: "TarwinObjectTests",
      dependencies: ["TarwinObject"], path: "tests/TarwinObjectTests"),
    .testTarget(
      name: "ObjectCoverageTests",
      dependencies: ["TarwinObjectCoverage"], path: "tests/ObjectCoverageTests"),
  ])
