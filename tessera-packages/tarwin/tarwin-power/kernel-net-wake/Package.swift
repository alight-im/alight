// swift-tools-version: 6.2
import PackageDescription

// The composition-facing join between the kernel wake-source space and the
// network worker's packet-wake routing table. `TarwinPowerKernel` stays below
// the network stack and `TarwinPowerNetWake` stays outside the kernel call
// layer; this package lends the pinned registry and rollback scratch to the
// binding table and supplies the packet-match closure with the wake-source
// space's serialization already correct.
let package = Package(
  name: "TarwinPowerKernelNetWake",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPowerKernelNetWake", targets: ["TarwinPowerKernelNetWake"])
  ],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(name: "TarwinPowerKernel", path: "../power-kernel"),
    .package(name: "TarwinPowerNetWake", path: "../net-wake"),
  ],
  targets: [
    .target(
      name: "TarwinPowerKernelNetWake",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerKernel", package: "TarwinPowerKernel"),
        .product(name: "TarwinPowerNetWake", package: "TarwinPowerNetWake"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinPowerKernelNetWakeTests",
      dependencies: [
        "TarwinPowerKernelNetWake",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerKernel", package: "TarwinPowerKernel"),
        .product(name: "TarwinPowerNetWake", package: "TarwinPowerNetWake"),
      ],
      path: "tests/TarwinPowerKernelNetWakeTests"),
  ]
)
