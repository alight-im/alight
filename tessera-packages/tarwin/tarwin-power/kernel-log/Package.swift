// swift-tools-version: 6.2
import PackageDescription

// The composition-facing join between the kernel power paths and the power
// log. `TarwinPowerKernel` stays independent of the log so the lower layers
// do not depend upwards; this package depends on the power state, outcome
// and device-link types those transitions already carry, not on the whole
// call-kernel stack. A
// kernel composition uses it where its machine requirements, device-manager
// link and service-call paths already serialize the transition they report.
let package = Package(
  name: "TarwinPowerKernelLog",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPowerKernelLog", targets: ["TarwinPowerKernelLog"])
  ],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(name: "TarwinPowerLog", path: "../log"),
    .package(path: "../../tarwin-trace"),
  ],
  targets: [
    .target(
      name: "TarwinPowerKernelLog",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerDevices", package: "tarwin-power"),
        .product(name: "TarwinPowerLog", package: "TarwinPowerLog"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinPowerKernelLogTests",
      dependencies: [
        "TarwinPowerKernelLog",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerDevices", package: "tarwin-power"),
        .product(name: "TarwinPowerLog", package: "TarwinPowerLog"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ],
      path: "tests/TarwinPowerKernelLogTests"),
  ]
)
