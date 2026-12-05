// swift-tools-version: 6.2
import PackageDescription

// The thermal-pressure propagation framework (Tarwin section 26.4): the
// fixed-capacity fan-out from one evaluated thermal state to cluster
// frequency/class enforcement and to the System-channel thermalChanged
// pressure event. It is a package of its own because the mechanism sits
// above tarwin-power's zone registry and below the kernel composition and
// power service that own the actuator, scheduler and channel objects.
let package = Package(
  name: "TarwinThermal",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinThermal", targets: ["TarwinThermal"])],
  dependencies: [
    .package(name: "tarwin-power", path: ".."),
    .package(path: "../../tarwin-sched"),
    // Tests only: the independent System-channel decoder is the parity
    // reference for the wire event this package emits.
    .package(path: "../../libtessera"),
  ],
  targets: [
    .target(
      name: "TarwinThermal",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ],
      // Tarwin section 8.1 rule 1: every unsafe construct is written
      // `unsafe`, so the kernel profile check can hold each one to its
      // invariant comment.
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinThermalTests",
      dependencies: [
        "TarwinThermal",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "LibTesseraNative", package: "libtessera"),
      ],
      path: "tests/TarwinThermalTests"),
  ]
)
