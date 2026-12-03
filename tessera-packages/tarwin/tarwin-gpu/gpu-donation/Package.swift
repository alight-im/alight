// swift-tools-version: 6.2
import PackageDescription

// The join between fence waits and the scheduler (Tarwin section 22.4): what
// the waiters of a driver's fences lend reaches that driver's completion
// handling threads through the kernel's wait-donation graph. It is a package
// of its own because tarwin-gpu and its fence pool are below the scheduler's
// donation graph.
// Tarwin section 8.1 rule 1: compiled with strict memory safety.
let package = Package(
  name: "TarwinGPUDonation", platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinGPUDonation", targets: ["TarwinGPUDonation"])],
  dependencies: [
    .package(path: "../../tarwin-sync"),
    .package(path: "../../tarwin-sched"),
    .package(name: "TarwinWaitDonation", path: "../../tarwin-syscall/wait-donation"),
  ],
  targets: [
    .target(
      name: "TarwinGPUDonation",
      dependencies: [
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinWaitDonation", package: "TarwinWaitDonation"),
      ], swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinGPUDonationTests",
      dependencies: [
        "TarwinGPUDonation",
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinWaitDonation", package: "TarwinWaitDonation"),
      ]),
  ])
