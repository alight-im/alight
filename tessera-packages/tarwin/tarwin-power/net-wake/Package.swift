// swift-tools-version: 6.2
import PackageDescription

// Packets that match a wake pattern, on the network worker's receive path
// (Tarwin section 26.2, decisions PW-105, PW-106 and PW-108): the watch of
// a device the kernel matches for, behind the worker's ingress packet-filter
// site for the length of a sleep. It is a package of its own because
// tarwin-net is above tarwin-power in the layering and is not part of the
// Embedded kernel profile.
let package = Package(
  name: "TarwinPowerNetWake",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPowerNetWake", targets: ["TarwinPowerNetWake"])
  ],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(path: "../../tarwin-net"),
  ],
  targets: [
    .target(
      name: "TarwinPowerNetWake",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinNet", package: "tarwin-net"),
      ]),
    .testTarget(
      name: "TarwinPowerNetWakeTests",
      dependencies: [
        "TarwinPowerNetWake",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinNet", package: "tarwin-net"),
      ],
      path: "tests/TarwinPowerNetWakeTests"),
  ]
)
