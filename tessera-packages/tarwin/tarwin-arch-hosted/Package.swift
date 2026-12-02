// swift-tools-version: 6.2
import PackageDescription

// `TarwinArchHostedMachine` is the hosted architecture port: virtual CPUs,
// interrupts, stacks and contexts over host threads, on any host. The
// `TarwinArchHosted` host services are per operating system.
var targets: [Target] = [
  // Moving a thread onto another stack, for the per-CPU exception stacks.
  .target(name: "CHostedStack"),
  .target(
    name: "TarwinArchHostedMachine",
    dependencies: ["CHostedStack", .product(name: "KCore", package: "kcore")]),
  .testTarget(
    name: "TarwinArchHostedMachineTests",
    dependencies: ["TarwinArchHostedMachine", .product(name: "KCore", package: "kcore")]),
]

#if os(macOS)
targets += [
  .target(
    name: "CHostDarwin", exclude: ["HostedException.defs"],
    linkerSettings: [.linkedLibrary("bsm")]),
  .target(name: "TarwinArchHosted", dependencies: ["CHostDarwin"]),
  .executableTarget(name: "HostedExceptionProbe", dependencies: ["TarwinArchHosted", "CHostDarwin"]),
  .testTarget(name: "TarwinArchHostedTests", dependencies: ["TarwinArchHosted", "HostedExceptionProbe"]),
]
#elseif os(Linux)
targets += [
  .target(name: "CHostLinux"),
  .target(name: "TarwinArchHosted", dependencies: ["CHostLinux"]),
  .testTarget(name: "TarwinArchHostedTests", dependencies: ["TarwinArchHosted"]),
]
#endif

let package = Package(
  name: "TarwinArchHosted", platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinArchHosted", targets: ["TarwinArchHosted"]),
    .library(name: "TarwinArchHostedMachine", targets: ["TarwinArchHostedMachine"]),
  ],
  dependencies: [.package(path: "../kcore")],
  targets: targets,
  swiftLanguageModes: [.v6])
