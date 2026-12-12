// swift-tools-version: 6.2
import PackageDescription

// The memory package over each architecture and its firmware evidence: the
// user translation formats of aarch64, x64 and rv64 for TarwinMM's live page
// table (Tarwin.md sections 13.1 and 13.2), the tagged kernel heap of
// section 14.3 over aarch64's memory tagging, the mapping changes behind the
// unmapped guard pages of section 14.4 over each architecture's kernel tables
// (`tests/LargeRangeProbe*/run.sh` run them on machines), and admission of
// the device-tree or ACPI NUMA statement into the fixed memory-node topology
// first-touch placement consumes. It is a package of its own because it joins
// TarwinMM, which depends on kcore alone, to the architecture packages and
// TarwinBoot's allocation-free firmware source model. The translation
// formats are plain encodings and are tested hosted; the heap binding is
// freestanding kernel code. `check-embedded.sh` compiles everything for
// every target, and `tests/TaggedHeapProbe/run.sh` runs the heap on a
// machine that enforces tags.
let package = Package(
  name: "TarwinMMPorts",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinMMPorts", targets: ["TarwinMMPorts"])],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../kcore"),
    .package(path: "../../tarwin-arch-aarch64"),
    .package(path: "../../tarwin-arch-x64"),
    .package(path: "../../tarwin-arch-rv64"),
    .package(path: "../../tarwin-boot"),
  ],
  targets: [
    .target(
      name: "TarwinMMPorts",
      dependencies: [
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .testTarget(
      name: "TarwinMMPortsTests",
      dependencies: [
        "TarwinMMPorts",
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "KCore", package: "kcore"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ],
      path: "tests/TarwinMMPortsTests"),
  ],
  swiftLanguageModes: [.v6])
