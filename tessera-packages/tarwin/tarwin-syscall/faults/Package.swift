// swift-tools-version: 6.2
import PackageDescription

// The join between architecture fault decoders, TarwinMM's page-fault entry
// and tarwin-object's §11.4 exception causes. It is a package of its own
// because the architecture ports are deliberately below TarwinMM and carry
// matching raw fault tags rather than importing the memory manager.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinFaultJoin", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinFaultJoin", targets: ["TarwinFaultJoin"])],
  dependencies: [
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
    .package(path: "../../tarwin-mm"),
    .package(name: "TarwinMMVirt", path: "../../tarwin-mm/virt"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(
      name: "TarwinFaultJoin",
      dependencies: [
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinFaultJoinTests",
      dependencies: [
        "TarwinFaultJoin",
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinMMVirt", package: "TarwinMMVirt"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], path: "Tests/TarwinFaultJoinTests"),
  ])
