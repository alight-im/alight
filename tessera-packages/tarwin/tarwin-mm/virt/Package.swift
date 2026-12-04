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
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinMMVirt", targets: ["TarwinMMVirt"])],
  dependencies: [
    .package(path: ".."),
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
    .testTarget(
      name: "TarwinMMVirtTests",
      dependencies: [
        "TarwinMMVirt",
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ],
      path: "Tests/TarwinMMVirtTests"),
  ],
  swiftLanguageModes: [.v6])
