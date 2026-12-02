// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinRandom", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinRandomCore", targets: ["TarwinRandomCore"]),
    .library(name: "TarwinArchEntropy", targets: ["TarwinArchEntropy"]),
    .library(name: "TarwinKernelRandom", targets: ["TarwinKernelRandom"]),
    .library(name: "TarwinProcessKeys", targets: ["TarwinProcessKeys"]),
    .library(name: "TarwinRandomCalls", targets: ["TarwinRandomCalls"]),
  ], dependencies: [
    .package(path: "../../tarwin-loader"), .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-object"), .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-arch-aarch64"), .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
  ],
  targets: [
    .target(
      name: "TarwinRandomCore",
      swiftSettings: [
        .enableExperimentalFeature("Volatile"),
        .enableExperimentalFeature("RawLayout"),
        .unsafeFlags(["-enable-builtin-module"]),
      ]),
    .target(
      name: "TarwinArchEntropy",
      dependencies: [
        "TarwinRandomCore",
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ], swiftSettings: [.enableExperimentalFeature("Volatile")]),
    .target(
      name: "TarwinProcessKeys",
      dependencies: [
        "TarwinKernelRandom", "TarwinRandomCore",
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ], swiftSettings: [.enableExperimentalFeature("Volatile")]),
    .target(
      name: "TarwinRandomCalls",
      dependencies: [
        "TarwinRandomCore",
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .target(
      name: "TarwinKernelRandom",
      dependencies: [
        "TarwinRandomCore",
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
      ]),
    .testTarget(
      name: "TarwinRandomTests",
      dependencies: [
        "TarwinRandomCore", "TarwinArchEntropy", "TarwinKernelRandom", "TarwinProcessKeys", "TarwinRandomCalls",
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinLoader", package: "tarwin-loader"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
  ])
