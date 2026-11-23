// swift-tools-version: 6.0
import PackageDescription

// Tarwin section 28.3: the hardware side of `PerformanceSession`. One
// session table for the machine, one counter set per CPU, and the three
// architectures' performance monitoring units behind one protocol.
let package = Package(
  name: "TarwinCounters",
  platforms: [.macOS("26.0")],
  products: [.library(name: "TarwinCounters", targets: ["TarwinCounters"])],
  dependencies: [],
  targets: [
    // Register access the freestanding kernel needs and Swift cannot say.
    // Empty on a hosted build.
    .target(name: "TarwinCountersAsm", dependencies: []),
    .target(name: "TarwinCounters", dependencies: ["TarwinCountersAsm"]),
    .testTarget(
      name: "TarwinCountersTests", dependencies: ["TarwinCounters"],
      path: "tests/TarwinCountersTests"),
  ]
)
