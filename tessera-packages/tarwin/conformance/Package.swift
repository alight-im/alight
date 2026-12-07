// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "TarwinConformance",
  platforms: [.macOS(.v26)],
  products: [
    // Trusted laboratory adapters consume ReferenceEvidenceKit as a library;
    // the acceptance controller itself remains the executable below.
    .library(name: "TarwinReferenceEvidence", targets: ["Acceptance"]),
  ],
  dependencies: [
    .package(path: "../tarwin-arch-aarch64"),
    .package(path: "../tarwin-arch-x64"),
    .package(path: "../tarwin-arch-rv64"),
    .package(path: "../tarwin-arch-hosted"),
    .package(path: "../tarwin-mm"),
    .package(path: "../tarwin-ipc"),
    .package(path: "../tarwin-object"),
    .package(path: "../tarwin-sched"),
    .package(path: "../tarwin-time"),
    .package(path: "../tarwin-hv"),
    .package(path: "../tarwin-task"),
    .package(path: "../tarwin-sync"),
    .package(path: "../tarwin-probe"),
    .package(path: "../tarwin-security"),
    .package(path: "../tarwin-power"),
    .package(path: "../tarwin-boot"),
    .package(path: "../tarboot"),
  ],
  targets: [
    .target(
      name: "Acceptance",
      dependencies: [
        "QemuExecutionEvidence",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .target(name: "ProcessControl"),
    .target(name: "LimitSearch"),
    .target(
      name: "QemuExecutionEvidence",
      dependencies: [.product(name: "TarwinSecurity", package: "tarwin-security")]),
    .target(name: "HostSuites", dependencies: ["ProcessControl"]),
    .target(name: "QemuMatrix", dependencies: ["ProcessControl"]),
    .target(
      name: "QemuSuiteAdapter",
      dependencies: [
        "ProcessControl", "QemuExecutionEvidence",
        .product(name: "TarwinSecurity", package: "tarwin-security"),
      ]),
    .target(
      name: "RingFuzz",
      dependencies: [.product(name: "TarwinIPC", package: "tarwin-ipc")]),
    // The conformance guest's heap, built for the host so its behavior and
    // cost are tested without booting a machine. The rest of the guest is
    // Embedded Swift and is built by guest/build.sh.
    .target(name: "GuestHeap", path: "guest/Sources/GuestRuntime", exclude: ["CRuntime.swift"]),
    .executableTarget(name: "tarwin-conformance", dependencies: ["Acceptance"]),
    .executableTarget(name: "tarwin-host-suites", dependencies: ["HostSuites"]),
    .executableTarget(name: "tarwin-qemu-matrix", dependencies: ["QemuMatrix"]),
    .executableTarget(name: "tarwin-qemu-suite-adapter", dependencies: ["QemuSuiteAdapter"]),
    .executableTarget(name: "tarwin-reference-preflight", dependencies: ["Acceptance"]),
    .executableTarget(name: "tarwin-qemu-evidence-preflight", dependencies: ["Acceptance"]),
    .executableTarget(name: "ring-fuzz", dependencies: ["RingFuzz"]),
    .testTarget(
      name: "AcceptanceTests", dependencies: ["Acceptance", "ProcessControl", "QemuExecutionEvidence"], path: "tests/AcceptanceTests"),
    .testTarget(
      name: "LimitSearchTests", dependencies: ["LimitSearch"], path: "tests/LimitSearchTests"),
    .testTarget(
      name: "HostSuitesTests", dependencies: ["Acceptance", "HostSuites"],
      path: "tests/HostSuitesTests"),
    .testTarget(
      name: "GuestEvidenceTests", dependencies: ["Acceptance", "QemuSuiteAdapter", "GuestHeap"],
      path: "tests/GuestEvidenceTests"),
    .testTarget(
      name: "RingFuzzTests", dependencies: ["Acceptance", "RingFuzz"],
      path: "tests/RingFuzzTests"),
    .testTarget(
      name: "ProcessControlTests", dependencies: ["ProcessControl"],
      path: "tests/ProcessControlTests"),
    .testTarget(
      name: "MemoryConformanceTests",
      dependencies: [
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
        .product(name: "TarwinArchRv64", package: "tarwin-arch-rv64"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
      ],
      path: "tests/MemoryConformanceTests"),
    .testTarget(
      name: "ObjectConformanceTests",
      dependencies: [.product(name: "TarwinObject", package: "tarwin-object")],
      path: "tests/ObjectConformanceTests"),
    .testTarget(
      name: "SchedulerConformanceTests",
      dependencies: [.product(name: "TarwinSched", package: "tarwin-sched")],
      path: "tests/SchedulerConformanceTests"),
    .testTarget(
      name: "TimeConformanceTests",
      dependencies: [.product(name: "TarwinTime", package: "tarwin-time")],
      path: "tests/TimeConformanceTests"),
    .testTarget(
      name: "SyncConformanceTests",
      dependencies: [.product(name: "TarwinSync", package: "tarwin-sync")],
      path: "tests/SyncConformanceTests"),
    .testTarget(
      name: "IPCConformanceTests",
      dependencies: [
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
      ],
      path: "tests/IPCConformanceTests"),
    .testTarget(
      name: "LimitsConformanceTests",
      dependencies: [
        "LimitSearch",
        .product(name: "TarwinIPC", package: "tarwin-ipc"),
        .product(name: "TarwinIPCChannels", package: "tarwin-ipc"),
        .product(name: "TarwinObject", package: "tarwin-object"),
        .product(name: "TarwinTime", package: "tarwin-time"),
        .product(name: "TarwinHV", package: "tarwin-hv"),
        .product(name: "TarwinProbe", package: "tarwin-probe"),
        .product(name: "TarwinMM", package: "tarwin-mm"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
        .product(name: "TarwinTaskCore", package: "tarwin-task"),
      ],
      path: "tests/LimitsConformanceTests"),
    .testTarget(
      name: "HypervisorConformanceTests",
      dependencies: [.product(name: "TarwinHV", package: "tarwin-hv")],
      path: "tests/HypervisorConformanceTests"),
    .testTarget(
      name: "PowerConformanceTests",
      dependencies: [
        .product(name: "TarwinPower", package: "tarwin-power"),
        .product(name: "TarwinTime", package: "tarwin-time"),
      ],
      path: "tests/PowerConformanceTests"),
    .testTarget(
      name: "BootConformanceTests",
      dependencies: [
        .product(name: "TarwinBoot", package: "tarwin-boot"),
        .product(name: "Tarboot", package: "tarboot"),
      ],
      path: "tests/BootConformanceTests"),
    .testTarget(
      name: "ProbeConformanceTests",
      dependencies: [.product(name: "TarwinProbe", package: "tarwin-probe")],
      path: "tests/ProbeConformanceTests"),
    .testTarget(
      name: "SecurityConformanceTests",
      dependencies: [
        .product(name: "TarwinSecurity", package: "tarwin-security"),
        .product(name: "TarwinArchAarch64", package: "tarwin-arch-aarch64"),
        .product(name: "TarwinArchX64", package: "tarwin-arch-x64"),
      ],
      path: "tests/SecurityConformanceTests"),
    .testTarget(
      name: "QemuMatrixTests", dependencies: ["ProcessControl", "QemuMatrix"],
      path: "tests/QemuMatrixTests"),
    .testTarget(
      name: "QemuSuiteAdapterTests", dependencies: ["QemuSuiteAdapter", "ProcessControl", "QemuExecutionEvidence"],
      path: "tests/QemuSuiteAdapterTests"),
  ])
