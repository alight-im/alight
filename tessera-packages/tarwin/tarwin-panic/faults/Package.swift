// swift-tools-version: 6.2
import PackageDescription

// Tarwin sections 18.3 and 30.1: a kernel fault as the three architecture
// ports save it, turned into the panic's cause and the panicking CPU's
// capture. It is a package of its own so that `TarwinPanic` keeps depending
// on nothing but `kcore` (decisions PN-001, PN-042).
let package = Package(
  name: "TarwinPanicFaults",
  platforms: [.macOS("26.0")],
  products: [.library(name: "TarwinPanicFaults", targets: ["TarwinPanicFaults"])],
  dependencies: [
    .package(name: "TarwinPanic", path: ".."),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
  ],
  targets: [
    .target(
      name: "TarwinPanicFaults",
      dependencies: [
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinPanicFaultsTests",
      dependencies: [
        "TarwinPanicFaults",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ]),
  ]
)
