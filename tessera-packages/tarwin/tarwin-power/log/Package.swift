// swift-tools-version: 6.2
import PackageDescription

// The power and thermal paths on the kernel log (Tarwin section 28.1,
// decision PW-069). This package depends on tarwin-trace, so by section
// 36.1 it sits at layer 5, above tarwin-power, which stays at layer 4 and
// names tarwin-trace in test targets only.
let package = Package(
  name: "TarwinPowerLog",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPowerLog", targets: ["TarwinPowerLog"])
  ],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(path: "../../tarwin-trace"),
  ],
  targets: [
    .target(
      name: "TarwinPowerLog",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ]),
    .testTarget(
      name: "TarwinPowerLogTests",
      dependencies: [
        "TarwinPowerLog",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ],
      path: "tests/TarwinPowerLogTests"),
  ]
)
