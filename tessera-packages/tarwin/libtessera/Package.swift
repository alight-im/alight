// swift-tools-version: 6.2
import PackageDescription

// LibTessera on Tarwin (Tarwin.md section 31): the typed user-facing surface
// of the kernel. It sits on the train-generated call numbers and the word
// transport of the native backend and adds every LibTessera domain.
let package = Package(
  name: "TarwinLibTessera",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "LibTesseraNative", targets: ["LibTesseraNative"]),
    .library(name: "LibTesseraServiceTransport", targets: ["LibTesseraServiceTransport"]),
  ],
  dependencies: [
    .package(path: "../tarwin-syscall"),
    .package(path: "../tarwin-time"),
    .package(path: "../tarwin-ipc"),
    .package(name: "TarwinIPCKernel", path: "../tarwin-ipc/kernel"),
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-sync"),
    // Tests only: the scheduler state the kernel's synchronous calls switch
    // threads on.
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-mm"),
    .package(name: "TarwinMMCalls", path: "../tarwin-mm/calls"),
    .package(path: "../tarwin-net"),
    // Tests only: the hypervisor domain is run against the kernel's own
    // providers for the section 23.3 calls.
    .package(path: "../tarwin-hv"),
    .package(path: "../tarwin-trace"),
    .package(path: "../tarwin-trace/counters"),
    // Tests only: the kernel's provider, context and object space for the
    // performance-session calls.
    .package(name: "TarwinCounterKernel", path: "../tarwin-trace/counters/session-kernel"),
    .package(path: "../tarwin-probe"),
    // Tests only: the kernel's provider, context and object space for
    // `Probe.attach`.
    .package(name: "TarwinProbeKernel", path: "../tarwin-probe/probe-kernel"),
    // Tests only: the power service bank is run against the kernel's own
    // provider for the section 26 service calls.
    .package(name: "TarwinPowerKernel", path: "../tarwin-power/power-kernel"),
    // Tests only: the work-interval bank is run against the kernel's own
    // object owner and call provider.
    .package(name: "TarwinWorkIntervalKernel", path: "../tarwin-syscall/work-intervals"),
    // Tests only: the device bank is run against the kernel's providers for
    // the section 19 and section 22 calls.
    .package(name: "TarwinDevice", path: "../tarwin-device"),
    .package(name: "TarwinGPU", path: "../tarwin-gpu"),
    .package(name: "TarwinProviders", path: "../tarwin-syscall/providers"),
    // Tests only: both ends of a stream are run against the kernel's Stream
    // objects and its providers for the client's and the device end's calls.
    .package(name: "TarwinStreamKernel", path: "../tarwin-syscall/streams"),
    // The user-space transport adapters implement these production service
    // protocols; tests run both ends through the kernel's channel objects.
    .package(name: "TarwinIPCServices", path: "../tarwin-ipc/services"),
    .package(name: "TarwinChannelCalls", path: "../tarwin-syscall/channel-calls"),
    // Tests only: launch requests are run against the kernel's own provider
    // for the Launch resource's calls.
    .package(name: "TarwinLaunchKernel", path: "../tarwin-syscall/launch"),
    // Tests only: attestation bytes are checked byte-for-byte against the
    // security service's canonical transcript and statement-envelope writers.
    .package(name: "TarwinSecurity", path: "../tarwin-security"),
    .package(name: "TarwinRandom", path: "../tarwin-security/random"),
    .package(name: "LibTesseraTarwin", path: "../../libtessera/app/Backend/Tarwin"),
    .package(
      name: "LibTesseraPortRings", path: "../../libtessera/app/Backend/Tarwin/ring-backend"),
    .package(
      name: "LibTesseraRandom", path: "../../libtessera/app/Backend/Tarwin/random-backend"),
  ],
  targets: [
    // The one instruction that reads the architectural counter (section 17.1).
    .target(name: "LibTesseraCounter"),
    .target(
      name: "LibTesseraNative",
      dependencies: [
        "LibTesseraCounter",
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "LibTesseraPortRings", package: "LibTesseraPortRings"),
        .product(name: "LibTesseraRandom", package: "LibTesseraRandom"),
      ],
      swiftSettings: [.enableExperimentalFeature("Extern")]),
    .target(
      name: "LibTesseraServiceTransport",
      dependencies: [
        "LibTesseraNative",
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCServices", package: "TarwinIPCServices"),
      ]),
    .executableTarget(
      name: "libtessera-bench",
      dependencies: [
        "LibTesseraNative",
        "LibTesseraServiceTransport",
        .product(name: "TarwinIPCServices", package: "TarwinIPCServices"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ],
      path: "Benchmarks/LibTesseraBench"),
    .testTarget(
      name: "LibTesseraNativeTests",
      dependencies: [
        "LibTesseraNative",
        "LibTesseraServiceTransport",
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCObservers", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinIPCKernel", package: "TarwinIPCKernel"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinMMCalls", package: "TarwinMMCalls"),
        .product(name: "TarwinNet", package: "tarwin-net"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinHVCalls", package: "tarwin-hv"),
        .product(name: "TarwinTrace", package: "tarwin-trace"),
        .product(name: "TarwinCounters", package: "counters"),
        .product(name: "TarwinCounterCalls", package: "counters"),
        .product(name: "TarwinCounterKernel", package: "TarwinCounterKernel"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinProbeEntries", package: "tarwin-probe"),
        .product(name: "TarwinProbeKernel", package: "TarwinProbeKernel"),
        .product(name: "TarwinPowerKernel", package: "TarwinPowerKernel"),
        .product(name: "TarwinWorkIntervalKernel", package: "TarwinWorkIntervalKernel"),
        .product(name: "TarwinDevice", package: "TarwinDevice"),
        .product(name: "TarwinGPU", package: "TarwinGPU"),
        .product(name: "TarwinIoCompletion", package: "TarwinDevice"),
        .product(name: "TarwinStreamKernel", package: "TarwinStreamKernel"),
        .product(name: "TarwinIPCServices", package: "TarwinIPCServices"),
        .product(name: "TarwinChannelCalls", package: "TarwinChannelCalls"),
        .product(name: "TarwinLaunchKernel", package: "TarwinLaunchKernel"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinObjectCalls", package: "TarwinProviders"),
        .product(name: "TarwinSyncCalls", package: "TarwinProviders"),
        .product(name: "TarwinCallKernel", package: "TarwinProviders"),
        .product(name: "TarwinTimeKernel", package: "TarwinProviders"),
        .product(name: "TarwinSync", package: "tarwin-sync"),
        .product(name: "TarwinSched", package: "tarwin-sched"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "LibTesseraPortRings", package: "LibTesseraPortRings"),
        .product(name: "TarwinSyscall", package: "tarwin-syscall"),
        .product(name: "TarwinKernelCalls", package: "TarwinProviders"),
        .product(name: "TarwinRandomCore", package: "TarwinRandom"),
        .product(name: "TarwinKernelRandom", package: "TarwinRandom"),
        .product(name: "TarwinRandomCalls", package: "TarwinRandom"),
        .product(name: "TarwinSecurity", package: "TarwinSecurity"),
        .product(name: "TarwinSecurityService", package: "TarwinSecurity"),
        .product(name: "TarwinABI", package: "tarwin-syscall"),
        .product(name: "LibTesseraTarwin", package: "LibTesseraTarwin"),
      ]),
  ])
