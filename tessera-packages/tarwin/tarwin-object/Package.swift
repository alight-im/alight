// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinObject", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinObject", targets: ["TarwinObject"]),
    .executable(name: "object-coverage", targets: ["object-coverage"]),
  ],
  targets: [
    .target(
      name: "TarwinObject",
      // Tarwin section 8.1 rule 1: every unsafe construct is written `unsafe`
      // (decision OC-003); tests/check-kernel-profile.sh refuses a warning.
      swiftSettings: [.strictMemorySafety()]),
    .target(name: "TarwinObjectCoverage", dependencies: ["TarwinObject"]),
    .executableTarget(name: "object-coverage", dependencies: ["TarwinObjectCoverage"]),
    .testTarget(
      name: "TarwinObjectTests",
      dependencies: ["TarwinObject"], path: "tests/TarwinObjectTests"),
    .testTarget(
      name: "ObjectCoverageTests",
      dependencies: ["TarwinObjectCoverage"], path: "tests/ObjectCoverageTests"),
  ])
