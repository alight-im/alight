// swift-tools-version: 6.2
import PackageDescription

// The scheduler over each architecture's lazy vector units: SVE and SME on
// aarch64, AMX on x64 (Tarwin.md section 12.10 rule 3). TarwinSched keeps
// the per-thread mask and tells its machine which units to save, restore
// and enable; the architecture packages hold the access controls and the
// register copies. This package is the machine side of that boundary. It
// is a package of its own because it joins TarwinSched, which depends on
// no architecture, to the architecture packages. The order of the copies
// is tested hosted against a model of each processor's rules;
// `check-embedded.sh` compiles the kernel code for every target and holds
// it to the kernel profile.
let package = Package(
  name: "TarwinSchedPorts",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSchedPorts", targets: ["TarwinSchedPorts"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-time"),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-rv64"),
    .package(path: "../../tarwin-arch-x64"),
  ],
  targets: [
    // The floating-point status register, which entering streaming mode
    // resets and no other package reads by itself.
    .target(name: "TarwinSchedPortsAsm", dependencies: []),
    .target(
      name: "TarwinSchedPorts",
      dependencies: [
        "TarwinSchedPortsAsm",
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
      ],
      swiftSettings: [.strictMemorySafety()]),
    .testTarget(
      name: "TarwinSchedPortsTests",
      dependencies: [
        "TarwinSchedPorts",
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
      ],
      path: "tests/TarwinSchedPortsTests"),
  ],
  swiftLanguageModes: [.v6])
