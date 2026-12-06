// swift-tools-version: 6.2
import PackageDescription

// Tarwin section 30.3: the recovery session's rules (`TarwinPanic`'s
// `RecoverySession`) joined to what they govern: the slots' boot sets, system
// volumes and protected state (`tarwin-update`, `tarwin-boot`, `trfs`) and the
// previous kernel's panic record (`tarwin-trace`). It is a package of its own
// so that `TarwinPanic` keeps depending on nothing but `kcore` (decisions
// PN-001, PN-044, PN-052); exact panic-evidence validation comes from the
// trace format owner and this package's use of the panic encoding.
let package = Package(
  name: "TarwinPanicRecovery",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinPanicRecovery", targets: ["TarwinPanicRecovery"]),
    .library(name: "TarwinRecoveryHost", targets: ["TarwinRecoveryHost"]),
    .library(name: "TarwinRecoveryInspect", targets: ["TarwinRecoveryInspect"]),
    .executable(name: "tarwin-recover", targets: ["tarwin-recover"]),
    .executable(name: "tarwin-recovery-inspect", targets: ["tarwin-recovery-inspect"]),
  ],
  dependencies: [
    .package(name: "TarwinPanic", path: ".."),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-trace"),
    .package(path: "../../tarwin-trace/debug-image"),
    .package(name: "TarwinSecurity", path: "../../tarwin-security"),
    .package(path: "../../tarwin-security/attest"),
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
        .product(name: "TarwinDebugImage", package: "debug-image"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinAttest", package: "attest"),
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
    // Host renderers for the canonical diagnostic artifacts whose formats
    // this package owns or consumes. They are host-only evidence tools: the
    // kernel export path remains allocation-free and does not format text.
    .target(
      name: "TarwinRecoveryInspect",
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
    .executableTarget(
      name: "tarwin-recovery-inspect",
      dependencies: ["TarwinRecoveryInspect"]),
    // Scrubs, restores and recovers system images and exports panic records of
    // growing size and prints what each cost.
    .executableTarget(
      name: "tarwin-recovery-bench",
      dependencies: [
        "TarwinPanicRecovery", "TarwinRecoveryHost", "TarwinRecoveryInspect",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
    .testTarget(
      name: "TarwinPanicRecoveryTests",
      dependencies: [
        "TarwinPanicRecovery", "TarwinRecoveryHost", "TarwinRecoveryInspect", "tarwin-recover",
        .product(name: "TarwinPanic", package: "TarwinPanic"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinDebugImage", package: "debug-image"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinAttest", package: "attest"),
        .product(name: "TarwinUpdate", package: "tarwin-update"),
        .product(name: "TRFS", package: "trfs"),
      ]),
  ]
)
