// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinConformance",
  dependencies: [
    .package(path: "../tarwin-arch-aarch64"),
    .package(path: "../tarwin-arch-x64"),
    .package(path: "../tarwin-arch-rv64"),
    .package(path: "../tarwin-mm"),
  ],
  targets: [
    .target(name: "Acceptance"),
    .executableTarget(name: "tarwin-conformance", dependencies: ["Acceptance"]),
    .testTarget(
      name: "AcceptanceTests", dependencies: ["Acceptance"], path: "tests/AcceptanceTests"),
    .testTarget(
      name: "MemoryConformanceTests",
      dependencies: [
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ],
      path: "tests/MemoryConformanceTests"),
  ])
