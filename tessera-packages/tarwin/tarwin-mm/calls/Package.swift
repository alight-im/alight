// swift-tools-version: 6.2
import PackageDescription

// The Memory system calls over tarwin-mm (decision MM-194). This package
// depends on the object and call layers, so by Tarwin section 36.1 it sits
// above tarwin-syscall; tarwin-mm itself stays at layer 1.
let package = Package(
  name: "TarwinMMCalls",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinMMCalls", targets: ["TarwinMMCalls"]),
    .library(name: "TarwinMMChannelTransfers", targets: ["TarwinMMChannelTransfers"]),
  ],
  dependencies: [
    .package(name: "TarwinMM", path: ".."), .package(path: "../../kcore"),
    .package(path: "../../tarwin-syscall"), .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-ipc"),
  ],
  targets: [
    .target(name: "TarwinMMCalls", dependencies: [
      .product(name: "TarwinMM", package: "TarwinMM"),
      .product(name: "KCore", package: "kcore"),
      .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      .product(name: "TarwinABI", package: "tarwin-syscall"),
      .product(name: "TarwinObject", package: "tarwin-object"),
    ]),
    // The channel page-transfer boundary of tarwin-ipc over the captures.
    .target(name: "TarwinMMChannelTransfers", dependencies: [
      "TarwinMMCalls", .product(name: "TarwinMM", package: "TarwinMM"),
      .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
    ]),
    .testTarget(name: "TarwinMMCallsTests", dependencies: [
      "TarwinMMCalls", "TarwinMMChannelTransfers",
      .product(name: "TarwinMM", package: "TarwinMM"),
      .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
    ]),
  ]
)
