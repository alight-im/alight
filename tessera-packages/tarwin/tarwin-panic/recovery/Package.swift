// swift-tools-version: 6.2
import PackageDescription

// Tarwin section 30.3: the recovery session's rules (`TarwinPanic`'s
// `RecoverySession`) joined to what they govern: the slots' boot sets, system
// volumes and protected state (`tarwin-update`, `tarwin-boot`, `trfs`) and the
// previous kernel's panic record (`tarwin-trace`). It is a package of its own
// so that `TarwinPanic` keeps depending on nothing but `kcore` (decisions
// PN-001, PN-044, PN-052).
let package = Package(
  name: "TarwinPanicRecovery",
  platforms: [.macOS("26.0")],
  products: [.library(name: "TarwinPanicRecovery", targets: ["TarwinPanicRecovery"])],
  dependencies: [
    .package(name: "TarwinPanic", path: ".."),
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
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    // Scrubs, restores and recovers system images and exports panic records of
    // growing size and prints what each cost.
    .executableTarget(
      name: "tarwin-recovery-bench",
      dependencies: [
        "TarwinPanicRecovery",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    .testTarget(
      name: "TarwinPanicRecoveryTests",
      dependencies: [
        "TarwinPanicRecovery",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
  ]
)
