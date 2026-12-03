// swift-tools-version: 6.2
import PackageDescription

// The Memory system calls over tarwin-mm (decision MM-194). This package
// depends on the object and call layers, so by Tarwin section 36.1 it sits
// above tarwin-syscall; tarwin-mm itself stays at layer 1.
let package = Package(
  name: "TarwinMMCalls",
  platforms: [.macOS(.v13)],
  products: [.library(name: "TarwinMMCalls", targets: ["TarwinMMCalls"])],
  dependencies: [
    .package(name: "TarwinMM", path: ".."), .package(path: "../../kcore"),
    .package(path: "../../tarwin-syscall"), .package(path: "../../tarwin-object"),
  ],
  targets: [
    .target(name: "TarwinMMCalls", dependencies: [
      .product(name: "TarwinMM", package: "TarwinMM"),
      .product(name: "KCore", package: "kcore"),
      .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      .product(name: "TarwinABI", package: "tarwin-syscall"),
      .product(name: "TarwinObject", package: "tarwin-object"),
    ]),
    .testTarget(name: "TarwinMMCallsTests", dependencies: [
      "TarwinMMCalls", .product(name: "TarwinMM", package: "TarwinMM"),
    ]),
  ]
)
