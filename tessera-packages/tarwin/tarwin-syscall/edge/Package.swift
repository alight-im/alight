// swift-tools-version: 6.2
import PackageDescription

// Exact system-call edge semantics and their conformance oracle (Tarwin
// sections 10 and 11). The kernel library is strict-memory-safe Swift; the
// tests are hosted conformance tests.
let package = Package(
  name: "TarwinSyscallEdge", platforms: [.macOS(.v15)],
  products: [
    .library(name: "TarwinSyscallEdge", targets: ["TarwinSyscallEdge"])
  ],
  dependencies: [
    .package(name: "TarwinSyscall", path: ".."),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinSyscallEdge",
      dependencies: [
        .product(name: "TarwinABI", package: "TarwinSyscall"),
        .product(name: "TarwinSyscall", package: "TarwinSyscall"),
        .product(name: "KCore", package: "kcore"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSyscallEdgeTests", dependencies: ["TarwinSyscallEdge"]),
  ])
