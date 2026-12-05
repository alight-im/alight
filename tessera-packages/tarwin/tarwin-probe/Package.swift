// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TarwinProbe",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinProbe", targets: ["TarwinProbe"]),
    .library(name: "TarwinProbeSecurity", targets: ["TarwinProbeSecurity"]),
    .library(name: "TarwinProbeEntries", targets: ["TarwinProbeEntries"]),
  ],
  dependencies: [
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-security"),
    .package(path: "../tarwin-syscall"),
  ],
  targets: [
    .target(
      name: "TarwinProbe",
      dependencies: [
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .target(
      name: "TarwinProbeSecurity",
      dependencies: [
        "TarwinProbe",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    // The entry trampoline of each architecture, in assembly (PR-045).
    .target(name: "TarwinProbeEntryAsm"),
    .target(
      name: "TarwinProbeEntries", dependencies: ["TarwinProbe", "TarwinProbeEntryAsm"],
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .testTarget(
      name: "TarwinProbeTests",
      dependencies: [
        "TarwinProbe", "TarwinProbeSecurity",
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ],
      path: "tests/TarwinProbeTests"),
  ]
)
