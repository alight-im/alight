// swift-tools-version: 6.0
import PackageDescription

// The kernel's observation points: one place where a kernel path reports an
// event to the per-CPU trace rings (section 28.2) and to the probes attached
// to that event's hook (section 27.3). `TarwinObserve` depends only on the
// trace and probe packages; `TarwinObserveSites` adapts the event types the
// scheduler, system-call, block, file-system and power packages already raise;
// `TarwinObserveNet` puts armed packet and endpoint filter probes behind the
// network worker's filter sites. `TarwinObserveSites` also turns the
// diagnostics the device, system-call, panic, security, memory, hypervisor
// and boot packages raise into section 35 reports on the kernel log, and reports page
// faults, fence signals and the security audit events from the memory, GPU,
// object and security packages' values.
let package = Package(
  name: "TarwinObserve",
  platforms: [.macOS("26.0")],
  products: [
    .library(name: "TarwinObserve", targets: ["TarwinObserve"]),
    .library(name: "TarwinObserveEntries", targets: ["TarwinObserveEntries"]),
    .library(name: "TarwinObserveHosted", targets: ["TarwinObserveHosted"]),
    .library(name: "TarwinObserveSites", targets: ["TarwinObserveSites"]),
    .library(name: "TarwinObserveNet", targets: ["TarwinObserveNet"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-probe"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-block"),
    .package(path: "../../tarwin-net"),
    .package(path: "../../tarwin-power"),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-panic"),
    .package(path: "../../tarwin-security"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-hv"),
    .package(path: "../../trfs"),
    .package(path: "../../tarwin-gpu"),
    .package(path: "../../tarwin-object"),
    .package(path: "../../tarwin-boot"),
    .package(path: "../../tarwin-arch-hosted"),
    .package(name: "TarwinCountersHosted", path: "../counters/hosted"),
  ],
  targets: [
    .target(
      name: "TarwinObserve",
      dependencies: [
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
      ]),
    .target(
      name: "TarwinObserveEntries",
      dependencies: [
        "TarwinObserve",
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
      ]),
    .target(
      name: "TarwinObserveHosted",
      dependencies: [
        "TarwinObserve", "TarwinObserveEntries",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinCountersHosted", package: "TarwinCountersHosted"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
      ]),
    .target(
      name: "TarwinObserveSites",
      dependencies: [
        "TarwinObserve",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinPanic", package: "tarwin-panic"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVCalls", package: "tarwin-hv"),
        .product(name: "TRFS", package: "trfs"),
        .product(name: "TarwinFsWire", package: "trfs"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .target(
      name: "TarwinObserveNet",
      dependencies: [
        "TarwinObserve",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinNet", package: "tarwin-net"),
      ]),
    .testTarget(
      name: "TarwinObserveNetTests",
      dependencies: [
        "TarwinObserve", "TarwinObserveNet",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinNet", package: "tarwin-net"),
      ],
      path: "tests/TarwinObserveNetTests"),
    .testTarget(
      name: "TarwinObserveTests",
      dependencies: [
        "TarwinObserve", "TarwinObserveEntries", "TarwinObserveHosted",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinCountersHosted", package: "TarwinCountersHosted"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
      ],
      path: "tests/TarwinObserveTests"),
    .testTarget(
      name: "TarwinObserveSitesTests",
      dependencies: [
        "TarwinObserve", "TarwinObserveSites",
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinBlock", package: "tarwin-block"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinPanic", package: "tarwin-panic"),
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVCalls", package: "tarwin-hv"),
        .product(name: "TRFS", package: "trfs"),
        .product(name: "TarwinFsWire", package: "trfs"),
        .product(name: "TarwinGPU", package: "tarwin-gpu"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ],
      path: "tests/TarwinObserveSitesTests"),
  ]
)
