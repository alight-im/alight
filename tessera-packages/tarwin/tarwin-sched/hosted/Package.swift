// swift-tools-version: 6.2
import PackageDescription

// The scheduler on the hosted machine (Tarwin.md sections 12.6 and 12.7):
// the hosted port's machine boundary as the scheduler's `SchedulerMachine`,
// the hosted clusters as the scheduler's frequency hardware, and the
// machine's operating points and idle states as the scheduler's tables.
let package = Package(
  name: "TarwinSchedHosted",
  platforms: [.macOS(.v15)],
  products: [.library(name: "TarwinSchedHosted", targets: ["TarwinSchedHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinSchedHosted",
      dependencies: [
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(name: "TarwinSchedHostedTests", dependencies: ["TarwinSchedHosted"]),
  ],
  swiftLanguageModes: [.v6])
