// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinIPC", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinIPC", targets: ["TarwinIPC"]),
    .library(name: "TarwinIPCChannels", targets: ["TarwinIPCChannels"]),
    .library(name: "TarwinIPCObservers", targets: ["TarwinIPCObservers"]),
    .library(name: "TarwinIPCRoundTrip", targets: ["TarwinIPCRoundTrip"]),
  ],
  dependencies: [
    .package(path: "../tarwin-object"), .package(path: "../tarwin-syscall"),
    .package(name: "TarwinSyscallEdge", path: "../tarwin-syscall/edge"),
    .package(path: "../tarwin-sched"), .package(path: "../tarwin-time"),
  ],
  targets: [
    .target(
      name: "TarwinIPC",
      dependencies: [
        .product(name: "TarwinSyscallExact", package: "TarwinSyscallEdge")
      ],
      swiftSettings: [.strictMemorySafety()]),
    // The section 34.2 round-trip workload: user code, on no kernel table.
    .target(name: "TarwinIPCRoundTrip", swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinIPCObservers",
      dependencies: [
        "TarwinIPC", "TarwinIPCChannels", .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ], swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinIPCChannels",
      dependencies: [
        "TarwinIPC", .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinIPCTests",
      dependencies: [
        "TarwinIPC", "TarwinIPCChannels", "TarwinIPCObservers", "TarwinIPCRoundTrip",
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ], path: "tests/TarwinIPCTests"),
  ])
