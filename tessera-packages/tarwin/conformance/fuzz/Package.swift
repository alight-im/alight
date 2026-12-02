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
    .library(name: "HypervisorFuzz", targets: ["HypervisorFuzz"]),
    .library(name: "FuzzTargets", targets: ["FuzzTargets"]),
    .executable(name: "tarwin-fuzz", targets: ["tarwin-fuzz"]),
  ],
  dependencies: [
    .package(path: "../../tarwin-loader"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-ipc"),
    .package(path: "../../tarwin-net"),
    .package(path: "../../trfs"),
    .package(path: "../../tarwin-hv"),
    .package(path: "../../tarwin-object"),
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
    .target(name: "HypervisorFuzz",
      dependencies: ["FuzzCore", .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVCalls", package: "tarwin-hv"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall")]),
    .target(name: "FuzzTargets",
      dependencies: ["FuzzCore", "ImageFuzz", "SyscallEntryFuzz", "NetFuzz", "FileSystemFuzz",
        "HypervisorFuzz"]),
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
    .testTarget(name: "HypervisorFuzzTests", dependencies: ["FuzzCore", "HypervisorFuzz"],
      path: "tests/HypervisorFuzzTests"),
  ])
