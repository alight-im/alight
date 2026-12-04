// swift-tools-version: 6.2
import PackageDescription

// The hosted machine's firmware as the kernel packages that drive it name
// it. `TarwinArchHostedMachine` depends on kcore alone, so its models have
// the members of a kernel package's port protocols without conforming to
// them. The targets here are those conformances, one per kernel package, so
// a hosted kernel runs that package's own code against the hosted model:
//
// - `TarwinArchHostedTrace`: the firmware error store as tarwin-trace's
//   `ErstPlatform`, and a panic kept in the reserved region and in the
//   store (Tarwin.md section 28.4 rule 2).
// - `TarwinArchHostedTime`: firmware's tables and the event timer's
//   registers as tarwin-time's `FirmwareTableMemory` and `PlatformTimerBus`,
//   and the boot calibration over them (section 17.1).
// - `TarwinArchHostedSecurity`: a protection key as tarwin-security's
//   `ProtectionKeyHardware`, and the kernel's protected data over pages
//   mapped once under that key (section 25.2).
let package = Package(
  name: "TarwinArchHostedKernelPorts",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinArchHostedTrace", targets: ["TarwinArchHostedTrace"]),
    .library(name: "TarwinArchHostedTime", targets: ["TarwinArchHostedTime"]),
    .library(name: "TarwinArchHostedSecurity", targets: ["TarwinArchHostedSecurity"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-trace"),
    .package(path: "../../tarwin-time"),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
  ],
  targets: [
    .target(
      name: "TarwinArchHostedTrace",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
      ]),
    .testTarget(name: "TarwinArchHostedTraceTests", dependencies: ["TarwinArchHostedTrace"]),
    .target(
      name: "TarwinArchHostedTime",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ]),
    .testTarget(name: "TarwinArchHostedTimeTests", dependencies: ["TarwinArchHostedTime"]),
    .target(
      name: "TarwinArchHostedSecurity",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinSecurityKernel", package: "TarwinSecurityKernel"),
      ]),
    .testTarget(
      name: "TarwinArchHostedSecurityTests", dependencies: ["TarwinArchHostedSecurity"]),
  ],
  swiftLanguageModes: [.v6])
