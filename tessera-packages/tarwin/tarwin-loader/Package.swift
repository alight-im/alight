// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinLoader",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinLoader", targets: ["TarwinLoader"]),
    .executable(name: "inspect-unsigned", targets: ["InspectUnsigned"]),
    .executable(name: "sign-fixture", targets: ["SignFixture"]),
    .executable(name: "probe-fixture", targets: ["ProbeFixture"]),
  ],
  dependencies: [
    .package(path: "../tarwin-security")
  ],
  targets: [
    .target(
      name: "TarwinLoader",
      dependencies: [.product(name: "TarwinSecurity", package: "tarwin-security")]),
    .executableTarget(name: "SignFixture", dependencies: ["TarwinLoader"]),
    .executableTarget(
      name: "ProbeFixture",
      dependencies: ["TarwinLoader", .product(name: "TarwinSecurity", package: "tarwin-security")]),
    .executableTarget(
      name: "InspectUnsigned", dependencies: ["TarwinLoader"], path: "tests/InspectUnsigned"),
    .testTarget(
      name: "TarwinLoaderTests", dependencies: ["TarwinLoader"], path: "tests/TarwinLoaderTests",
      resources: [.copy("Fixtures")]),
  ])
