// swift-tools-version: 6.2
import PackageDescription

// Exact system-call edge semantics and their conformance oracle (Tarwin
// sections 10 and 11). TarwinSyscallExact is the allocation-free kernel
// library; TarwinSyscallEdge is the hosted oracle over it. Both are
// strict-memory-safe Swift; the tests are hosted conformance tests.
let package = Package(
  name: "TarwinSyscallEdge", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinSyscallExact", targets: ["TarwinSyscallExact"]),
    .library(name: "TarwinSyscallEdge", targets: ["TarwinSyscallEdge"]),
  ],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSyscallExact",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinSyscallEdge",
      dependencies: [
        "TarwinSyscallExact",
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "KCore", package: "kcore"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSyscallEdgeTests",
      dependencies: ["TarwinSyscallExact", "TarwinSyscallEdge"]),
  ])
