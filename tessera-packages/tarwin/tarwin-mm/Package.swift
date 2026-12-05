// swift-tools-version: 6.2
import PackageDescription

// Layer 1 (Tarwin section 36.1): depends on kcore only. The memory system
// calls, which need the object and call layers, are the nested package
// `calls` (decision MM-194).
let package = Package(
  name: "TarwinMM",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinMM", targets: ["TarwinMM"])],
  dependencies: [.package(path: "../kcore")],
  targets: [
    .target(name: "TarwinMM", dependencies: [.product(name: "KCore", package: "kcore")]),
    // Host-only support for tests that must observe a memory fault in a
    // child process; never linked into the kernel target.
    .target(name: "TarwinMMTestSupport", path: "tests/TarwinMMTestSupport"),
    .testTarget(
      name: "TarwinMMTests", dependencies: ["TarwinMM", "TarwinMMTestSupport"],
      path: "tests/TarwinMMTests"),
  ]
)
