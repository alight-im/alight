// swift-tools-version: 6.0
import PackageDescription

// Tarwin section 28.3: the hardware side of `PerformanceSession`. One
// session table for the machine, one counter set per CPU, and the three
// architectures' performance monitoring units behind one protocol.
let package = Package(
  name: "TarwinCounters",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinCounters", targets: ["TarwinCounters"]),
    .library(name: "TarwinCounterCalls", targets: ["TarwinCounterCalls"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-object"),
  ],
  targets: [
    // Register access the freestanding kernel needs and Swift cannot say.
    // Empty on a hosted build.
    .target(name: "TarwinCountersAsm", dependencies: []),
    .target(name: "TarwinCounters", dependencies: ["TarwinCountersAsm"]),
    // The `PerformanceSession` calls on these counters.
    .target(
      name: "TarwinCounterCalls",
      dependencies: [
        "TarwinCounters",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .testTarget(
      name: "TarwinCountersTests", dependencies: ["TarwinCounters"],
      path: "tests/TarwinCountersTests"),
    .testTarget(
      name: "TarwinCounterCallsTests",
      dependencies: [
        "TarwinCounterCalls", "TarwinCounters",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinObject", package: "tarwin-object"),
      ],
      path: "tests/TarwinCounterCallsTests"),
  ]
)
