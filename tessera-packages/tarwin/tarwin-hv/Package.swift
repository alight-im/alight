// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinHV",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinHV", targets: ["TarwinHV"]),
    .library(name: "TarwinHVCalls", targets: ["TarwinHVCalls"]),
  ],
  dependencies: [
    .package(path: "../kcore"), .package(path: "../tarwin-mm"),
    .package(path: "../tarwin-syscall"), .package(path: "../tarwin-object"),
    .package(name: "TarwinHVNested", path: "nested"),
    // Tests only: tvmm's system-call binding is checked against this
    // package's call providers. No product here depends on tvmm.
    .package(path: "../tvmm"),
  ],
  targets: [
    .target(
      name: "TarwinHV",
      dependencies: [
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinHVNested", package: "TarwinHVNested"),
      ]),
    .target(
      name: "TarwinHVCalls",
      dependencies: [
        "TarwinHV", .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .testTarget(
      name: "TarwinHVCallTests", dependencies: ["TarwinHVCalls"], path: "tests/TarwinHVCallTests"),
    .testTarget(
      name: "TarwinHVPortTests",
      dependencies: [
        "TarwinHVCalls", .product(name: "TVMM", package: "tvmm"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
      ], path: "tests/TarwinHVPortTests"),
    .testTarget(
      name: "TarwinHVTests",
      dependencies: [
        "TarwinHV", .product(name: "TarwinHVNested", package: "TarwinHVNested"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ], path: "tests/TarwinHVTests"),
  ]
)
