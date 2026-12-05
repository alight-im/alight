// swift-tools-version: 6.2
import PackageDescription

// Translation-shootdown composition on the hosted machine: the exact
// cross-CPU evidence of tarwin-sync bound to the hosted translation
// hardware's per-CPU caches and inter-processor calls.
let package = Package(
  name: "TarwinSyncHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSyncHosted", targets: ["TarwinSyncHosted"])],
  dependencies: [
    .package(name: "TarwinSync", path: ".."),
    .package(path: "../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinSyncHosted",
      dependencies: [
        .product(name: "TarwinSync", package: "TarwinSync"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(
      name: "TarwinSyncHostedTests",
      dependencies: [
        "TarwinSyncHosted",
        .product(name: "TarwinSync", package: "TarwinSync"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
  ],
  swiftLanguageModes: [.v6])
