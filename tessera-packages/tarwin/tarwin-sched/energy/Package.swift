// swift-tools-version: 6.2
import PackageDescription

// Energy-aware placement, coordinated performance states and thermal-pressure
// reaction for the scheduler (Tarwin sections 12.6, 12.7 and 26.4). This is a
// package of its own because it composes tarwin-sched's primitives into the
// power-management half of scheduling without making the scheduler core depend
// on that policy. It remains in layer 2: it depends on tarwin-sched only,
// never on the layer-4 power package.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinSchedEnergy", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSchedEnergy", targets: ["TarwinSchedEnergy"])],
  dependencies: [
    .package(name: "TarwinSched", path: ".."),
  ],
  targets: [
    .target(
      name: "TarwinSchedEnergy",
      dependencies: [
        .product(name: "TarwinSched", package: "TarwinSched"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSchedEnergyTests",
      dependencies: ["TarwinSchedEnergy", .product(name: "TarwinSched", package: "TarwinSched")]),
  ])
