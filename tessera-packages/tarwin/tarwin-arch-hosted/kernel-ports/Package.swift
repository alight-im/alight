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
//   `ProtectionKeyHardware`, the kernel's protected data over pages
//   mapped once under that key, its copy gate over the hosted CPU's
//   user-access window, and boot admission evidence derived from each hosted
//   CPU's installed execution, pointer-key, shadow-stack, memory-tagging and
//   speculation controls rather than asserted by the platform profile
//   (sections 25.1, 25.2 and 25.8).
// - `TarwinArchHostedSyscall`: hosted user memory as tarwin-syscall's
//   fault-recoverable `UserCopyPrimitive` (section 10.3), and the hosted
//   machine frame as the trap-body input of the production dispatcher
//   (sections 10.1 and 10.2).
// - `TarwinArchHostedBoot`: the hosted root of trust's register window as
//   tarwin-boot's `TPMFIFORegisters`, the machine entropy instruction as
//   the boot information block's seeded hardware entropy (section 5.2),
//   pinned protected-slot and anti-rollback Names with the slot byte-store
//   adapter (sections 6.4 and 6.5), and the hosted 16550A as tarwin-boot's
//   early-console register transport (sections 4, 6 and 28.5). ACPI tables
//   and start firmware run the production processor inventory and
//   security-first startup drive (sections 6.6 and 6.7), and the firmware
//   framebuffer's exact aperture runs production console admission and
//   rendering (sections 4, 6 and 28.5).
// - `TarwinArchHostedPanic`: the hosted watchdog and stop/reset hardware as
//   tarwin-panic's `PlatformWatchdog` and `PanicPlatform` edges (section 30).
// - `TarwinArchHostedPower`: the hosted idle firmware as tarwin-power's
//   `IdleEntryPort` (sections 12.7 and 26.1).
// - `TarwinArchHostedDevice`: the hosted PCI Express hierarchy as
//   tarwin-device's enumeration access, with the bus walk and function probe
//   of section 19.1 running over it, and the hosted IOMMU as tarwin-device's
//   `DmaTranslation` unit (section 19.4 rule 1): kernel-chosen domains,
//   blocked-then-activated requester bindings, exact-access page
//   installation and the detach/invalidate quarantine sequence, with the
//   machine's own DMA as the evidence of what was installed. The same
//   target carries the hosted wired-line/message-vector controller as
//   tarwin-device's `DeviceInterruptHardware`: vectors born masked,
//   sequence-checked completion and lease-epoch-keyed interrupt-remapping
//   ownership (section 18.2). Its doorbell port maps designated register
//   pages into clients through the machine's write-only user device
//   mappings, with fixed grant slots and invalidating teardown (section
//   22.3). Its mediated-firmware port keeps trusted enumeration's stable
//   ACPI/SCMI service tables, exact lease epochs and scalar answer-shape
//   validation at the final hosted invocation edge (section 19.2).
// - `TarwinArchHostedSched`: the hosted machine boundary and machine counter
//   as tarwin-sched's `SchedulerMachine` and `SchedulerCounterSource`
//   (sections 11.3, 12.10 and 17.1).
// - `TarwinArchHostedMM`: the hosted translation cache as tarwin-mm's
//   `TranslationInvalidator`, with exact ranges widened only as far as the
//   address-space identifier and broadcastless units completed through the
//   machine's remote-call interrupt (sections 13.1 and 18.3), plus the
//   host-page-profile `TranslationFormat` and direct-map table memory that
//   make production `UserPageTable` edits publish, protect, split and remove
//   translations in that same cache.
// - `TarwinArchHostedNVMe`: the hosted NVM Express controller, IOMMU and
//   machine clock as the production NVMe driver's `NVMeAccess` transport
//   (sections 5.2, 19.4 and 20.1), including coherent queue memory,
//   multi-queue layouts and exact teardown invalidation.
// - `TarwinArchHostedDebug`: the hosted UART and NVM Express controller as
//   tarwin-trace's panic-time polled serial and storage boundaries
//   (sections 28.4 and 28.5), with machine-time stalls and the same DMA
//   quarantine order as the production-driver validation composition.
// - `TarwinArchHostedHV`: the hosted stage-two translation, invalidation,
//   guest-execution and cancellation edges as tarwin-hv's production create
//   admission, extent lifetime, creator-thread run state and fixed exit ABI
//   (sections 23.1 through 23.3), and the hosted confidential machine as
//   tarwin-hv's measured donation, vCPU formation, activation, reclaim and
//   attestation lifecycle (section 23.6).
let package = Package(
  name: "TarwinArchHostedKernelPorts",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinArchHostedTrace", targets: ["TarwinArchHostedTrace"]),
    .library(name: "TarwinArchHostedTime", targets: ["TarwinArchHostedTime"]),
    .library(name: "TarwinArchHostedSecurity", targets: ["TarwinArchHostedSecurity"]),
    .library(name: "TarwinArchHostedSyscall", targets: ["TarwinArchHostedSyscall"]),
    .library(name: "TarwinArchHostedBoot", targets: ["TarwinArchHostedBoot"]),
    .library(name: "TarwinArchHostedPanic", targets: ["TarwinArchHostedPanic"]),
    .library(name: "TarwinArchHostedPower", targets: ["TarwinArchHostedPower"]),
    .library(name: "TarwinArchHostedDevice", targets: ["TarwinArchHostedDevice"]),
    .library(name: "TarwinArchHostedSched", targets: ["TarwinArchHostedSched"]),
    .library(name: "TarwinArchHostedMM", targets: ["TarwinArchHostedMM"]),
    .library(name: "TarwinArchHostedNVMe", targets: ["TarwinArchHostedNVMe"]),
    .library(name: "TarwinArchHostedDebug", targets: ["TarwinArchHostedDebug"]),
    .library(name: "TarwinArchHostedHV", targets: ["TarwinArchHostedHV"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(path: "../../tarwin-trace"),
    .package(name: "TarwinDebugImage", path: "../../tarwin-trace/debug-image"),
    .package(path: "../../tarwin-time"),
    .package(path: "../../tarwin-security"),
    .package(name: "TarwinSecurityKernel", path: "../../tarwin-security/security-kernel"),
    .package(path: "../../tarwin-syscall"),
    .package(path: "../../tarwin-boot"),
    .package(name: "Tarboot", path: "../../tarboot"),
    .package(path: "../../tarwin-panic"),
    .package(path: "../../tarwin-power"),
    .package(path: "../../tarwin-device"),
    .package(path: "../../tarwin-object"),
    .package(name: "TarwinDeviceKernel", path: "../../tarwin-device/kernel"),
    .package(path: "../../tarwin-sched"),
    .package(path: "../../tarwin-mm"),
    .package(path: "../../tarwin-hv"),
    .package(name: "TarwinHVNested", path: "../../tarwin-hv/nested"),
    .package(path: "../../drivers/nvme"),
    .package(path: "../../tarwin-block"),
    .package(path: "../../kcore"),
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
    .target(
      name: "TarwinArchHostedSyscall",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
      ]),
    .testTarget(
      name: "TarwinArchHostedSyscallTests",
      dependencies: [
        "TarwinArchHostedSyscall",
        .product(name: "TarwinABI", package: "tarwin-syscall"),
      ]),
    .target(
      name: "TarwinArchHostedBoot",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinBoot", package: "tarwin-boot"),
      ]),
    .testTarget(
      name: "TarwinArchHostedBootTests",
      dependencies: [
        "TarwinArchHostedBoot",
        .product(name: "KCore", package: "kcore"),
      ]),
    // Measured-boot parity checks are the only boot-port tests that drive the
    // Tarboot implementation itself. Keeping that dependency out of the
    // ordinary boot-port target lets hosted port tests compile independently
    // of the firmware implementation they do not use.
    .testTarget(
      name: "TarwinArchHostedFirmwareBootTests",
      dependencies: [
        "TarwinArchHostedBoot",
        .product(name: "KCore", package: "kcore"),
        .product(name: "Tarboot", package: "Tarboot"),
      ]),
    .target(
      name: "TarwinArchHostedPanic",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinPanic", package: "tarwin-panic"),
      ]),
    .testTarget(
      name: "TarwinArchHostedPanicTests",
      dependencies: [
        "TarwinArchHostedPanic",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinPanic", package: "tarwin-panic"),
      ]),
    .target(
      name: "TarwinArchHostedPower",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinPower", package: "tarwin-power"),
      ]),
    .testTarget(
      name: "TarwinArchHostedPowerTests",
      dependencies: [
        "TarwinArchHostedPower",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinPower", package: "tarwin-power"),
      ]),
    .target(
      name: "TarwinArchHostedDevice",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinFirmware", package: "tarwin-device"),
      ]),
    .testTarget(
      name: "TarwinArchHostedDeviceTests",
      dependencies: [
        "TarwinArchHostedDevice",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinDevice", package: "tarwin-device"),
        .product(name: "TarwinDeviceKernel", package: "TarwinDeviceKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinFirmware", package: "tarwin-device"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .target(
      name: "TarwinArchHostedSched",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
      ]),
    .testTarget(
      name: "TarwinArchHostedSchedTests",
      dependencies: [
        "TarwinArchHostedSched",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .target(
      name: "TarwinArchHostedMM",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinArchHostedMMTests",
      dependencies: [
        "TarwinArchHostedMM",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ]),
    .target(
      name: "TarwinArchHostedNVMe",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "NVMeDriver", package: "nvme"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinArchHostedNVMeTests",
      dependencies: [
        "TarwinArchHostedNVMe",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "NVMeDriver", package: "nvme"),
        .product(name: "TarwinBlockWire", package: "tarwin-block"),
      ]),
    // Debug-image validation sits above the NVMe window owner rather than
    // duplicating its coherent-memory quarantine. The serial conformance uses
    // only the machine; both use tarwin-trace's production polled drivers.
    .target(
      name: "TarwinArchHostedDebug",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        "TarwinArchHostedNVMe",
        .product(name: "TarwinDebugImage", package: "TarwinDebugImage"),
      ]),
    .testTarget(
      name: "TarwinArchHostedDebugTests",
      dependencies: [
        "TarwinArchHostedDebug",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinDebugImage", package: "TarwinDebugImage"),
      ]),
    // Section 23's architecture-independent create, run-state and mapping
    // lifecycle over the hosted machine's real stage-two/guest-execution
    // model. This target adapts those hardware edges; it does not duplicate
    // tarwin-hv's admission or transition rules.
    .target(
      name: "TarwinArchHostedHV",
      dependencies: [
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVNested", package: "TarwinHVNested"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "KCore", package: "kcore"),
      ]),
    .testTarget(
      name: "TarwinArchHostedHVTests",
      dependencies: [
        "TarwinArchHostedHV",
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVNested", package: "TarwinHVNested"),
      ]),
  ],
  swiftLanguageModes: [.v6])
