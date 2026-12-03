// swift-tools-version: 6.2
import PackageDescription

// The join between the system-call layer's user-copy boundary and each
// architecture's unprivileged copy routines (Tarwin section 10.3). It is a
// package of its own because `TarwinSyscall` depends on no architecture.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinUserCopy", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinUserCopy", targets: ["TarwinUserCopy"])],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
  ],
  targets: [
    .target(
      name: "TarwinUserCopy",
      dependencies: [
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ], swiftSettings: [.strictMemorySafety()])
  ])
