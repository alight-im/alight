// swift-tools-version: 6.2
import PackageDescription

// Tarwin section 30.3: the recovery session's rules (`TarwinPanic`'s
// `RecoverySession`) joined to what they govern: the slots' boot sets, system
// volumes and protected state (`tarwin-update`, `tarwin-boot`, `trfs`) and the
// previous kernel's panic record (`tarwin-trace`). It is a package of its own
// so that `TarwinPanic` keeps depending on nothing but `kcore` (decisions
// PN-001, PN-044, PN-052); exact panic-evidence reading comes from the
// sibling record composition.
let package = Package(
  name: "TarwinPanicRecovery",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinPanicRecovery", targets: ["TarwinPanicRecovery"]),
    .library(name: "TarwinRecoveryHost", targets: ["TarwinRecoveryHost"]),
    .executable(name: "tarwin-recover", targets: ["tarwin-recover"]),
  ],
  dependencies: [
    .package(name: "TarwinPanic", path: ".."),
    .package(name: "TarwinPanicRecord", path: "../record"),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-trace"),
    .package(path: "../../tarwin-update"),
    .package(path: "../../trfs"),
  ],
  targets: [
    .target(
      name: "TarwinPanicRecovery",
      dependencies: [
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinPanicRecord", package: "TarwinPanicRecord"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    // The host's end of the recovery cable (decision PN-054): it runs on
    // the computer a device in recovery is plugged into, never in a kernel.
    .target(
      name: "TarwinRecoveryHost",
      dependencies: [
        "TarwinPanicRecovery",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
      ]),
    .executableTarget(
      name: "tarwin-recover",
      dependencies: [
        "TarwinRecoveryHost", "TarwinPanicRecovery",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
      ]),
    // Scrubs, restores and recovers system images and exports panic records of
    // growing size and prints what each cost.
    .executableTarget(
      name: "tarwin-recovery-bench",
      dependencies: [
        "TarwinPanicRecovery", "TarwinRecoveryHost",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    .testTarget(
      name: "TarwinPanicRecoveryTests",
      dependencies: [
        "TarwinPanicRecovery", "TarwinRecoveryHost", "tarwin-recover",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
  ]
)
