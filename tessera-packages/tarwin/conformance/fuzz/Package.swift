// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinFuzz", platforms: [.macOS(.v26)],
  products: [
    .library(name: "FuzzCore", targets: ["FuzzCore"]),
    .library(name: "ImageFuzz", targets: ["ImageFuzz"]),
    .library(name: "SyscallEntryFuzz", targets: ["SyscallEntryFuzz"]),
    .library(name: "FuzzTargets", targets: ["FuzzTargets"]),
    .executable(name: "tarwin-fuzz", targets: ["tarwin-fuzz"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-loader"),
    .package(path: "../../tarwin-syscall"),
  ],
  targets: [
    .target(name: "FuzzCore"),
    .target(
      name: "ImageFuzz",
      dependencies: ["FuzzCore", .product(name: "TarwinLoader", package: "tarwin-loader")]),
    .target(
      name: "SyscallEntryFuzz",
      dependencies: [
        "FuzzCore", .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .target(name: "FuzzTargets", dependencies: ["FuzzCore", "ImageFuzz", "SyscallEntryFuzz"]),
    .executableTarget(name: "tarwin-fuzz", dependencies: ["FuzzCore", "FuzzTargets"]),
    .testTarget(name: "FuzzCoreTests", dependencies: ["FuzzCore"], path: "tests/FuzzCoreTests"),
    .testTarget(
      name: "ImageFuzzTests", dependencies: ["FuzzCore", "ImageFuzz"],
      path: "tests/ImageFuzzTests"),
    .testTarget(
      name: "SyscallEntryFuzzTests", dependencies: ["FuzzCore", "SyscallEntryFuzz"],
      path: "tests/SyscallEntryFuzzTests"),
  ])
