// swift-tools-version: 6.2
import PackageDescription

// The performance counters on the hosted machine (Tarwin.md section 28.3):
// the hosted port's performance monitoring unit as the counters'
// `CounterHardware`, and one counter set per CPU of a hosted machine over
// one session table, driven from the machine's profiling interrupt and
// remote calls.
let package = Package(
  name: "TarwinCountersHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinCountersHosted", targets: ["TarwinCountersHosted"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinCountersHosted",
      dependencies: [
        .product(name: "TarwinCounters", package: "counters"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(
      name: "TarwinCountersHostedTests", dependencies: ["TarwinCountersHosted"],
      path: "tests/TarwinCountersHostedTests"),
  ],
  swiftLanguageModes: [.v6])
