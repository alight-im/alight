// swift-tools-version: 6.2
import PackageDescription

// The join between the wait tables and the scheduler's propagation graph
// (Tarwin sections 12.2 rule 3 and 15.2). It is a package of its own because
// tarwin-sync and the call providers do not depend on the scheduler.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinWaitDonation", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinWaitDonation", targets: ["TarwinWaitDonation"])],
  dependencies: [
    .package(name: "TarwinProviders", path: "../providers"),
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-sched"),
  ],
  targets: [
    .target(
      name: "TarwinWaitDonation",
      dependencies: [
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinWaitDonationTests",
      dependencies: [
        "TarwinWaitDonation",
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
      ]),
  ])
