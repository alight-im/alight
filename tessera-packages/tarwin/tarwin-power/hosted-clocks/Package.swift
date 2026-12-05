// swift-tools-version: 6.2
import PackageDescription

// A system sleep of the hosted machine on the kernel's clocks (Tarwin
// sections 26.1 and 17.2 rule 2): tarwin-power's suspend platform joined to
// the hosted timekeeper, so the timer tables decide the wake alarm,
// `Monotonic` stops for the sleep and `Boot` does not. It is a package of
// its own because the timekeeper's package folder is named `hosted`, as the
// hosted scheduler's is, and SwiftPM identifies a local package by its
// folder name: tarwin-power itself, which the hosted scheduler depends on,
// cannot depend on it.
let package = Package(
  name: "TarwinPowerHostedClocks",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinPowerHostedClocks", targets: ["TarwinPowerHostedClocks"])
  ],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(path: "../../tarwin-time"),
    .package(name: "TarwinTimeHosted", path: "../../tarwin-time/hosted"),
    .package(path: "../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinPowerHostedClocks",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerHosted", package: "tarwin-power"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeHosted", package: "TarwinTimeHosted"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(
      name: "TarwinPowerHostedClocksTests",
      dependencies: [
        "TarwinPowerHostedClocks",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinPowerHosted", package: "tarwin-power"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTimeHosted", package: "TarwinTimeHosted"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ],
      path: "tests/TarwinPowerHostedClocksTests"),
  ],
  swiftLanguageModes: [.v6])
