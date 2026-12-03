// swift-tools-version: 6.2
import PackageDescription

// The idle states of Tarwin.md sections 26.1 and 12.7 over each
// architecture's own way in: the wait instruction and PSCI `CPU_SUSPEND` on
// aarch64, MONITOR/MWAIT, HLT and the ACPI processor-control ports on x64,
// the wait instruction and SBI `hart_suspend` on rv64; and the frequency
// ports of section 26.4 rule 1: the performance registers of x64 and the
// SBI CPPC extension on rv64. It is a package of its own because it joins
// TarwinPower's `IdleEntryPort` and `PerformanceRequestPort` to the architecture packages, which neither
// side depends on. What a port admits and how it reads the architecture's
// answer are plain functions and are tested hosted; the ports themselves
// are freestanding kernel code, which `check-embedded.sh` compiles for every
// target.
let package = Package(
  name: "TarwinPowerPorts",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinPowerPorts", targets: ["TarwinPowerPorts"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
  ],
  targets: [
    // HLT and the processor-control port read, which Swift cannot state:
    // empty in a hosted build.
    .target(name: "TarwinPowerPortsX64Asm", dependencies: []),
    // The SBI calls of the rv64 frequency port: empty in a hosted build.
    .target(name: "TarwinPowerPortsRv64Asm", dependencies: []),
    .target(
      name: "TarwinPowerPorts",
      dependencies: [
        "TarwinPowerPortsX64Asm",
        "TarwinPowerPortsRv64Asm",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ]),
    .testTarget(
      name: "TarwinPowerPortsTests",
      dependencies: [
        "TarwinPowerPorts",
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
      ]),
  ],
  swiftLanguageModes: [.v6])
