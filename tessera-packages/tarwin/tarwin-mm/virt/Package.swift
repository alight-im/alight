// swift-tools-version: 6.2
import PackageDescription

// TarwinMMVirt is the fault-path coordinator of Tarwin section 13.5: it
// joins the memory package's mapping and backing decisions to translation
// consumers, shared mappings, copy-on-write revocation and backing-storage
// handoff. It is a package of its own because that coordination sits above
// TarwinMM's layer-1 object and address-space primitives while remaining
// independent of the syscall, object and process layers.
let package = Package(
  name: "TarwinMMVirt",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinMMVirt", targets: ["TarwinMMVirt"]),
    .library(name: "TarwinMMVirtReclaim", targets: ["TarwinMMVirtReclaim"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(name: "TarwinMMReclaim", path: "../reclaim"),
    .package(path: "../../kcore"),
  ],
  targets: [
    .target(
      name: "TarwinMMVirt",
      dependencies: [
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "KCore", package: "kcore"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .target(
      name: "TarwinMMVirtReclaim",
      dependencies: [
        "TarwinMMVirt",
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinMMVirtTests",
      dependencies: [
        "TarwinMMVirt",
        "TarwinMMVirtReclaim",
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinMMReclaim", package: "TarwinMMReclaim"),
        .product(name: "KCore", package: "kcore"),
      ],
      path: "Tests/TarwinMMVirtTests"),
  ],
  swiftLanguageModes: [.v6])
