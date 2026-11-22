// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinFuzz", platforms: [.macOS(.v26)],
  products: [
    .library(name: "FuzzCore", targets: ["FuzzCore"]),
    .library(name: "ImageFuzz", targets: ["ImageFuzz"]),
    .library(name: "SyscallEntryFuzz", targets: ["SyscallEntryFuzz"]),
    .library(name: "NetFuzz", targets: ["NetFuzz"]),
    .library(name: "FileSystemFuzz", targets: ["FileSystemFuzz"]),
    .library(name: "FuzzTargets", targets: ["FuzzTargets"]),
    .executable(name: "tarwin-fuzz", targets: ["tarwin-fuzz"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-loader"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-net"),
    .package(path: "../../trfs"),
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
    .target(name: "NetFuzz",
      dependencies: ["FuzzCore", .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinNet", package: "tarwin-net"),
        .product(name: "TarwinNetWire", package: "tarwin-net")]),
    .target(name: "FileSystemFuzz",
      dependencies: ["FuzzCore", .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TRFS", package: "trfs"), .product(name: "TarwinFsWire", package: "trfs"),
        .product(name: "TarwinFAT", package: "trfs"), .product(name: "TarwinExFAT", package: "trfs"),
        .product(name: "TarwinArchive", package: "trfs"),
        .product(name: "TarwinReadOnlyFS", package: "trfs")]),
    .target(name: "FuzzTargets",
      dependencies: ["FuzzCore", "ImageFuzz", "SyscallEntryFuzz", "NetFuzz", "FileSystemFuzz"]),
    .executableTarget(name: "tarwin-fuzz", dependencies: ["FuzzCore", "FuzzTargets"]),
    .testTarget(name: "FuzzCoreTests", dependencies: ["FuzzCore"], path: "tests/FuzzCoreTests"),
    .testTarget(
      name: "ImageFuzzTests", dependencies: ["FuzzCore", "ImageFuzz"],
      path: "tests/ImageFuzzTests"),
    .testTarget(
      name: "SyscallEntryFuzzTests", dependencies: ["FuzzCore", "SyscallEntryFuzz"],
      path: "tests/SyscallEntryFuzzTests"),
    .testTarget(name: "NetFuzzTests", dependencies: ["FuzzCore", "NetFuzz"], path: "tests/NetFuzzTests"),
    .testTarget(name: "FileSystemFuzzTests", dependencies: ["FuzzCore", "FileSystemFuzz"],
      path: "tests/FileSystemFuzzTests"),
  ])
