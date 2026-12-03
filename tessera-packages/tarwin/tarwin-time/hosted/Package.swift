// swift-tools-version: 6.2
import PackageDescription

// Timekeeping on the hosted machine (Tarwin.md section 17.1): the boot
// calibration of the counter against the frequency firmware reports and the
// machine's second reference, the cross-CPU check of the counter's epoch,
// and the kernel's clocks published on a time page and told of every system
// sleep.
let package = Package(
  name: "TarwinTimeHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinTimeHosted", targets: ["TarwinTimeHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinTimeHosted",
      dependencies: [
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(name: "TarwinTimeHostedTests", dependencies: ["TarwinTimeHosted"]),
  ],
  swiftLanguageModes: [.v6])
