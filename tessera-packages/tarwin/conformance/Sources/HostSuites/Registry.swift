// Host-side suite wiring for Tarwin conformance development.
//
// An entry is a runnable filtered SwiftPM test target in the package that owns
// the mechanism, or an existing executable shell diagnostic such as the QEMU
// integration checks. `relatedCases` is traceability back to the acceptance
// catalog; it never turns a hosted unit test into on-target acceptance evidence.
// Harness-suite entries validate the conformance controller and evidence
// harness itself, so they deliberately carry no acceptance-case traceability.
enum HostSuiteRequirement: String, Equatable, Sendable {
  case apple
  case metal
  case qemu
  case lldb
  case timeout
}

enum HostSuiteExecution: Equatable, Sendable {
  case swiftTest(packagePath: String, filter: String)
  case script(path: String)
}

struct HostSuiteEntry: Equatable, Sendable {
  let id: String
  let suite: String
  let additionalSuites: [String]
  let execution: HostSuiteExecution
  let relatedCases: [String]
  let requirements: [HostSuiteRequirement]
  /// Whether the script takes, as its first argument, a directory to build
  /// and run in. The runner makes an empty one for the run.
  let takesWorkDirectory: Bool
  /// Machine-readable evidence files inside that work directory, relative to
  /// its root. The runner copies them into the entry's evidence directory
  /// before removing the compile or boot scratch around them.
  let workEvidenceFiles: [String]

  // Compatibility projections used by the machine-readable wiring report.
  // For a script they identify the containing package area and script name;
  // the execution enum remains authoritative and prevents treating a shell
  // diagnostic as a SwiftPM filter.
  var packagePath: String {
    switch execution {
    case .swiftTest(let packagePath, _): return packagePath
    case .script(let path):
      guard let slash = path.lastIndex(of: "/") else { return "." }
      return String(path[..<slash])
    }
  }

  var filter: String {
    switch execution {
    case .swiftTest(_, let filter): return filter
    case .script(let path):
      guard let slash = path.lastIndex(of: "/") else { return path }
      return String(path[path.index(after: slash)...])
    }
  }

  init(
    _ id: String, suite: String, package packagePath: String, filter: String,
    relatedCases: [String], additionalSuites: [String] = [],
    requirements: [HostSuiteRequirement] = []
  ) {
    self.init(
      id, suite: suite, execution: .swiftTest(packagePath: packagePath, filter: filter),
      relatedCases: relatedCases, additionalSuites: additionalSuites, requirements: requirements)
  }

  init(
    script id: String, suite: String, path: String, relatedCases: [String],
    additionalSuites: [String] = [], requirements: [HostSuiteRequirement] = [],
    takesWorkDirectory: Bool = false, workEvidenceFiles: [String] = []
  ) {
    self.init(
      id, suite: suite, execution: .script(path: path), relatedCases: relatedCases,
      additionalSuites: additionalSuites, requirements: requirements,
      takesWorkDirectory: takesWorkDirectory, workEvidenceFiles: workEvidenceFiles)
  }

  private init(
    _ id: String, suite: String, execution: HostSuiteExecution, relatedCases: [String],
    additionalSuites: [String], requirements: [HostSuiteRequirement],
    takesWorkDirectory: Bool = false, workEvidenceFiles: [String] = []
  ) {
    self.takesWorkDirectory = takesWorkDirectory
    self.workEvidenceFiles = workEvidenceFiles
    self.id = id
    self.suite = suite
    self.additionalSuites = additionalSuites
    self.execution = execution
    self.relatedCases = relatedCases
    self.requirements = requirements
  }
}

let hostSuiteNames = [
  "objects-ipc", "system-calls", "scheduling", "memory", "allocator",
  "loader-signing", "security", "devices", "gpu", "storage", "network", "hypervisor",
  "power", "boot-update", "probes", "platform", "limits", "scale", "harness",
]

private let objectCases = ["objects.types-rights-signals", "objects.handle-lifetime"]
private let ipcCases = [
  "ipc.channel", "ipc.port", "ipc.ring", "ipc.call", "ipc.cancel", "ipc.peer-death",
]
private let syscallCases = ["syscall.valid-index", "syscall.invalid-index"]
private let schedulerCases = [
  "sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget",
  "sched.inheritance-donation", "sched.work-interval", "sched.heterogeneous-placement",
  "sched.kernel-floating-point", "sched.lazy-extended-vector", "sched.preemption-critical-section",
]
private let memoryCases = [
  "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
  "memory.large-pages", "memory.tags", "memory.sva",
]
private let allocatorCases = [
  "allocator.type-isolation", "allocator.zero-tag-quarantine", "allocator.failure",
]
private let loaderCases = [
  "loader.relocations", "loader.image-integrity", "loader.page-integrity",
  "loader.expiry-revocation", "loader.train-target", "loader.trust-state",
]
private let securityCases = [
  "security.control-flow", "security.shadow-stack", "security.user-memory",
  "security.gated-writer", "security.speculation-cpu-model",
  "security.capability-only", "security.measured-firmware", "security.cpu-admission",
  "security.return-control-flow", "security.indirect-control-flow",
  "security.code-pointer-integrity", "security.attestation-challenge",
  "security.key-isolation",
]
private let deviceCases = [
  "device.dma-isolation", "device.interrupts", "device.restart-under-load",
  "device.hotplug-removal", "device.kmetal-paravirtual-gpu",
]
private let gpuCases = [
  "gpu.memory-charging", "gpu.device-local-aperture", "gpu.fences",
  "gpu.doorbell-revocation", "gpu.address-spaces", "gpu.user-mode-queues",
  "gpu.presentation-deadline", "gpu.device-interface",
]
private let storageCases = [
  "storage.trfs-format-reference", "storage.power-cut", "storage.encryption", "storage.qos",
]
private let networkCases = [
  "net.packetdrill", "net.ipv6", "net.offloads", "net.filters", "net.vpn",
]
private let hypervisorCases = [
  "hv.guest-tessera", "hv.guest-linux", "hv.guest-android", "hv.guest-windows",
  "hv.architecture-suite", "hv.device-assignment", "hv.dirty-log", "hv.access",
  "hv.creator-thread", "hv.register-sets", "hv.cancel-running", "hv.map-protect-unmap",
  "hv.remote-shootdown", "hv.interrupt-routing", "hv.timer-offset", "hv.assignment-iommu",
  "hv.assignment-interrupt", "hv.assignment-mmio", "hv.exit.mmio", "hv.exit.hypercall",
  "hv.exit.system-register", "hv.exit.wait", "hv.exit.exception", "hv.exit.debug",
  "hv.exit.shutdown-reset", "hv.exit.port-io", "hv.guest.pv-clock", "hv.guest.steal-time",
  "hv.guest.spin-yield", "hv.guest.detect", "hv.vhe-stage2", "hv.vgic-its",
  "hv.vgic-ack-eoi", "hv.vgic-masked-pending", "hv.cntvoff", "hv.virtual-timer-ppi",
  "hv.arm-scalar-mmio", "hv.hs-gstage", "hv.imsic", "hv.imsic-guest-file",
  "hv.imsic-claim", "hv.htimedelta", "hv.vstimecmp", "hv.rv-scalar-mmio",
  "hv.rv-compressed-mmio", "hv.vmx-ept", "hv.apicv", "hv.svm-npt", "hv.avic",
  "hv.tsc-offset-scale",
]
private let qemuStageTwoCases = ["hv.vhe-stage2", "hv.hs-gstage", "hv.svm-npt"]
private let qemuStageTwoTimerCases = ["hv.virtual-timer-ppi", "hv.vstimecmp"]
private let platformCases = [
  "platform.driver-boundary", "platform.completion-rings", "platform.no-loadable-modules",
]
private let tvmmCases = [
  "tvmm.snapshot-restore", "tvmm.migration", "tvmm.hotplug", "tvmm.job-limits",
  "tvmm.venus", "tvmm.tvgpu-kmetal", "tvmm.console", "tvmm.pci-msi-msix",
  "tvmm.cpu-topology", "tvmm.direct-boot-tbib", "tvmm.secure-uefi-vtpm",
  "tvmm.block-multiqueue", "tvmm.net-nat-bridge", "tvmm.rng", "tvmm.vsock",
  "tvmm.input", "tvmm.audio", "tvmm.fs-grant-dax", "tvmm.iommu", "tvmm.balloon",
  "tvmm.pmem", "tvmm.ptp", "tvmm.scanout-surfaces", "tvmm.snapshot-incremental",
  "tvmm.cpu-hotplug", "tvmm.kmetal-context-grants", "tvmm.kmetal-clear-blit",
  "tvmm.kmetal-ordered-release", "tvmm.kmetal-quarantine", "tvmm.mosaic-present-deadline",
]
private let androidCases = [
  "android.per-window-surfaces", "android.grant-isolation", "android.input",
  "android.clipboard", "android.notifications", "android.audio", "android.camera-grant",
  "android.file-grant", "android.job-sandbox",
]
private let powerCases = ["power.10000-cycles", "power.connected-standby", "power.wake", "power.thermal"]
private let bootCases = [
  "boot.ab-fallback", "boot.rollback", "boot.recovery", "boot.soft-reboot", "boot.live-update",
]
private let probeCases = [
  "probes.verifier-positive", "probes.verifier-negative", "probes.hooks",
  "probes.signed-native", "probes.resource", "probes.maps-and-rings",
  "probes.helper-isolation",
]
private let traceCases = [
  "trace.log-filter-ring", "trace.perfetto", "trace.counters-ownership",
  "trace.panic-warm-reset", "trace.debug-only", "trace.per-cpu-events", "trace.user-ring",
  "trace.monotonic", "trace.counter-callchains", "trace.crash-report", "trace.debug-dump",
  "trace.stop-all", "trace.release-no-debugger",
]
private let limitCases = [
  "limits.cpus", "limits.physical-memory", "limits.numa-nodes", "limits.processes",
  "limits.threads-default", "limits.threads-policy", "limits.handles-default",
  "limits.handles-policy", "limits.channel-bytes", "limits.channel-handles",
  "limits.queue-default", "limits.queue-option", "limits.port-packets",
  "limits.ring-range-and-power-of-two", "limits.mappings", "limits.memory-object-bytes",
  "limits.timers", "limits.virtual-machines", "limits.vcpus", "limits.probe-instructions",
  "limits.probe-map-entries",
]

// The hosted driver evidence populations. `hosted.*` rows execute in the
// envelope but deliberately stay out of acceptance traceability; every other
// row is an implemented acceptance-catalog key the hosted driver reports.
private let hostedKernelCoreEvidenceCases = [
  "objects.handle-lifetime", "objects.types-rights-signals",
  "ipc.ring", "ipc.channel", "ipc.port", "ipc.call", "ipc.cancel", "ipc.peer-death",
  "hosted.syscall.dispatch-origin-arguments", "hosted.syscall.user-copy-fault-isolation",
  "sched.precedence-starvation", "sched.fairness", "sched.inheritance-donation",
  "sched.work-interval", "sched.heterogeneous-placement", "sched.kernel-floating-point",
  "sched.lazy-extended-vector", "sched.preemption-critical-section", "sched.deadline-admission-budget",
  "time.clock-page", "time.timer-deadlines",
  "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
  "memory.large-pages", "memory.tags", "memory.sva",
  "allocator.type-isolation", "allocator.zero-tag-quarantine", "allocator.failure",
  "loader.relocations", "loader.image-integrity", "loader.page-integrity",
  "loader.expiry-revocation", "loader.train-target", "loader.trust-state",
  "security.control-flow", "security.shadow-stack", "security.return-control-flow",
  "security.indirect-control-flow", "security.code-pointer-integrity", "security.speculation-cpu-model",
  "security.capability-only", "security.measured-firmware", "security.cpu-admission",
  "security.user-memory", "security.gated-writer", "security.key-isolation",
  "security.attestation-challenge",
  "boot.ab-fallback", "boot.rollback", "boot.recovery", "boot.soft-reboot", "boot.live-update",
  "limits.cpus",
]
private let hostedKernelExtendedEvidenceCases = [
  "power.10000-cycles", "power.connected-standby", "power.wake", "power.thermal",
  "device.dma-isolation", "device.interrupts", "device.restart-under-load", "device.hotplug-removal",
  "probes.verifier-positive", "probes.verifier-negative", "probes.hooks",
  "limits.physical-memory", "limits.numa-nodes", "limits.processes", "limits.threads-default", "limits.threads-policy",
  "limits.handles-default", "limits.handles-policy", "limits.channel-bytes", "limits.channel-handles",
  "limits.queue-default", "limits.queue-option", "limits.port-packets",
  "limits.ring-range-and-power-of-two", "limits.mappings", "limits.memory-object-bytes",
  "limits.timers", "limits.virtual-machines", "limits.vcpus", "limits.probe-instructions",
  "limits.probe-map-entries",
  "trace.log-filter-ring", "trace.per-cpu-events", "trace.user-ring", "trace.monotonic",
  "trace.counters-ownership", "trace.counter-callchains", "trace.panic-warm-reset",
]

private func hostedKernelCatalogCases(_ cases: [String]) -> [String] {
  cases.filter { !$0.hasPrefix("hosted.") }
}

private func hostedKernelWorkEvidenceFiles(_ cases: [String]) -> [String] {
  ["evidence/hosted-conformance.tsv"] + cases.map { "evidence/\($0).log" }
}

let hostSuiteEntries: [HostSuiteEntry] = [
  HostSuiteEntry(
    "harness.acceptance", suite: "harness", package: "conformance",
    filter: "AcceptanceTests", relatedCases: []),
  HostSuiteEntry(
    "harness.host-suites", suite: "harness", package: "conformance",
    filter: "HostSuitesTests", relatedCases: []),
  HostSuiteEntry(
    "harness.guest-evidence", suite: "harness", package: "conformance",
    filter: "GuestEvidenceTests", relatedCases: []),
  HostSuiteEntry(
    "harness.process-control", suite: "harness", package: "conformance",
    filter: "ProcessControlTests", relatedCases: []),
  HostSuiteEntry(
    "harness.qemu-matrix", suite: "harness", package: "conformance",
    filter: "QemuMatrixTests", relatedCases: []),
  HostSuiteEntry(
    "harness.qemu-suite-adapter", suite: "harness", package: "conformance",
    filter: "QemuSuiteAdapterTests", relatedCases: []),
  HostSuiteEntry(
    "harness.spec-audit-foundation-verification", suite: "harness",
    package: "documentation/spec-audit/foundation/verification",
    filter: "FoundationSpecAuditVerificationTests", relatedCases: []),
  HostSuiteEntry(
    "harness.spec-audit-systems-verification", suite: "harness",
    package: "documentation/spec-audit/systems/verification",
    filter: "SystemsSpecAuditVerificationTests", relatedCases: []),
  HostSuiteEntry(
    "harness.validation-documentation-verification", suite: "harness",
    package: "documentation/validation/verification",
    filter: "TarwinDocumentationIndexVerificationTests", relatedCases: []),
  HostSuiteEntry(
    script: "harness.compile-queue", suite: "harness",
    path: "conformance/tests/CompileQueueProbe/run.sh", relatedCases: []),
  HostSuiteEntry(
    script: "harness.libtessera-compile-queue", suite: "harness",
    path: "libtessera/Tests/CompileQueueProbe/run.sh", relatedCases: []),
  HostSuiteEntry(
    script: "harness.libtessera-embedded-matrix", suite: "harness",
    path: "libtessera/Tests/EmbeddedMatrixProbe/run.sh", relatedCases: []),
  HostSuiteEntry(
    "conformance.objects", suite: "objects-ipc", package: "conformance",
    filter: "ObjectConformanceTests", relatedCases: objectCases),
  HostSuiteEntry(
    "conformance.ipc", suite: "objects-ipc", package: "conformance",
    filter: "IPCConformanceTests", relatedCases: ipcCases),
  HostSuiteEntry(
    "conformance.ring-fuzz", suite: "objects-ipc", package: "conformance",
    filter: "RingFuzzTests", relatedCases: ["ipc.ring"]),
  HostSuiteEntry(
    "conformance.scheduling", suite: "scheduling", package: "conformance",
    filter: "SchedulerConformanceTests", relatedCases: schedulerCases),
  HostSuiteEntry(
    "conformance.sync", suite: "scheduling", package: "conformance",
    filter: "SyncConformanceTests",
    relatedCases: ["sched.inheritance-donation", "ipc.cancel"]),
  HostSuiteEntry(
    "conformance.time", suite: "scheduling", package: "conformance",
    filter: "TimeConformanceTests",
    relatedCases: ["sched.deadline-admission-budget", "limits.timers"]),
  HostSuiteEntry(
    "conformance.memory", suite: "memory", package: "conformance",
    filter: "MemoryConformanceTests", relatedCases: memoryCases),
  HostSuiteEntry(
    "conformance.limits", suite: "limits", package: "conformance",
    filter: "LimitsConformanceTests", relatedCases: limitCases),
  HostSuiteEntry(
    "conformance.limit-search", suite: "limits", package: "conformance",
    filter: "LimitSearchTests", relatedCases: limitCases),
  HostSuiteEntry(
    "scale.massive", suite: "scale", package: "conformance/scale",
    filter: "ScaleConformanceTests",
    relatedCases: objectCases + ipcCases + schedulerCases + memoryCases + limitCases,
    additionalSuites: [
      "objects-ipc", "scheduling", "memory", "network", "hypervisor", "probes", "limits",
    ]),
  HostSuiteEntry(
    "conformance.security", suite: "security", package: "conformance",
    filter: "SecurityConformanceTests",
    relatedCases: [
      "security.user-memory", "security.gated-writer", "security.speculation-cpu-model",
      "security.cpu-admission", "security.key-isolation",
    ]),
  HostSuiteEntry(
    "conformance.probes", suite: "probes", package: "conformance",
    filter: "ProbeConformanceTests", relatedCases: probeCases),
  HostSuiteEntry(
    "conformance.hypervisor", suite: "hypervisor", package: "conformance",
    filter: "HypervisorConformanceTests", relatedCases: hypervisorCases),
  HostSuiteEntry(
    "conformance.power", suite: "power", package: "conformance",
    filter: "PowerConformanceTests", relatedCases: powerCases),
  HostSuiteEntry(
    "conformance.boot", suite: "boot-update", package: "conformance",
    filter: "BootConformanceTests", relatedCases: bootCases),
  HostSuiteEntry(
    "platform.kcore", suite: "platform", package: "kcore", filter: "KCoreTests",
    relatedCases: platformCases),
  HostSuiteEntry(
    "platform.aarch64", suite: "platform", package: "tarwin-arch-aarch64",
    filter: "TarwinArchAarch64Tests", relatedCases: platformCases),
  HostSuiteEntry(
    "platform.x64", suite: "platform", package: "tarwin-arch-x64",
    filter: "TarwinArchX64Tests", relatedCases: platformCases),
  HostSuiteEntry(
    "platform.rv64", suite: "platform", package: "tarwin-arch-rv64",
    filter: "TarwinArchRv64Tests", relatedCases: platformCases),
  HostSuiteEntry(
    "platform.arch-hosted", suite: "platform", package: "tarwin-arch-hosted",
    filter: "TarwinArchHostedTests", relatedCases: platformCases),
  HostSuiteEntry(
    "objects.core", suite: "objects-ipc", package: "tarwin-object",
    filter: "TarwinObjectTests", relatedCases: objectCases),
  HostSuiteEntry(
    "objects.coverage", suite: "objects-ipc", package: "tarwin-object",
    filter: "ObjectCoverageTests", relatedCases: ["objects.types-rights-signals"]),
  HostSuiteEntry(
    "ipc.core", suite: "objects-ipc", package: "tarwin-ipc",
    filter: "TarwinIPCTests", relatedCases: ipcCases),
  HostSuiteEntry(
    "sync.core", suite: "scheduling", package: "tarwin-sync",
    filter: "TarwinSyncTests",
    relatedCases: ["sched.inheritance-donation", "ipc.cancel"]),
  HostSuiteEntry(
    "sync.hosted", suite: "scheduling", package: "tarwin-sync/hosted",
    filter: "TarwinSyncHostedTests",
    relatedCases: ["sched.inheritance-donation", "ipc.cancel"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "syscall.core", suite: "system-calls", package: "tarwin-syscall",
    filter: "TarwinSyscallTests", relatedCases: syscallCases),
  HostSuiteEntry(
    "syscall.call-index", suite: "system-calls", package: "tarwin-syscall",
    filter: "CallIndexTests", relatedCases: syscallCases + ["train.native-abi"]),
  HostSuiteEntry(
    "syscall.continuous-fuzz", suite: "system-calls", package: "tarwin-syscall",
    filter: "SyscallFuzzTests", relatedCases: ["syscall.continuous-fuzz"]),
  HostSuiteEntry(
    "syscall.providers", suite: "system-calls", package: "tarwin-syscall/providers",
    filter: "TarwinProviderTests",
    relatedCases: syscallCases + objectCases + ["sched.inheritance-donation"]),
  HostSuiteEntry(
    "syscall.channel-calls", suite: "system-calls", package: "tarwin-syscall/channel-calls",
    filter: "TarwinChannelCallTests", relatedCases: syscallCases + ipcCases),
  HostSuiteEntry(
    "syscall.trap-decode", suite: "system-calls", package: "tarwin-syscall/hosted/trap-decode",
    filter: "TarwinTrapDecodeTests", relatedCases: syscallCases),
  HostSuiteEntry(
    "syscall.hosted-transport", suite: "system-calls", package: "tarwin-syscall/hosted",
    filter: "TarwinGateTransportTests", relatedCases: syscallCases, requirements: [.apple]),
  HostSuiteEntry(
    "syscall.hosted-gate", suite: "system-calls", package: "tarwin-syscall/hosted",
    filter: "TarwinHostedGateTests", relatedCases: syscallCases, requirements: [.apple]),
  HostSuiteEntry(
    "syscall.hosted-task", suite: "system-calls", package: "tarwin-syscall/hosted/kernel-gate",
    filter: "HostedTaskTests", relatedCases: syscallCases, requirements: [.apple]),
  HostSuiteEntry(
    "syscall.hosted-kernel-gate", suite: "system-calls", package: "tarwin-syscall/hosted/kernel-gate",
    filter: "TarwinKernelGateTests", relatedCases: syscallCases, requirements: [.apple]),
  HostSuiteEntry(
    "task.core", suite: "system-calls", package: "tarwin-task",
    filter: "TarwinTaskCoreTests", relatedCases: syscallCases),
  HostSuiteEntry(
    "task.protocol", suite: "objects-ipc", package: "tarwin-task",
    filter: "TarwinTaskProtocolTests", relatedCases: objectCases),
  HostSuiteEntry(
    "task.transport", suite: "objects-ipc", package: "tarwin-task",
    filter: "TarwinTaskTransportTests", relatedCases: objectCases + ipcCases),
  HostSuiteEntry(
    "scheduling.core", suite: "scheduling", package: "tarwin-sched",
    filter: "TarwinSchedTests", relatedCases: schedulerCases),
  HostSuiteEntry(
    "time.core", suite: "scheduling", package: "tarwin-time",
    filter: "TarwinTimeTests",
    relatedCases: ["sched.deadline-admission-budget", "limits.timers"]),
  HostSuiteEntry(
    "time.hosted", suite: "scheduling", package: "tarwin-time/hosted",
    filter: "TarwinTimeHostedTests",
    relatedCases: ["sched.deadline-admission-budget", "limits.timers"]),
  HostSuiteEntry(
    "memory.core", suite: "memory", package: "tarwin-mm", filter: "TarwinMMTests",
    relatedCases: memoryCases + allocatorCases, additionalSuites: ["allocator"]),
  HostSuiteEntry(
    "memory.hosted", suite: "memory", package: "tarwin-mm/hosted/TarwinMMHosted",
    filter: "TarwinMMHostedTests", relatedCases: memoryCases),
  HostSuiteEntry(
    "memory.hosted-integration", suite: "memory", package: "tarwin-mm/hosted/Integration",
    filter: "HostedPagerIntegrationTests", relatedCases: memoryCases + storageCases,
    additionalSuites: ["storage"]),
  HostSuiteEntry(
    "loader.core", suite: "loader-signing", package: "tarwin-loader",
    filter: "TarwinLoaderTests", relatedCases: loaderCases),
  HostSuiteEntry(
    "loader.w0", suite: "loader-signing", package: "tarwin-loader/w0",
    filter: "TarwinW0Tests", relatedCases: loaderCases + bootCases),
  HostSuiteEntry(
    "loader.hosted", suite: "loader-signing", package: "tarwin-loader/hosted/TarwinLoaderHosted",
    filter: "TarwinLoaderHostedTests", relatedCases: loaderCases),
  HostSuiteEntry(
    "loader.hosted-integration", suite: "loader-signing",
    package: "tarwin-loader/hosted/integration", filter: "HostedLoaderIntegrationTests",
    relatedCases: loaderCases + syscallCases, additionalSuites: ["system-calls"],
    requirements: [.apple]),
  HostSuiteEntry(
    "security.core", suite: "security", package: "tarwin-security",
    filter: "TarwinSecurityTests", relatedCases: securityCases),
  HostSuiteEntry(
    "security.random", suite: "security", package: "tarwin-security/random",
    filter: "TarwinRandomTests", relatedCases: ["security.key-isolation"]),
  HostSuiteEntry(
    "device.core", suite: "devices", package: "tarwin-device",
    filter: "TarwinDeviceTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "device.gpu", suite: "gpu", package: "tarwin-gpu", filter: "TarwinGPUTests",
    relatedCases: gpuCases + ["device.kmetal-paravirtual-gpu"],
    additionalSuites: ["devices"]),
  HostSuiteEntry(
    "drivers.adreno-gpu", suite: "gpu", package: "drivers/adreno-gpu",
    filter: "AdrenoGPUTests", relatedCases: ["device.kmetal-paravirtual-gpu"],
    additionalSuites: ["devices"]),
  HostSuiteEntry(
    "drivers.metal-gpu", suite: "gpu", package: "drivers/metal-gpu",
    filter: "HostedMetalGPUTests", relatedCases: ["device.kmetal-paravirtual-gpu"],
    additionalSuites: ["devices"], requirements: [.metal]),
  HostSuiteEntry(
    "drivers.mac-audio", suite: "devices", package: "drivers/mac-audio",
    filter: "MacAudioTests", relatedCases: deviceCases, requirements: [.apple]),
  HostSuiteEntry(
    "drivers.mac-display", suite: "gpu", package: "drivers/mac-display",
    filter: "MacDisplayTests", relatedCases: ["device.kmetal-paravirtual-gpu"],
    additionalSuites: ["devices"], requirements: [.metal]),
  HostSuiteEntry(
    "drivers.mac-hid", suite: "devices", package: "drivers/mac-hid",
    filter: "MacHIDTests", relatedCases: deviceCases, requirements: [.apple]),
  HostSuiteEntry(
    "drivers.mac-power", suite: "power", package: "drivers/mac-power",
    filter: "MacPowerTests", relatedCases: powerCases, requirements: [.apple]),
  HostSuiteEntry(
    "drivers.virtio", suite: "devices", package: "drivers/virtio",
    filter: "VirtioGuestTests", relatedCases: deviceCases + networkCases + storageCases),
  HostSuiteEntry(
    "drivers.network-interface", suite: "devices", package: "drivers/network-interface",
    filter: "NetworkInterfaceTests", relatedCases: deviceCases + networkCases,
    additionalSuites: ["network"]),
  HostSuiteEntry(
    "drivers.spi", suite: "devices", package: "drivers/spi",
    filter: "PL022SPITests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.wifi", suite: "devices", package: "drivers/wifi",
    filter: "WiFiDriverTests", relatedCases: deviceCases + networkCases,
    additionalSuites: ["network"]),
  HostSuiteEntry(
    "drivers.ps2", suite: "devices", package: "drivers/ps2", filter: "PS2InputTests",
    relatedCases: ["device.interrupts"]),
  HostSuiteEntry(
    "drivers.nvme", suite: "storage", package: "drivers/nvme",
    filter: "NVMeDriverTests", relatedCases: storageCases),
  HostSuiteEntry(
    "drivers.ufs", suite: "storage", package: "drivers/ufs", filter: "UFSDriverTests",
    relatedCases: storageCases),
  HostSuiteEntry(
    "drivers.usb-storage", suite: "storage", package: "drivers/usb-storage",
    filter: "USBMassStorageTests", relatedCases: storageCases),
  HostSuiteEntry(
    "drivers.tvgpu", suite: "gpu", package: "drivers/tvgpu",
    filter: "TvGpuGuestTests",
    relatedCases: ["device.kmetal-paravirtual-gpu", "gpu.device-interface"],
    additionalSuites: ["devices"]),
  HostSuiteEntry(
    "drivers.tvgpu-metal", suite: "gpu", package: "drivers/tvgpu",
    filter: "MosaicMetalTests",
    relatedCases: ["device.kmetal-paravirtual-gpu", "tvmm.mosaic-present-deadline"],
    additionalSuites: ["devices"], requirements: [.metal]),
  HostSuiteEntry(
    "block.core", suite: "storage", package: "tarwin-block",
    filter: "TarwinBlockTests", relatedCases: storageCases),
  HostSuiteEntry(
    "block.hosted", suite: "storage", package: "tarwin-block/hosted/tarwin-block-hosted",
    filter: "TarwinBlockHostedTests", relatedCases: storageCases),
  HostSuiteEntry(
    "block.kernel-ports", suite: "storage", package: "tarwin-block/kernel-ports",
    filter: "TarwinBlockKernelTests",
    relatedCases: ["ipc.port", "objects.handle-lifetime", "platform.completion-rings"],
    additionalSuites: ["objects-ipc", "platform"]),
  HostSuiteEntry(
    "trfs.core", suite: "storage", package: "trfs", filter: "TRFSTests",
    relatedCases: storageCases),
  HostSuiteEntry(
    "storage.removable-archives", suite: "storage", package: "trfs", filter: "FATTests",
    relatedCases: storageCases),
  HostSuiteEntry(
    "storage.netfs", suite: "storage", package: "trfs", filter: "NetFSTests",
    relatedCases: storageCases),
  HostSuiteEntry(
    "storage.hosted", suite: "storage", package: "trfs/hosted/trfs-hosted",
    filter: "TRFSHostedTests", relatedCases: storageCases),
  HostSuiteEntry(
    "storage.external-reference", suite: "storage", package: "trfs/external-reference",
    filter: "ExternalReferenceTests", relatedCases: ["storage.trfs-format-reference", "storage.encryption"]),
  HostSuiteEntry(
    "network.core", suite: "network", package: "tarwin-net", filter: "TarwinNetTests",
    relatedCases: networkCases),
  HostSuiteEntry(
    "network.hosted", suite: "network", package: "tarwin-net/hosted/tarwin-net-hosted",
    filter: "TarwinNetHostedTests", relatedCases: networkCases),
  HostSuiteEntry(
    "hypervisor.calls", suite: "hypervisor", package: "tarwin-hv",
    filter: "TarwinHVCallTests", relatedCases: hypervisorCases),
  HostSuiteEntry(
    "hypervisor.port", suite: "hypervisor", package: "tarwin-hv",
    filter: "TarwinHVPortTests", relatedCases: hypervisorCases + tvmmCases),
  HostSuiteEntry(
    "hypervisor.core", suite: "hypervisor", package: "tarwin-hv", filter: "TarwinHVTests",
    relatedCases: hypervisorCases),
  HostSuiteEntry(
    "tvmm.core", suite: "hypervisor", package: "tvmm", filter: "TVMMTests",
    relatedCases: tvmmCases + androidCases, additionalSuites: ["gpu"]),
  HostSuiteEntry(
    "power.core", suite: "power", package: "tarwin-power", filter: "TarwinPowerTests",
    relatedCases: powerCases),
  HostSuiteEntry(
    "power.calls", suite: "power", package: "tarwin-power", filter: "TarwinPowerCallsTests",
    relatedCases: powerCases),
  HostSuiteEntry(
    "boot.kernel", suite: "boot-update", package: "tarwin-boot",
    filter: "TarwinBootTests", relatedCases: bootCases),
  HostSuiteEntry(
    "boot.loader", suite: "boot-update", package: "tarboot", filter: "TarbootTests",
    relatedCases: bootCases),
  HostSuiteEntry(
    "probes.core", suite: "probes", package: "tarwin-probe",
    filter: "TarwinProbeTests", relatedCases: probeCases),
  HostSuiteEntry(
    "probes.compiler", suite: "probes", package: "tarwin-probe/compiler",
    filter: "ProbeAnalysisTests", relatedCases: probeCases),
  HostSuiteEntry(
    "probes.frontend", suite: "probes", package: "tarwin-probe/compiler",
    filter: "ProbeFrontendTests",
    relatedCases: ["probes.verifier-positive", "probes.verifier-negative"]),
  HostSuiteEntry(
    "probes.link", suite: "probes", package: "tarwin-probe/compiler",
    filter: "ProbeLinkTests", relatedCases: ["probes.signed-native", "probes.helper-isolation"]),
  HostSuiteEntry(
    "trace.core", suite: "probes", package: "tarwin-trace", filter: "TarwinTraceTests",
    relatedCases: traceCases),
  HostSuiteEntry(
    "trace.debug-image", suite: "probes", package: "tarwin-trace/debug-image",
    filter: "TarwinDebugImageTests",
    relatedCases: ["trace.debug-dump", "trace.stop-all", "trace.release-no-debugger"]),
  HostSuiteEntry(
    "trace.perfetto-export", suite: "probes", package: "tarwin-trace/export",
    filter: "PerfettoExportTests", relatedCases: ["trace.perfetto", "trace.monotonic"]),
  HostSuiteEntry(
    "trace.observe", suite: "probes", package: "tarwin-trace/observe",
    filter: "TarwinObserveTests",
    relatedCases: ["probes.hooks", "probes.resource", "trace.per-cpu-events"]),
  HostSuiteEntry(
    "trace.observe-sites", suite: "probes", package: "tarwin-trace/observe",
    filter: "TarwinObserveSitesTests", relatedCases: ["probes.hooks", "trace.per-cpu-events"]),
  HostSuiteEntry(
    "integration.hosted-io", suite: "storage", package: "conformance/hosted-e2e",
    filter: "HostedIOChecksTests", relatedCases: storageCases + networkCases + syscallCases,
    additionalSuites: ["network", "system-calls"], requirements: [.apple]),
  HostSuiteEntry(
    script: "integration.hosted-io-preflight", suite: "boot-update",
    path: "conformance/hosted-e2e/check.sh",
    relatedCases: ["boot.recovery", "storage.trfs-format-reference"],
    additionalSuites: ["storage"], requirements: [.apple]),
  HostSuiteEntry(
    "integration.tarwind-hosted", suite: "system-calls", package: "conformance/tarwind-hosted",
    filter: "HostedConformanceTests", relatedCases: syscallCases + deviceCases,
    additionalSuites: ["devices"], requirements: [.apple]),
  HostSuiteEntry(
    "integration.tarwind-kernel", suite: "system-calls", package: "../tessera/build/tarwin-hosted",
    filter: "TarwindKernelTests",
    relatedCases: objectCases + syscallCases + [
      "ipc.port", "ipc.cancel", "sched.precedence-starvation", "sched.deadline-admission-budget",
      "sched.inheritance-donation", "memory.cow", "memory.compression-swap", "memory.purge-jetsam",
      "storage.trfs-format-reference", "net.filters", "loader.page-integrity", "loader.image-integrity",
      "security.capability-only",
    ],
    additionalSuites: [
      "objects-ipc", "scheduling", "memory", "storage", "network", "loader-signing", "security",
    ],
    requirements: [.apple]),
  HostSuiteEntry(
    script: "integration.hosted-kernel-conformance", suite: "system-calls",
    path: "conformance/check-hosted-kernel-conformance.sh",
    relatedCases: hostedKernelCatalogCases(hostedKernelCoreEvidenceCases),
    additionalSuites: [
      "objects-ipc", "scheduling", "memory", "allocator", "loader-signing", "security", "boot-update", "limits",
    ],
    requirements: [.apple], takesWorkDirectory: true,
    workEvidenceFiles: hostedKernelWorkEvidenceFiles(hostedKernelCoreEvidenceCases)),
  HostSuiteEntry(
    script: "integration.hosted-kernel-extended-conformance", suite: "system-calls",
    path: "conformance/check-hosted-kernel-extended-conformance.sh",
    relatedCases: hostedKernelCatalogCases(hostedKernelExtendedEvidenceCases),
    additionalSuites: ["devices", "power", "probes", "limits"],
    requirements: [.apple], takesWorkDirectory: true,
    workEvidenceFiles: hostedKernelWorkEvidenceFiles(hostedKernelExtendedEvidenceCases)),
  HostSuiteEntry(
    "platform.arch-hosted-machine", suite: "platform", package: "tarwin-arch-hosted",
    filter: "TarwinArchHostedMachineTests", relatedCases: platformCases + ["limits.numa-nodes"],
    additionalSuites: ["scheduling", "limits"]),
  HostSuiteEntry(
    "syscall.libtessera-native", suite: "system-calls", package: "libtessera",
    filter: "LibTesseraNativeTests", relatedCases: syscallCases),
  HostSuiteEntry(
    "syscall.libtessera-native-backend", suite: "system-calls",
    package: "../libtessera/app/Backend/Tarwin",
    filter: "NativeEntryTests",
    relatedCases: syscallCases + objectCases + ["train.native-abi"],
    additionalSuites: ["objects-ipc"]),
  HostSuiteEntry(
    "ipc.libtessera-port-rings", suite: "objects-ipc",
    package: "../libtessera/app/Backend/Tarwin/ring-backend",
    filter: "NativeRingTests", relatedCases: ["ipc.port", "ipc.ring", "train.native-abi"],
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "syscall.libtessera-random-backend", suite: "system-calls",
    package: "../libtessera/app/Backend/Tarwin/random-backend",
    filter: "NativeRandomTests", relatedCases: syscallCases + ["train.native-abi"]),
  HostSuiteEntry(
    "loader.libtessera-hosted-image", suite: "loader-signing",
    package: "../libtessera/app/Backend/Tarwin/hosted/TarwinHostedImage",
    filter: "TarwinHostedImageTests",
    relatedCases: ["loader.image-integrity", "loader.page-integrity", "train.native-abi"],
    additionalSuites: ["system-calls", "platform"]),
  HostSuiteEntry(
    "fuzz.core", suite: "system-calls", package: "conformance/fuzz", filter: "FuzzCoreTests",
    relatedCases: ["syscall.continuous-fuzz", "ring.continuous-fuzz"],
    additionalSuites: ["objects-ipc"]),
  HostSuiteEntry(
    "fuzz.syscall-entry", suite: "system-calls", package: "conformance/fuzz",
    filter: "SyscallEntryFuzzTests", relatedCases: syscallCases + ["syscall.continuous-fuzz"]),
  HostSuiteEntry(
    "fuzz.memory", suite: "system-calls", package: "conformance/fuzz",
    filter: "MemoryFuzzTests", relatedCases: memoryCases + ["syscall.continuous-fuzz"],
    additionalSuites: ["memory"]),
  HostSuiteEntry(
    "fuzz.image", suite: "loader-signing", package: "conformance/fuzz",
    filter: "ImageFuzzTests", relatedCases: ["loader.image-integrity", "loader.relocations"]),
  HostSuiteEntry(
    "fuzz.net", suite: "network", package: "conformance/fuzz", filter: "NetFuzzTests",
    relatedCases: ["net.packetdrill", "net.ipv6", "net.filters"]),
  HostSuiteEntry(
    "fuzz.filesystem", suite: "storage", package: "conformance/fuzz",
    filter: "FileSystemFuzzTests", relatedCases: ["storage.trfs-format-reference"]),
  HostSuiteEntry(
    "image.core", suite: "loader-signing", package: "tarwin-image",
    filter: "TarwinImageTests", relatedCases: ["loader.image-integrity"],
    additionalSuites: ["boot-update"]),
  HostSuiteEntry(
    "image.link", suite: "loader-signing", package: "tarwin-image",
    filter: "TarwinImageLinkTests", relatedCases: ["loader.relocations", "loader.image-integrity"],
    additionalSuites: ["boot-update"]),
  HostSuiteEntry(
    "drivers.input", suite: "devices", package: "drivers/input", filter: "HIDInputTests",
    relatedCases: ["device.hotplug-removal", "device.restart-under-load"]),
  HostSuiteEntry(
    "drivers.rtc", suite: "devices", package: "drivers/rtc",
    filter: "RealTimeClockDriverTests",
    relatedCases: ["device.interrupts", "device.restart-under-load"],
    additionalSuites: ["power"]),
  HostSuiteEntry(
    "drivers.native-rtc", suite: "devices", package: "drivers/rtc",
    filter: "NativeRealTimeClockTests",
    relatedCases: ["platform.driver-boundary", "device.interrupts", "power.wake"],
    additionalSuites: ["power", "platform"]),
  HostSuiteEntry(
    "trace.panic", suite: "probes", package: "tarwin-panic", filter: "TarwinPanicTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report"]),
  HostSuiteEntry(
    "boot.update", suite: "boot-update", package: "tarwin-update",
    filter: "TarwinUpdateTests", relatedCases: bootCases + ["loader.train-target"],
    additionalSuites: ["loader-signing"]),
  HostSuiteEntry(
    "boot.chain-evidence", suite: "boot-update", package: "conformance/e2e",
    filter: "BootChainEvidenceTests", relatedCases: bootCases),
  HostSuiteEntry(
    "fuzz.hypervisor", suite: "hypervisor", package: "conformance/fuzz",
    filter: "HypervisorFuzzTests", relatedCases: hypervisorCases),
  HostSuiteEntry(
    "fuzz.hardening", suite: "security", package: "conformance/fuzz",
    filter: "HardeningFuzzTests",
    relatedCases: ["security.gated-writer", "security.code-pointer-integrity"]),
  HostSuiteEntry(
    "fuzz.panic", suite: "probes", package: "conformance/fuzz", filter: "PanicFuzzTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report"]),
  HostSuiteEntry(
    "fuzz.probe", suite: "probes", package: "conformance/fuzz", filter: "ProbeFuzzTests",
    relatedCases: ["probes.signed-native", "probes.helper-isolation", "probes.maps-and-rings"]),
  HostSuiteEntry(
    "fuzz.probe-verifier", suite: "probes", package: "conformance/fuzz",
    filter: "ProbeVerifierFuzzTests",
    relatedCases: ["probes.verifier-positive", "probes.verifier-negative"]),
  HostSuiteEntry(
    "fuzz.probe-verified-admission", suite: "probes", package: "conformance/fuzz",
    filter: "ProbeVerifiedAdmissionFuzzTests",
    relatedCases: ["probes.verifier-positive", "probes.verifier-negative", "probes.signed-native"]),
  HostSuiteEntry(
    "fuzz.boot", suite: "boot-update", package: "conformance/fuzz", filter: "BootFuzzTests",
    relatedCases: ["boot.ab-fallback", "boot.rollback"]),
  HostSuiteEntry(
    "fuzz.update", suite: "boot-update", package: "conformance/fuzz", filter: "UpdateFuzzTests",
    relatedCases: bootCases + ["loader.train-target"], additionalSuites: ["loader-signing"]),
  HostSuiteEntry(
    "fuzz.packaging", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.packaging-planning", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingPlanningFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.packaging-archive", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingArchiveFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.packaging-evidence", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingEvidenceFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.packaging-evidence-set", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingEvidenceSetFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.packaging-inventory", suite: "boot-update", package: "conformance/fuzz",
    filter: "PackagingInventoryFuzzTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    "fuzz.power-wakelocks", suite: "power", package: "conformance/fuzz",
    filter: "PowerFuzzTests", relatedCases: powerCases),
  HostSuiteEntry(
    "ipc.kernel", suite: "objects-ipc", package: "tarwin-ipc/kernel",
    filter: "TarwinIPCKernelTests", relatedCases: ipcCases),
  HostSuiteEntry(
    "ipc.ring-memory", suite: "objects-ipc", package: "tarwin-ipc/ring-memory",
    filter: "TarwinIPCMemoryTests", relatedCases: ["ipc.ring"]),
  HostSuiteEntry(
    "loader.protected", suite: "loader-signing",
    package: "tarwin-loader/hosted/TarwinLoaderProtected", filter: "TarwinLoaderProtectedTests",
    relatedCases: ["loader.page-integrity", "loader.image-integrity"]),
  HostSuiteEntry(
    "trace.panic-entry", suite: "probes", package: "tarwin-panic",
    filter: "TarwinPanicEntryTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report", "trace.stop-all"]),
  HostSuiteEntry(
    "trace.watchdog-entry", suite: "probes", package: "tarwin-panic",
    filter: "TarwinWatchdogEntryTests",
    relatedCases: ["diagnostic.TARWIN-P0006", "trace.panic-warm-reset", "trace.crash-report"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "trace.panic-hosted", suite: "probes", package: "tarwin-panic/tests/HostedPanic",
    filter: "HostedPanicTests", relatedCases: ["trace.panic-warm-reset", "trace.crash-report"]),
  HostSuiteEntry(
    "trace.panic-critical-entry", suite: "probes", package: "tarwin-panic",
    filter: "TarwinCriticalEntryTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report", "trace.stop-all"]),
  HostSuiteEntry(
    "power.devices", suite: "power", package: "tarwin-power",
    filter: "TarwinPowerDevicesTests", relatedCases: ["power.10000-cycles", "power.wake"]),
  HostSuiteEntry(
    "power.policy", suite: "power", package: "tarwin-power",
    filter: "TarwinPowerPolicyTests", relatedCases: powerCases),
  HostSuiteEntry(
    "power.firmware", suite: "power", package: "tarwin-power",
    filter: "TarwinPowerFirmwareTests", relatedCases: ["power.10000-cycles", "power.thermal"]),
  HostSuiteEntry(
    "power.acpi", suite: "power", package: "tarwin-power",
    filter: "TarwinPowerACPITests", relatedCases: ["power.10000-cycles", "power.thermal"]),
  HostSuiteEntry(
    "power.hosted", suite: "power", package: "tarwin-power",
    filter: "TarwinPowerHostedTests", relatedCases: ["power.10000-cycles", "power.wake"]),
  HostSuiteEntry(
    "power.log", suite: "power", package: "tarwin-power/log",
    filter: "TarwinPowerLogTests", relatedCases: powerCases),
  HostSuiteEntry(
    "power.kernel", suite: "power", package: "tarwin-power/power-kernel",
    filter: "TarwinPowerKernelTests", relatedCases: powerCases),
  HostSuiteEntry(
    "security.entitlement-parity", suite: "security", package: "tarwin-security",
    filter: "EntitlementParityTests", relatedCases: ["security.capability-only"]),
  HostSuiteEntry(
    "security.hosted", suite: "security", package: "tarwin-security/hosted",
    filter: "TarwinSecurityHostedTests", relatedCases: ["security.key-isolation"]),
  HostSuiteEntry(
    "syscall.call-kernel", suite: "system-calls", package: "tarwin-syscall/providers",
    filter: "TarwinCallKernelTests", relatedCases: syscallCases + objectCases),
  HostSuiteEntry(
    "trace.observe-net", suite: "probes", package: "tarwin-trace/observe",
    filter: "TarwinObserveNetTests",
    relatedCases: ["probes.hooks", "probes.hook.packet", "probes.hook.endpoint", "trace.per-cpu-events"]),
  HostSuiteEntry(
    "fuzz.ring-peer", suite: "objects-ipc", package: "conformance/fuzz",
    filter: "RingPeerFuzzTests", relatedCases: ["ipc.ring", "ring.continuous-fuzz"]),
  HostSuiteEntry(
    "fuzz.object-handles", suite: "objects-ipc", package: "conformance/fuzz",
    filter: "ObjectFuzzTests", relatedCases: objectCases),
  HostSuiteEntry(
    "drivers.usb", suite: "devices", package: "drivers/usb", filter: "UsbHostTests",
    relatedCases: ["device.hotplug-removal", "device.restart-under-load"]),
  HostSuiteEntry(
    "drivers.native-usb", suite: "devices", package: "drivers/usb",
    filter: "NativeUsbHostTests",
    relatedCases: ["platform.driver-boundary", "device.interrupts", "device.dma-isolation"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "drivers.usb4", suite: "devices", package: "drivers/usb4", filter: "Usb4Tests",
    relatedCases: ["device.hotplug-removal", "device.interrupts"]),
  HostSuiteEntry(
    "drivers.usb-debug", suite: "devices", package: "drivers/usb", filter: "UsbDebugTests",
    relatedCases: ["device.interrupts", "device.restart-under-load"]),
  HostSuiteEntry(
    "drivers.platform", suite: "devices", package: "drivers/platform",
    filter: "PlatformDevicesTests", relatedCases: ["device.interrupts", "device.restart-under-load"]),
  HostSuiteEntry(
    "platform.kernel-profile", suite: "platform", package: "kcore",
    filter: "KernelProfileCheckTests", relatedCases: ["train.kernel-profile"]),
  HostSuiteEntry(
    "trfs.block", suite: "storage", package: "trfs", filter: "TRFSBlockTests",
    relatedCases: storageCases),
  HostSuiteEntry(
    script: "platform.embedded-compile", suite: "platform",
    path: "conformance/check-embedded.sh",
    relatedCases: ["train.kernel-profile", "train.layers"]),
  HostSuiteEntry(
    script: "platform.entry-assembly", suite: "platform",
    path: "conformance/check-entry-assembly.sh",
    relatedCases: ["security.control-flow", "security.shadow-stack", "train.kernel-profile"]),
  HostSuiteEntry(
    script: "integration.qemu-stage-two", suite: "hypervisor",
    path: "conformance/check-guest-entry.sh",
    relatedCases: qemuStageTwoCases + ["hv.vmx-ept"] + qemuStageTwoTimerCases,
    additionalSuites: ["platform"], requirements: [.qemu]),
  HostSuiteEntry(
    script: "integration.qemu-limits-guest", suite: "limits",
    path: "conformance/check-limits-guest.sh",
    relatedCases: [
      "limits.cpus", "limits.physical-memory", "limits.numa-nodes", "limits.processes", "limits.threads-default",
      "limits.threads-policy",
      "limits.handles-default", "limits.handles-policy", "limits.channel-bytes",
      "limits.channel-handles", "limits.queue-default", "limits.queue-option",
      "limits.port-packets", "limits.ring-range-and-power-of-two", "limits.mappings",
      "limits.memory-object-bytes",
      "limits.timers", "limits.virtual-machines", "limits.vcpus", "limits.probe-instructions",
      "limits.probe-map-entries",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-objects-ipc-guest", suite: "objects-ipc",
    path: "conformance/check-objects-ipc-guest.sh",
    relatedCases: [
      "objects.types-rights-signals", "objects.handle-lifetime", "ipc.channel", "ipc.port",
      "ipc.ring", "ipc.call", "ipc.cancel", "ipc.peer-death",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-scheduling-guest", suite: "scheduling",
    path: "conformance/check-scheduling-guest.sh",
    relatedCases: [
      "sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget",
      "sched.inheritance-donation", "sched.work-interval", "sched.heterogeneous-placement",
      "sched.kernel-floating-point", "sched.lazy-extended-vector",
      "time.clock-page", "time.timer-deadlines",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-preemption-guest", suite: "scheduling",
    path: "conformance/check-preemption-guest.sh",
    relatedCases: ["sched.preemption-critical-section"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-allocator-guest", suite: "memory",
    path: "conformance/check-allocator-guest.sh",
    relatedCases: [
      "allocator.type-isolation", "allocator.zero-tag-quarantine", "allocator.failure",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-probes-guest", suite: "probes",
    path: "conformance/check-probes-guest.sh",
    relatedCases: [
      "probes.verifier-positive", "probes.verifier-negative", "probes.hooks",
      "probes.overhead", "probes.signed-native", "probes.resource",
      "probes.maps-and-rings", "probes.helper-isolation",
      "probes.hook.tracepoint",
      "probes.hook.function", "probes.hook.scheduler", "probes.hook.syscall",
      "probes.hook.block-file", "probes.hook.packet", "probes.hook.endpoint",
      "probes.hook.audit",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-loader-guest", suite: "loader-signing",
    path: "conformance/check-loader-guest.sh", relatedCases: loaderCases,
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-security-guest", suite: "security",
    path: "conformance/check-security-guest.sh",
    relatedCases: [
      "security.capability-only", "security.cpu-admission",
      "security.speculation-cpu-model", "security.key-isolation",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-trace-guest", suite: "probes",
    path: "conformance/check-trace-guest.sh",
    relatedCases: [
      "trace.log-filter-ring", "trace.counters-ownership", "trace.per-cpu-events",
      "trace.user-ring", "trace.monotonic", "trace.counter-callchains", "trace.crash-report",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-devices-guest", suite: "devices",
    path: "conformance/check-devices-guest.sh",
    relatedCases: ["device.dma-isolation", "device.interrupts"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-device-restart-guest", suite: "devices",
    path: "conformance/check-device-restart-guest.sh",
    relatedCases: ["device.restart-under-load"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-device-hotplug-guest", suite: "devices",
    path: "conformance/check-device-hotplug-guest.sh",
    relatedCases: ["device.hotplug-removal"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-memory-guest", suite: "memory",
    path: "conformance/check-memory-guest.sh",
    relatedCases: [
      "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
      "memory.large-pages", "memory.tags", "memory.sva",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-gpu-guest", suite: "gpu",
    path: "conformance/check-gpu-guest.sh",
    relatedCases: [
      "gpu.memory-charging", "gpu.device-local-aperture", "gpu.fences",
      "gpu.doorbell-revocation", "gpu.address-spaces", "gpu.user-mode-queues",
      "gpu.presentation-deadline", "gpu.device-interface", "device.kmetal-paravirtual-gpu",
    ],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-network-guest", suite: "network",
    path: "conformance/check-network-guest.sh", relatedCases: ["net.packetdrill"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-power-guest", suite: "power",
    path: "conformance/check-power-guest.sh", relatedCases: powerCases,
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-boot-guest", suite: "boot-update",
    path: "conformance/check-boot-guest.sh", relatedCases: ["boot.ab-fallback"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-syscalls-guest", suite: "system-calls",
    path: "conformance/check-syscalls-guest.sh",
    relatedCases: ["syscall.valid-index", "syscall.invalid-index"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-storage", suite: "storage",
    path: "conformance/check-storage-guest.sh", relatedCases: ["storage.trfs-format-reference"] + qemuStageTwoCases,
    additionalSuites: ["hypervisor"], requirements: [.qemu]),
  HostSuiteEntry(
    script: "integration.qemu-storage-suite-guest", suite: "storage",
    path: "conformance/check-storage-suite-guest.sh",
    relatedCases: ["storage.power-cut", "storage.encryption", "storage.qos"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-dump-guest", suite: "probes",
    path: "conformance/check-dump-guest.sh",
    relatedCases: ["trace.debug-dump"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-stop-guest", suite: "probes",
    path: "conformance/check-stop-guest.sh",
    relatedCases: ["trace.stop-all"], requirements: [.qemu, .lldb, .timeout]),
  HostSuiteEntry(
    script: "integration.qemu-metal-guest", suite: "gpu",
    path: "conformance/check-metal-guest.sh",
    relatedCases: ["device.kmetal-paravirtual-gpu", "tvmm.tvgpu-kmetal", "tvmm.mosaic-present-deadline"],
    additionalSuites: ["hypervisor"], requirements: [.metal, .qemu]),
  HostSuiteEntry(
    "trace.panic-record", suite: "probes", package: "tarwin-panic/record",
    filter: "TarwinPanicRecordTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report"]),
  HostSuiteEntry(
    "drivers.acpi-ec", suite: "power", package: "drivers/acpi-ec",
    filter: "EmbeddedControllerTests", relatedCases: powerCases),
  HostSuiteEntry(
    "drivers.gpio", suite: "devices", package: "drivers/gpio",
    filter: "PL061GPIOTests", relatedCases: ["device.interrupts"]),
  HostSuiteEntry(
    "drivers.gpio-designware", suite: "devices", package: "drivers/gpio",
    filter: "DesignWareGPIOTests", relatedCases: ["device.interrupts"]),
  HostSuiteEntry(
    "drivers.i2c-designware", suite: "devices", package: "drivers/i2c-designware",
    filter: "DesignWareI2CTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.i2c-hid", suite: "devices", package: "drivers/i2c-hid",
    filter: "I2CHIDTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "device.kernel", suite: "devices", package: "tarwin-device/kernel",
    filter: "TarwinDeviceKernelTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "device.restart-paths", suite: "devices", package: "tarwin-device/restart-paths",
    filter: "TarwinDeviceRestartPathsTests",
    relatedCases: ["device.restart-under-load", "device.hotplug-removal"]),
  HostSuiteEntry(
    "device.memory", suite: "devices", package: "tarwin-device/device-memory",
    filter: "TarwinDeviceMemoryTests", relatedCases: ["device.dma-isolation"]),
  HostSuiteEntry(
    "gpu.kernel", suite: "gpu", package: "tarwin-gpu/gpu-kernel",
    filter: "TarwinGPUKernelTests", relatedCases: gpuCases),
  HostSuiteEntry(
    "gpu.donation", suite: "gpu", package: "tarwin-gpu/gpu-donation",
    filter: "TarwinGPUDonationTests", relatedCases: ["gpu.fences"]),
  HostSuiteEntry(
    "gpu.kmetal-driver", suite: "gpu", package: "tarwin-gpu/kmetal-driver",
    filter: "TarwinKMetalTests",
    relatedCases: [
      "gpu.memory-charging", "gpu.fences", "gpu.address-spaces", "gpu.user-mode-queues",
      "gpu.presentation-deadline",
    ]),
  HostSuiteEntry(
    "gpu.kmetal-fence", suite: "gpu", package: "tarwin-gpu/kmetal-driver/tarwin-fence",
    filter: "TarwinKMetalFenceTests", relatedCases: ["gpu.fences"]),
  HostSuiteEntry(
    "gpu.kmetal-address", suite: "gpu", package: "tarwin-gpu/kmetal-driver/tarwin-address",
    filter: "TarwinKMetalAddressTests", relatedCases: ["gpu.address-spaces"]),
  HostSuiteEntry(
    "gpu.kmetal-debugging", suite: "gpu", package: "tarwin-gpu/kmetal-driver/tarwin-debug",
    filter: "TarwinKMetalDebuggingTests", relatedCases: ["gpu.device-interface"]),
  HostSuiteEntry(
    "gpu.kmetal-sharing", suite: "gpu", package: "tarwin-gpu/kmetal-driver/tarwin-sharing",
    filter: "TarwinKMetalSharingTests",
    relatedCases: ["gpu.memory-charging", "gpu.address-spaces"]),
  HostSuiteEntry(
    "gpu.memory-fuzz", suite: "gpu", package: "conformance/fuzz",
    filter: "GpuFuzzTests", relatedCases: ["gpu.memory-charging", "gpu.address-spaces"]),
  HostSuiteEntry(
    "drivers.hid-sensors", suite: "devices", package: "drivers/hid-sensors",
    filter: "HIDSensorsTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "memory.calls", suite: "memory", package: "tarwin-mm/calls",
    filter: "TarwinMMCallsTests", relatedCases: memoryCases),
  HostSuiteEntry(
    "memory.kernel", suite: "memory", package: "tarwin-mm/memory-kernel",
    filter: "TarwinMemoryKernelTests", relatedCases: memoryCases + allocatorCases,
    additionalSuites: ["allocator"]),
  HostSuiteEntry(
    "trace.panic-faults", suite: "probes", package: "tarwin-panic/faults",
    filter: "TarwinPanicFaultsTests", relatedCases: ["trace.panic-warm-reset", "trace.crash-report"]),
  HostSuiteEntry(
    "scheduling.hosted", suite: "scheduling", package: "tarwin-sched/hosted",
    filter: "TarwinSchedHostedTests", relatedCases: schedulerCases),
  HostSuiteEntry(
    "security.kernel", suite: "security", package: "tarwin-security/security-kernel",
    filter: "TarwinSecurityKernelTests", relatedCases: securityCases),
  HostSuiteEntry(
    "trace.counters", suite: "probes", package: "tarwin-trace/counters",
    filter: "TarwinCountersTests", relatedCases: traceCases),
  HostSuiteEntry(
    "trace.counter-calls", suite: "probes", package: "tarwin-trace/counters",
    filter: "TarwinCounterCallsTests", relatedCases: traceCases),
  HostSuiteEntry(
    "trace.logger", suite: "probes", package: "tarwin-trace/logger",
    filter: "TarwinLoggerTests", relatedCases: ["trace.log-filter-ring"]),
  HostSuiteEntry(
    "trfs.keys", suite: "storage", package: "trfs",
    filter: "TRFSKeysTests", relatedCases: storageCases),
  HostSuiteEntry(
    "storage.virtiofs", suite: "storage", package: "trfs",
    filter: "VirtioFSTests", relatedCases: storageCases + ["tvmm.fs-grant-dax"]),
  HostSuiteEntry(
    "fuzz.firmware", suite: "boot-update", package: "conformance/fuzz", filter: "FirmwareFuzzTests",
    relatedCases: ["security.measured-firmware", "security.cpu-admission"],
    additionalSuites: ["security"]),
  HostSuiteEntry(
    "drivers.scmi", suite: "power", package: "drivers/scmi",
    filter: "SCMITests", relatedCases: powerCases, additionalSuites: ["devices"]),
  HostSuiteEntry(
    "trace.counters-hosted", suite: "probes", package: "tarwin-trace/counters/hosted",
    filter: "TarwinCountersHostedTests", relatedCases: traceCases),
  HostSuiteEntry(
    "trfs.kernel", suite: "storage", package: "trfs/kernel",
    filter: "TRFSKernelTests", relatedCases: storageCases),
  HostSuiteEntry(
    "fuzz.virtio", suite: "devices", package: "conformance/fuzz", filter: "VirtioFuzzTests",
    relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.pinctrl", suite: "devices", package: "drivers/pinctrl",
    filter: "PinctrlSingleTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "fuzz.input", suite: "devices", package: "conformance/fuzz", filter: "InputFuzzTests",
    relatedCases: deviceCases),
  HostSuiteEntry(
    "fuzz.usb", suite: "devices", package: "conformance/fuzz", filter: "UsbFuzzTests",
    relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-net", suite: "network", package: "drivers/usb-net",
    filter: "UsbNetworkTests", relatedCases: networkCases, additionalSuites: ["devices"]),
  HostSuiteEntry(
    "drivers.acpi-power", suite: "power", package: "drivers/acpi-power",
    filter: "ACPIPowerDevicesTests", relatedCases: powerCases),
  HostSuiteEntry(
    "drivers.acpi-thermal", suite: "power", package: "drivers/acpi-thermal",
    filter: "ACPIThermalDevicesTests", relatedCases: ["power.thermal"]),
  HostSuiteEntry(
    "trace.panic-recovery", suite: "boot-update", package: "tarwin-panic/recovery",
    filter: "TarwinPanicRecoveryTests", relatedCases: ["boot.recovery", "trace.crash-report"],
    additionalSuites: ["probes"]),
  HostSuiteEntry(
    "syscall.wait-donation", suite: "scheduling", package: "tarwin-syscall/wait-donation",
    filter: "TarwinWaitDonationTests", relatedCases: ["sched.inheritance-donation"],
    additionalSuites: ["system-calls"]),
  // Each package's own on-target probes: freestanding images of the package's
  // kernel code run on a QEMU machine (or, for the unprivileged x64
  // primitives, on this processor). A probe that needs a facility this host
  // lacks exits 77 and is reported not-verified.
  HostSuiteEntry(
    script: "probe.aarch64.context-switch", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/ContextSwitchProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.exception-vector", suite: "platform",
    path: "tarwin-arch-aarch64/tests/ExceptionVectorProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.ipi", suite: "devices",
    path: "tarwin-arch-aarch64/tests/IPIProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform", "scheduling"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.kernel-entry", suite: "platform",
    path: "tarwin-arch-aarch64/tests/KernelEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.live-translation", suite: "memory",
    path: "tarwin-arch-aarch64/tests/LiveTranslationProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.memory-routines", suite: "platform",
    path: "tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.preemption", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/PreemptionProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.user-copy", suite: "security",
    path: "tarwin-arch-aarch64/tests/UserCopyProbe/run.sh",
    relatedCases: ["security.user-memory"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.context-switch", suite: "scheduling",
    path: "tarwin-arch-rv64/tests/ContextSwitchProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.exception-vector", suite: "platform",
    path: "tarwin-arch-rv64/tests/ExceptionVectorProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.ipi", suite: "devices",
    path: "tarwin-arch-rv64/tests/IPIProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform", "scheduling"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.kernel-entry", suite: "platform",
    path: "tarwin-arch-rv64/tests/KernelEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.user-mode-entry", suite: "platform",
    path: "tarwin-arch-rv64/tests/UserModeEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.syscall-entry", suite: "platform",
    path: "tarwin-arch-rv64/tests/SyscallEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.user-fault", suite: "platform",
    path: "tarwin-arch-rv64/tests/UserFaultProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.live-translation", suite: "memory",
    path: "tarwin-arch-rv64/tests/LiveTranslationProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.memory-routines", suite: "platform",
    path: "tarwin-arch-rv64/tests/MemoryRoutinesProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.preemption", suite: "scheduling",
    path: "tarwin-arch-rv64/tests/PreemptionProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.user-copy", suite: "security",
    path: "tarwin-arch-rv64/tests/UserCopyProbe/run.sh",
    relatedCases: ["security.user-memory"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.context-switch", suite: "scheduling",
    path: "tarwin-arch-x64/tests/ContextSwitchProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.exception-vector", suite: "platform",
    path: "tarwin-arch-x64/tests/ExceptionVectorProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.ipi", suite: "devices",
    path: "tarwin-arch-x64/tests/IPIProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform", "scheduling"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.wired-interrupt", suite: "devices",
    path: "tarwin-arch-x64/tests/WiredInterruptProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.remapped-interrupt", suite: "devices",
    path: "tarwin-arch-x64/tests/RemappedInterruptProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.kernel-entry", suite: "platform",
    path: "tarwin-arch-x64/tests/KernelEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.syscall-entry", suite: "platform",
    path: "tarwin-arch-x64/tests/SyscallEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.live-translation", suite: "memory",
    path: "tarwin-arch-x64/tests/LiveTranslationProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.five-level-paging", suite: "memory",
    path: "tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.hardware-evidence", suite: "memory",
    path: "tarwin-arch-x64/tests/HardwareEvidenceProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.memory-type", suite: "memory",
    path: "tarwin-arch-x64/tests/MemoryTypeProbe/run.sh",
    relatedCases: memoryCases,
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.memory-routines", suite: "platform",
    path: "tarwin-arch-x64/tests/MemoryRoutinesProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.preemption", suite: "scheduling",
    path: "tarwin-arch-x64/tests/PreemptionProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.user-copy", suite: "security",
    path: "tarwin-arch-x64/tests/UserCopyProbe/run.sh",
    relatedCases: ["security.user-memory"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.control-flow", suite: "security",
    path: "tarwin-arch-aarch64/tests/ControlFlowProbe/run.sh",
    relatedCases: ["security.control-flow", "security.return-control-flow", "security.indirect-control-flow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.gic-interrupt", suite: "devices",
    path: "tarwin-arch-aarch64/tests/GICInterruptProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.lpi", suite: "devices",
    path: "tarwin-arch-aarch64/tests/LPIProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.wired-interrupt", suite: "devices",
    path: "tarwin-arch-aarch64/tests/WiredInterruptProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.instruction-cache", suite: "platform",
    path: "tarwin-arch-aarch64/tests/InstructionCacheProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.entropy", suite: "security",
    path: "tarwin-arch-aarch64/tests/EntropyProbe/run.sh",
    relatedCases: ["security.key-isolation"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.kernel-floating-point", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/KernelFloatingPointProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "train.kernel-profile"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.sve-state", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/SVEStateProbe/run.sh",
    relatedCases: ["sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.sme-state", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/SMEStateProbe/run.sh",
    relatedCases: ["sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.secondary-entry", suite: "platform",
    path: "tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.shootdown", suite: "memory",
    path: "tarwin-arch-aarch64/tests/ShootdownProbe/run.sh",
    relatedCases: ["memory.cow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.speculation-entry", suite: "security",
    path: "tarwin-arch-aarch64/tests/SpeculationEntryProbe/run.sh",
    relatedCases: ["security.speculation-cpu-model"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.tlbi-range", suite: "memory",
    path: "tarwin-arch-aarch64/tests/TLBIRangeProbe/run.sh",
    relatedCases: ["memory.cow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.cache-maintenance", suite: "platform",
    path: "tarwin-arch-aarch64/tests/CacheMaintenanceProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.system-reset", suite: "power",
    path: "tarwin-arch-aarch64/tests/SystemResetProbe/run.sh",
    relatedCases: ["boot.soft-reboot"],
    additionalSuites: ["platform", "boot-update"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.system-reset", suite: "power",
    path: "tarwin-arch-x64/tests/SystemResetProbe/run.sh",
    relatedCases: ["boot.soft-reboot"],
    additionalSuites: ["platform", "boot-update"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.user-counter", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/UserCounterProbe/run.sh",
    relatedCases: ["trace.monotonic"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.instruction-meter", suite: "probes",
    path: "tarwin-arch-aarch64/tests/InstructionMeterProbe/run.sh",
    relatedCases: ["probes.hooks", "limits.probe-instructions"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.instruction-meter", suite: "probes",
    path: "tarwin-arch-rv64/tests/InstructionMeterProbe/run.sh",
    relatedCases: ["probes.hooks", "limits.probe-instructions"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.instruction-meter", suite: "probes",
    path: "tarwin-arch-x64/tests/InstructionMeterProbe/run.sh",
    relatedCases: ["probes.hooks", "limits.probe-instructions"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.performance-overflow", suite: "probes",
    path: "tarwin-arch-aarch64/tests/PerformanceOverflowProbe/run.sh",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.statistical-profiling", suite: "probes",
    path: "tarwin-arch-aarch64/tests/StatisticalProfilingProbe/run.sh",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.user-guarded-control", suite: "security",
    path: "tarwin-arch-aarch64/tests/UserGuardedControlProbe/run.sh",
    relatedCases: ["security.control-flow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.hardware-access", suite: "memory",
    path: "tarwin-arch-aarch64/tests/HardwareAccessProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.hardware-dirty", suite: "memory",
    path: "tarwin-arch-aarch64/tests/HardwareDirtyProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.guest-entry", suite: "hypervisor",
    path: "tarwin-arch-rv64/tests/GuestEntryProbe/run.sh",
    relatedCases: ["hv.hs-gstage"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.machine-identity", suite: "security",
    path: "tarwin-arch-rv64/tests/MachineIdentityProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.processor-admission", suite: "security",
    path: "tarwin-arch-rv64/tests/ProcessorAdmissionProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.guest-entry", suite: "hypervisor",
    path: "tarwin-arch-x64/tests/GuestEntryProbe/run.sh",
    relatedCases: ["hv.svm-npt", "hv.vmx-ept"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.hardware-entropy", suite: "security",
    path: "tarwin-arch-x64/tests/HardwareEntropyProbe/run.sh",
    relatedCases: ["security.key-isolation"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    script: "probe.x64.processor-identity", suite: "security",
    path: "tarwin-arch-x64/tests/ProcessorIdentityProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    script: "probe.x64.speculation-entry", suite: "security",
    path: "tarwin-arch-x64/tests/SpeculationEntryProbe/run.sh",
    relatedCases: ["security.speculation-cpu-model"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.kernel-debug", suite: "probes",
    path: "tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.kernel-debug-smp", suite: "probes",
    path: "tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.kernel-shadow-stack", suite: "security",
    path: "tarwin-arch-aarch64/tests/KernelShadowStackProbe/run.sh",
    relatedCases: ["security.shadow-stack"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.kernel-debug", suite: "probes",
    path: "tarwin-arch-x64/tests/KernelDebugProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.kernel-debug-smp", suite: "probes",
    path: "tarwin-arch-x64/tests/KernelDebugSMPProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.kernel-debug", suite: "probes",
    path: "tarwin-arch-rv64/tests/KernelDebugProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.kernel-debug-smp", suite: "probes",
    path: "tarwin-arch-rv64/tests/KernelDebugSMPProbe/run.sh",
    relatedCases: ["trace.stop-all"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.mte", suite: "memory",
    path: "tarwin-arch-aarch64/tests/MTEProbe/run.sh",
    relatedCases: ["memory.tags", "allocator.zero-tag-quarantine"],
    additionalSuites: ["allocator", "platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.kernel-floating-point", suite: "scheduling",
    path: "tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.kernel-floating-point", suite: "scheduling",
    path: "tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.vector-context", suite: "scheduling",
    path: "tarwin-arch-x64/tests/VectorContextProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.machine-check", suite: "platform",
    path: "tarwin-arch-x64/tests/MachineCheckProbe/run.sh",
    relatedCases: ["diagnostic.TARWIN-P0007", "train.diagnostics"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.control-flow", suite: "security",
    path: "tarwin-arch-x64/tests/ControlFlowProbe/run.sh",
    relatedCases: ["security.control-flow", "security.shadow-stack", "security.indirect-control-flow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.user-control-flow", suite: "security",
    path: "tarwin-arch-x64/tests/UserControlFlowProbe/run.sh",
    relatedCases: ["security.control-flow", "security.shadow-stack"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.apx-context", suite: "scheduling",
    path: "tarwin-arch-x64/tests/APXContextProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.processor-admission", suite: "security",
    path: "tarwin-arch-x64/tests/ProcessorAdmissionProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.supervisor-protection-keys", suite: "security",
    path: "tarwin-arch-x64/tests/SupervisorProtectionKeysProbe/run.sh",
    relatedCases: ["security.gated-writer"],
    additionalSuites: ["platform", "memory"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.user-protection-keys", suite: "security",
    path: "tarwin-arch-x64/tests/UserProtectionKeysProbe/run.sh",
    relatedCases: ["security.user-memory"],
    additionalSuites: ["platform", "memory"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.amx-lazy-state", suite: "scheduling",
    path: "tarwin-arch-x64/tests/AMXLazyStateProbe/run.sh",
    relatedCases: ["sched.kernel-floating-point", "sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.boot.firmware", suite: "boot-update",
    path: "tarboot/tests/FirmwareProbe/run.sh",
    relatedCases: ["boot.ab-fallback", "boot.rollback", "security.measured-firmware"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.boot.x64-transfer", suite: "boot-update",
    path: "tarboot/tests/X64TransferProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu], takesWorkDirectory: true),
  HostSuiteEntry(
    script: "probe.boot.rv64-transfer", suite: "boot-update",
    path: "tarboot/tests/RV64TransferProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu], takesWorkDirectory: true),
  HostSuiteEntry(
    script: "probe.boot.aarch64-transfer", suite: "boot-update",
    path: "tarboot/tests/AArch64TransferProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"],
    requirements: [.qemu], takesWorkDirectory: true),
  HostSuiteEntry(
    script: "probe.x64.monitor-wait", suite: "power",
    path: "tarwin-arch-x64/tests/MonitorWaitProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.idle-wait", suite: "power",
    path: "tarwin-arch-x64/tests/IdleWaitProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.mm.tagged-heap", suite: "allocator",
    path: "tarwin-mm/ports/tests/TaggedHeapProbe/run.sh",
    relatedCases: allocatorCases,
    additionalSuites: ["memory"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.firmware-idle", suite: "power",
    path: "tarwin-arch-rv64/tests/FirmwareIdleProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.boot.vhe", suite: "hypervisor",
    path: "tarboot/tests/VHEProbe/run.sh",
    relatedCases: ["hv.vhe-stage2"],
    additionalSuites: ["boot-update"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.hv.arm-stage-two", suite: "hypervisor",
    path: "tarwin-hv/tests/ArmStageTwoProbe/run.sh",
    relatedCases: ["hv.vhe-stage2"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.hv.rv-stage-two", suite: "hypervisor",
    path: "tarwin-hv/tests/RVStageTwoProbe/run.sh",
    relatedCases: ["hv.hs-gstage"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.hv.x64-stage-two", suite: "hypervisor",
    path: "tarwin-hv/tests/X64StageTwoProbe/run.sh",
    relatedCases: ["hv.svm-npt", "hv.vmx-ept"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.loader.execution", suite: "loader-signing",
    path: "tarwin-loader/tests/LoaderExecutionProbe/run.sh",
    relatedCases: loaderCases,
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.panic.live", suite: "probes",
    path: "tarwin-panic/tests/LivePanicProbe/run.sh",
    relatedCases: ["trace.panic-warm-reset", "trace.stop-all"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.panic.live-recovery", suite: "boot-update",
    path: "tarwin-panic/recovery/LiveRecoveryProbe/run.sh",
    relatedCases: ["boot.recovery", "trace.crash-report"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.aarch64", suite: "scheduling",
    path: "tarwin-sched/tests/Aarch64SchedulingProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.aarch64-smp", suite: "scheduling",
    path: "tarwin-sched/tests/Aarch64SMPSchedulingProbe/run.sh",
    relatedCases: ["sched.heterogeneous-placement", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.rv64", suite: "scheduling",
    path: "tarwin-sched/tests/Rv64SchedulingProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.rv64-smp", suite: "scheduling",
    path: "tarwin-sched/tests/Rv64SMPSchedulingProbe/run.sh",
    relatedCases: ["sched.heterogeneous-placement", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.x64", suite: "scheduling",
    path: "tarwin-sched/tests/X64SchedulingProbe/run.sh",
    relatedCases: ["sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.sched.x64-smp", suite: "scheduling",
    path: "tarwin-sched/tests/X64SMPSchedulingProbe/run.sh",
    relatedCases: ["sched.heterogeneous-placement", "sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.security.execution", suite: "security",
    path: "tarwin-security/tests/SecurityExecutionProbe/run.sh",
    relatedCases: ["security.control-flow", "security.shadow-stack", "security.user-memory", "security.gated-writer"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.security.speculation", suite: "security",
    path: "tarwin-security/tests/SpeculationExecutionProbe/run.sh",
    relatedCases: ["security.speculation-cpu-model"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.syscall.execution", suite: "system-calls",
    path: "tarwin-syscall/tests/ExecutionProbe/run.sh",
    relatedCases: syscallCases,
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.syscall.user-trap", suite: "system-calls",
    path: "tarwin-syscall/tests/UserTrapProbe/run.sh",
    relatedCases: syscallCases,
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.syscall.libtessera-target", suite: "system-calls",
    path: "libtessera/Tests/TargetProbe/run.sh",
    relatedCases: syscallCases,
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.time.arm-clock-smp", suite: "scheduling",
    path: "tarwin-time/tests/ArmClockSMPProbe/run.sh",
    relatedCases: ["trace.monotonic"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.time.arm-deadline", suite: "scheduling",
    path: "tarwin-time/tests/ArmDeadlineProbe/run.sh",
    relatedCases: ["sched.deadline-admission-budget"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.time.rv-deadline", suite: "scheduling",
    path: "tarwin-time/tests/RvDeadlineProbe/run.sh",
    relatedCases: ["sched.deadline-admission-budget"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.time.x64-deadline", suite: "scheduling",
    path: "tarwin-time/tests/X64DeadlineProbe/run.sh",
    relatedCases: ["sched.deadline-admission-budget"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.update.soft-reboot", suite: "boot-update",
    path: "tarwin-update/tests/SoftRebootProbe/run.sh",
    relatedCases: ["boot.soft-reboot"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.device.firmware-pci", suite: "devices",
    path: "tarwin-device/tests/FirmwarePCI/run.sh",
    relatedCases: ["platform.driver-boundary"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.virtio.guest-controller", suite: "devices",
    path: "drivers/virtio/tests/GuestController/run.sh",
    relatedCases: ["platform.driver-boundary"],
    additionalSuites: ["storage"],
    requirements: [.qemu]),
  HostSuiteEntry(
    script: "probe.aarch64.firmware-idle", suite: "power",
    path: "tarwin-arch-aarch64/tests/FirmwareIdleProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.control-flow", suite: "security",
    path: "tarwin-arch-rv64/tests/ControlFlowProbe/run.sh",
    relatedCases: ["security.control-flow", "security.shadow-stack", "security.indirect-control-flow"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.speculation-entry", suite: "security",
    path: "tarwin-arch-rv64/tests/SpeculationEntryProbe/run.sh",
    relatedCases: ["security.speculation-cpu-model"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.entropy", suite: "security",
    path: "tarwin-arch-rv64/tests/EntropyProbe/run.sh",
    relatedCases: ["security.key-isolation"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.cache-maintenance", suite: "platform",
    path: "tarwin-arch-rv64/tests/CacheMaintenanceProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.instruction-cache", suite: "platform",
    path: "tarwin-arch-rv64/tests/InstructionCacheProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.cache-zero", suite: "platform",
    path: "tarwin-arch-rv64/tests/CacheZeroProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.system-reset", suite: "power",
    path: "tarwin-arch-rv64/tests/SystemResetProbe/run.sh",
    relatedCases: ["boot.soft-reboot"],
    additionalSuites: ["platform", "boot-update"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.timer-counter", suite: "scheduling",
    path: "tarwin-arch-rv64/tests/TimerCounterProbe/run.sh",
    relatedCases: ["trace.monotonic"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.stage-two-invalidation", suite: "hypervisor",
    path: "tarwin-arch-rv64/tests/StageTwoInvalidationProbe/run.sh",
    relatedCases: ["hv.hs-gstage"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.trace.aarch64-counters", suite: "probes",
    path: "tarwin-trace/counters/tests/Aarch64CounterProbe/run.sh",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.trace.rv64-counters", suite: "probes",
    path: "tarwin-trace/counters/tests/Rv64CounterProbe/run.sh",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.trace.x64-counters", suite: "probes",
    path: "tarwin-trace/counters/tests/X64CounterProbe/run.sh",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.probes.native-hit", suite: "probes",
    path: "tarwin-probe/tests/NativeHitProbe/run.sh",
    relatedCases: ["probes.signed-native", "probes.helper-isolation", "probes.maps-and-rings"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    "fuzz.nvme", suite: "storage", package: "conformance/fuzz", filter: "NvmeFuzzTests",
    relatedCases: storageCases, additionalSuites: ["devices"]),
  HostSuiteEntry(
    "fuzz.tvmm", suite: "hypervisor", package: "conformance/fuzz", filter: "TvmmFuzzTests",
    relatedCases: tvmmCases),
  HostSuiteEntry(
    "memory.ports", suite: "memory", package: "tarwin-mm/ports",
    filter: "TarwinMMPortsTests", relatedCases: memoryCases + allocatorCases,
    additionalSuites: ["allocator", "platform"]),
  HostSuiteEntry(
    "power.hosted-clocks", suite: "power", package: "tarwin-power/hosted-clocks",
    filter: "TarwinPowerHostedClocksTests", relatedCases: powerCases),
  HostSuiteEntry(
    "power.ports", suite: "power", package: "tarwin-power/power-ports",
    filter: "TarwinPowerPortsTests", relatedCases: powerCases,
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "syscall.streams", suite: "system-calls", package: "tarwin-syscall/streams",
    filter: "TarwinStreamKernelTests", relatedCases: syscallCases + deviceCases,
    additionalSuites: ["devices"]),
  HostSuiteEntry(
    script: "probe.aarch64.lpa2-translation", suite: "memory",
    path: "tarwin-arch-aarch64/tests/LPA2TranslationProbe/run.sh",
    relatedCases: ["memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.shootdown", suite: "memory",
    path: "tarwin-arch-rv64/tests/ShootdownProbe/run.sh",
    relatedCases: ["memory.cow", "memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.shootdown", suite: "memory",
    path: "tarwin-arch-x64/tests/ShootdownProbe/run.sh",
    relatedCases: ["memory.cow", "memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.time.x64-reference-timer", suite: "scheduling",
    path: "tarwin-time/tests/X64ReferenceTimerProbe/run.sh",
    relatedCases: ["trace.monotonic"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    "drivers.usb-audio", suite: "devices", package: "drivers/usb-audio",
    filter: "UsbAudioTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-serial", suite: "devices", package: "drivers/usb-serial",
    filter: "UsbSerialTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "gpu.memory", suite: "gpu", package: "tarwin-gpu/gpu-memory",
    filter: "TarwinGPUMemoryTests", relatedCases: gpuCases),
  HostSuiteEntry(
    "scheduling.ports", suite: "scheduling", package: "tarwin-sched/ports",
    filter: "TarwinSchedPortsTests", relatedCases: schedulerCases),
  HostSuiteEntry(
    "scheduling.kernel", suite: "scheduling", package: "tarwin-sched/sched-kernel",
    filter: "TarwinSchedKernelTests", relatedCases: schedulerCases),
  HostSuiteEntry(
    script: "probe.aarch64.user-translations", suite: "memory",
    path: "tarwin-mm/ports/tests/UserTranslationsProbe/run.sh",
    relatedCases: ["memory.cow", "memory.file", "memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.user-translations", suite: "memory",
    path: "tarwin-mm/ports/tests/UserTranslationsProbeRv64/run.sh",
    relatedCases: ["memory.cow", "memory.file", "memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.user-translations", suite: "memory",
    path: "tarwin-mm/ports/tests/UserTranslationsProbeX64/run.sh",
    relatedCases: ["memory.cow", "memory.file", "memory.large-pages"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.large-range-guards", suite: "memory",
    path: "tarwin-mm/ports/tests/LargeRangeProbe/run.sh",
    relatedCases: ["allocator.failure"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.large-range-guards", suite: "memory",
    path: "tarwin-mm/ports/tests/LargeRangeProbeRv64/run.sh",
    relatedCases: ["allocator.failure"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.large-range-guards", suite: "memory",
    path: "tarwin-mm/ports/tests/LargeRangeProbeX64/run.sh",
    relatedCases: ["allocator.failure"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.x64-halt-idle", suite: "power",
    path: "tarwin-power/power-ports/tests/HaltIdleProbe/run.sh",
    relatedCases: ["power.wake"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    "drivers.usb-bluetooth", suite: "devices", package: "drivers/usb-bluetooth",
    filter: "UsbBluetoothTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-ccid", suite: "devices", package: "drivers/usb-ccid",
    filter: "UsbCcidTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-dfu", suite: "devices", package: "drivers/usb-dfu",
    filter: "UsbDfuTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-printer", suite: "devices", package: "drivers/usb-printer",
    filter: "UsbPrinterTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "drivers.usb-typec", suite: "devices", package: "drivers/usb-typec",
    filter: "UsbTypeCTests", relatedCases: deviceCases,
    additionalSuites: ["power"]),
  HostSuiteEntry(
    "drivers.usb-video", suite: "devices", package: "drivers/usb-video",
    filter: "UsbVideoTests", relatedCases: deviceCases),
  HostSuiteEntry(
    "libtessera.namespace", suite: "storage", package: "libtessera/namespace-tests",
    filter: "LibTesseraNamespaceTests", relatedCases: storageCases + syscallCases + objectCases,
    additionalSuites: ["system-calls", "objects-ipc"]),
  HostSuiteEntry(
    "boot.secure-element", suite: "security", package: "tarboot/tests/SecureElement",
    filter: "SecureElementTests",
    relatedCases: ["security.measured-firmware", "security.attestation-challenge", "security.key-isolation"],
    additionalSuites: ["boot-update"]),
  HostSuiteEntry(
    "arch-hosted.trace", suite: "probes", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedTraceTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report", "trace.debug-dump"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.time", suite: "scheduling", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedTimeTests", relatedCases: ["trace.monotonic"],
    additionalSuites: ["probes", "platform"]),
  HostSuiteEntry(
    "arch-hosted.sched", suite: "scheduling", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedSchedTests",
    relatedCases: [
      "sched.heterogeneous-placement", "sched.kernel-floating-point",
      "sched.lazy-extended-vector", "sched.preemption-critical-section",
    ],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.security", suite: "security", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedSecurityTests",
    relatedCases: ["security.gated-writer", "security.user-memory"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.syscall", suite: "system-calls", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedSyscallTests", relatedCases: syscallCases + ["security.user-memory"],
    additionalSuites: ["security", "platform"]),
  HostSuiteEntry(
    "arch-hosted.boot", suite: "boot-update", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedBootTests",
    relatedCases: ["security.measured-firmware", "security.attestation-challenge"],
    additionalSuites: ["security", "platform"]),
  HostSuiteEntry(
    "arch-hosted.device", suite: "devices", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedDeviceTests",
    relatedCases: ["platform.driver-boundary", "device.interrupts"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.memory", suite: "memory", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedMMTests", relatedCases: memoryCases,
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.panic", suite: "probes", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedPanicTests",
    relatedCases: ["trace.panic-warm-reset", "trace.crash-report", "trace.debug-dump"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.firmware-boot", suite: "boot-update", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedFirmwareBootTests",
    relatedCases: ["security.measured-firmware", "boot.rollback", "boot.ab-fallback"],
    additionalSuites: ["security", "platform"]),
  HostSuiteEntry(
    "arch-hosted.power", suite: "power", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedPowerTests", relatedCases: powerCases,
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.nvme", suite: "storage", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedNVMeTests", relatedCases: storageCases + ["device.dma-isolation"],
    additionalSuites: ["devices", "platform"]),
  HostSuiteEntry(
    "arch-hosted.debug", suite: "probes", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedDebugTests", relatedCases: ["trace.debug-dump"],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "arch-hosted.hv", suite: "hypervisor", package: "tarwin-arch-hosted/kernel-ports",
    filter: "TarwinArchHostedHVTests",
    relatedCases: [
      "hv.access", "hv.creator-thread", "hv.exit.mmio", "hv.remote-shootdown",
      "hv.exit.wait", "hv.interrupt-routing", "hv.dirty-log", "hv.cancel-running", "hv.nested",
    ],
    additionalSuites: ["platform"]),
  HostSuiteEntry(
    "power.net-wake", suite: "power", package: "tarwin-power/net-wake",
    filter: "TarwinPowerNetWakeTests", relatedCases: ["power.wake", "net.filters"],
    additionalSuites: ["network"]),
  HostSuiteEntry(
    "power.kernel-net-wake", suite: "power", package: "tarwin-power/kernel-net-wake",
    filter: "TarwinPowerKernelNetWakeTests", relatedCases: ["power.wake", "net.filters"],
    additionalSuites: ["network"]),
  HostSuiteEntry(
    "probes.build", suite: "probes", package: "tarwin-probe/compiler",
    filter: "ProbeBuildTests", relatedCases: probeCases),
  HostSuiteEntry(
    "probes.kernel", suite: "probes", package: "tarwin-probe/probe-kernel",
    filter: "TarwinProbeKernelTests", relatedCases: probeCases + syscallCases,
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "probes.libtessera-native", suite: "probes", package: "libtessera",
    filter: "ProbeKernelTests",
    relatedCases: ["probes.signed-native", "probes.resource", "probes.maps-and-rings"],
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "syscall.diagnostics", suite: "probes", package: "tarwin-syscall/diagnostics",
    filter: "TarwinDiagnosticsKernelTests",
    relatedCases: ["trace.log-filter-ring", "trace.per-cpu-events", "trace.user-ring"] + syscallCases,
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "syscall.launch", suite: "system-calls", package: "tarwin-syscall/launch",
    filter: "TarwinLaunchKernelTests", relatedCases: syscallCases + ipcCases + objectCases,
    additionalSuites: ["objects-ipc"]),
  HostSuiteEntry(
    "syscall.work-intervals", suite: "scheduling", package: "tarwin-syscall/work-intervals",
    filter: "TarwinWorkIntervalKernelTests", relatedCases: ["sched.work-interval"] + syscallCases,
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "trace.counter-kernel", suite: "probes", package: "tarwin-trace/counters/session-kernel",
    filter: "TarwinCounterKernelTests",
    relatedCases: ["trace.counters-ownership", "trace.counter-callchains"] + syscallCases,
    additionalSuites: ["system-calls"]),
  HostSuiteEntry(
    "arch-hosted.conformance", suite: "objects-ipc", package: "tarwin-arch-hosted/conformance",
    filter: "HostedConformanceTests", relatedCases: objectCases + ipcCases + schedulerCases,
    additionalSuites: ["scheduling"]),
  HostSuiteEntry(
    "fuzz.ipc", suite: "objects-ipc", package: "conformance/fuzz",
    filter: "IpcFuzzTests", relatedCases: ipcCases + ["ring.continuous-fuzz"]),
  HostSuiteEntry(
    "fuzz.sync", suite: "scheduling", package: "conformance/fuzz",
    filter: "SyncFuzzTests",
    relatedCases: ["sched.inheritance-donation", "sched.precedence-starvation", "ipc.cancel"],
    additionalSuites: ["objects-ipc"]),
  HostSuiteEntry(
    "block.qos", suite: "storage", package: "tarwin-block/qos",
    filter: "TarwinBlockQosTests", relatedCases: ["storage.qos"]),
  HostSuiteEntry(
    "block.qos-kernel", suite: "storage", package: "tarwin-block/qos/kernel",
    filter: "TarwinBlockQosKernelTests", relatedCases: ["storage.qos"],
    additionalSuites: ["scheduling"]),
  HostSuiteEntry(
    "block.qos-lifecycle", suite: "storage", package: "tarwin-block/qos/lifecycle-consumer",
    filter: "TarwinBlockQosLifecycleTests", relatedCases: ["storage.qos"],
    additionalSuites: ["scheduling"]),
  HostSuiteEntry(
    "device.restart-manager", suite: "devices", package: "tarwin-device/restart",
    filter: "TarwinDeviceRestartTests", relatedCases: ["device.restart-under-load"]),
  HostSuiteEntry(
    "ipc.large", suite: "objects-ipc", package: "tarwin-ipc/large",
    filter: "TarwinIPCLargeTests",
    relatedCases: ["ipc.channel", "limits.channel-bytes", "limits.channel-handles"],
    additionalSuites: ["limits"]),
  HostSuiteEntry(
    "ipc.services", suite: "objects-ipc", package: "tarwin-ipc/services",
    filter: "TarwinIPCServicesTests",
    relatedCases: ["ipc.channel", "ipc.call", "ipc.peer-death"]),
  HostSuiteEntry(
    "loader.linking", suite: "loader-signing", package: "tarwin-loader/linking",
    filter: "TarwinLoaderLinkingTests",
    relatedCases: ["loader.relocations", "loader.image-integrity", "loader.train-target"]),
  HostSuiteEntry(
    "memory.reclaim", suite: "memory", package: "tarwin-mm/reclaim",
    filter: "TarwinMMReclaimTests",
    relatedCases: ["memory.compression-swap", "memory.purge-jetsam"]),
  HostSuiteEntry(
    "memory.virt", suite: "memory", package: "tarwin-mm/virt",
    filter: "TarwinMMVirtTests",
    relatedCases: ["memory.cow", "memory.file", "memory.sva", "memory.tags"]),
  HostSuiteEntry(
    "network.ipv6", suite: "network", package: "tarwin-net/ipv6",
    filter: "TarwinNetIPv6Tests", relatedCases: ["net.ipv6"]),
  HostSuiteEntry(
    "network.tcp-core", suite: "network", package: "tarwin-net/tcp",
    filter: "TarwinTCPTests", relatedCases: ["net.packetdrill"]),
  HostSuiteEntry(
    "power.thermal-propagation", suite: "power", package: "tarwin-power/thermal",
    filter: "TarwinThermalTests", relatedCases: ["power.thermal"]),
  HostSuiteEntry(
    "probes.verified", suite: "probes", package: "tarwin-probe/verified",
    filter: "TarwinProbeVerifiedTests",
    relatedCases: [
      "probes.verifier-positive", "probes.verifier-negative", "probes.signed-native",
      "probes.resource", "probes.maps-and-rings", "probes.helper-isolation",
    ]),
  HostSuiteEntry(
    "scheduling.energy", suite: "scheduling", package: "tarwin-sched/energy",
    filter: "TarwinSchedEnergyTests",
    relatedCases: ["sched.heterogeneous-placement", "power.thermal"],
    additionalSuites: ["power"]),
  HostSuiteEntry(
    "security.attestation", suite: "security", package: "tarwin-security/attest",
    filter: "TarwinAttestTests",
    relatedCases: ["security.measured-firmware", "security.attestation-challenge"]),
  HostSuiteEntry(
    "sync.advanced", suite: "scheduling", package: "tarwin-sync/advanced",
    filter: "TarwinSyncAdvancedTests",
    relatedCases: ["sched.inheritance-donation", "sched.precedence-starvation", "ipc.cancel"],
    additionalSuites: ["objects-ipc"]),
  HostSuiteEntry(
    "syscall.edge", suite: "system-calls", package: "tarwin-syscall/edge",
    filter: "TarwinSyscallEdgeTests", relatedCases: syscallCases),
  HostSuiteEntry(
    "syscall.faults", suite: "system-calls", package: "tarwin-syscall/faults",
    filter: "TarwinFaultJoinTests", relatedCases: syscallCases + memoryCases,
    additionalSuites: ["memory"]),
  HostSuiteEntry(
    "syscall.first-entry", suite: "system-calls", package: "tarwin-syscall/first-entry",
    filter: "TarwinFirstEntryTests",
    relatedCases: syscallCases + ["security.shadow-stack"],
    additionalSuites: ["security"]),
  HostSuiteEntry(
    "task.lifecycle", suite: "objects-ipc", package: "tarwin-task/lifecycle",
    filter: "TarwinTaskLifecycleTests",
    relatedCases: [
      "objects.handle-lifetime", "memory.purge-jetsam",
    ],
    additionalSuites: ["memory"]),
  HostSuiteEntry(
    "time.deep", suite: "scheduling", package: "tarwin-time/deep",
    filter: "TarwinTimeDeepTests",
    relatedCases: ["time.clock-page", "time.timer-deadlines", "sched.deadline-admission-budget"]),
  HostSuiteEntry(
    "trfs.journal", suite: "storage", package: "trfs/journal",
    filter: "TRFSJournalTests",
    relatedCases: ["storage.power-cut", "storage.trfs-format-reference"]),
  HostSuiteEntry(
    "tvmm.devices", suite: "hypervisor", package: "tvmm/devices",
    filter: "TVMMDevicesTests",
    relatedCases: [
      "tvmm.console", "tvmm.block-multiqueue", "tvmm.net-nat-bridge", "tvmm.rng",
      "tvmm.balloon", "tvmm.pmem",
    ]),
  HostSuiteEntry(
    "image.boot-options", suite: "boot-update", package: "tarwin-image/bootopts",
    filter: "TarwinBootOptsTests", relatedCases: bootCases,
    additionalSuites: ["loader-signing"]),
  HostSuiteEntry(
    "fuzz.block", suite: "storage", package: "conformance/fuzz", filter: "BlockFuzzTests",
    relatedCases: storageCases, additionalSuites: ["devices"]),
  HostSuiteEntry(
    "fuzz.journal", suite: "storage", package: "conformance/fuzz", filter: "JournalFuzzTests",
    relatedCases: ["storage.power-cut", "storage.trfs-format-reference"]),
  HostSuiteEntry(
    "fuzz.syscall-dispatch", suite: "system-calls", package: "conformance/fuzz",
    filter: "SyscallDispatchFuzzTests", relatedCases: syscallCases + ["syscall.continuous-fuzz"]),
  HostSuiteEntry(
    "objects.revoke", suite: "objects-ipc", package: "tarwin-object/revoke",
    filter: "TarwinObjectRevokeTests", relatedCases: ["objects.handle-lifetime"]),
  HostSuiteEntry(
    "loader.memory", suite: "loader-signing", package: "tarwin-loader/loader-memory",
    filter: "TarwinLoaderMemoryTests",
    relatedCases: ["loader.page-integrity", "loader.image-integrity"],
    additionalSuites: ["memory"]),
  HostSuiteEntry(
    "gpu.memory-objects", suite: "gpu", package: "tarwin-gpu/memory",
    filter: "TarwinGPUMemoryObjectsTests",
    relatedCases: ["gpu.memory-charging", "gpu.device-local-aperture"]),
  HostSuiteEntry(
    "hv.nested-virtualization", suite: "hypervisor", package: "tarwin-hv/nested",
    filter: "TarwinHVNestedTests", relatedCases: ["hv.nested", "hv.reject-nested"]),
  HostSuiteEntry(
    "power.kernel-log", suite: "power", package: "tarwin-power/kernel-log",
    filter: "TarwinPowerKernelLogTests", relatedCases: ["trace.log-filter-ring"],
    additionalSuites: ["probes"]),
  HostSuiteEntry(
    "packaging.validation", suite: "boot-update", package: "packaging",
    filter: "TarwinPackagingTests",
    relatedCases: ["boot.rollback", "boot.recovery", "boot.ab-fallback"]),
  HostSuiteEntry(
    script: "probe.x64.user-fault", suite: "platform",
    path: "tarwin-arch-x64/tests/UserFaultProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.ap-trampoline", suite: "platform",
    path: "tarwin-arch-x64/tests/APTrampolineProbe/run.sh",
    relatedCases: ["train.kernel-profile"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.sve-call-boundary", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/SVECallBoundaryProbe/run.sh",
    relatedCases: ["sched.lazy-extended-vector"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.hard-lockup", suite: "devices",
    path: "tarwin-arch-rv64/tests/HardLockupProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.rv64.wired-interrupt", suite: "devices",
    path: "tarwin-arch-rv64/tests/WiredInterruptProbe/run.sh",
    relatedCases: ["device.interrupts"],
    additionalSuites: ["platform"],
    requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "integration.metal-hosted", suite: "gpu",
    path: "conformance/check-metal-host.sh",
    relatedCases: ["device.kmetal-paravirtual-gpu", "tvmm.mosaic-present-deadline"],
    requirements: [.apple, .metal]),
  HostSuiteEntry(
    script: "platform.composition-boundaries", suite: "platform",
    path: "conformance/e2e/check-composition-boundaries.sh",
    relatedCases: ["train.kernel-profile", "train.layers"],
    additionalSuites: ["boot-update"], takesWorkDirectory: true,
    workEvidenceFiles: ["composition-validation.tsv"]),
  HostSuiteEntry(
    script: "boot.w0-boundaries", suite: "boot-update",
    path: "conformance/e2e/check-w0-boundaries.sh",
    relatedCases: ["boot.live-update", "boot.rollback"],
    additionalSuites: ["platform"], takesWorkDirectory: true,
    workEvidenceFiles: ["w0-validation.tsv"]),
  HostSuiteEntry(
    script: "boot.section6-chain", suite: "boot-update",
    path: "conformance/e2e/check-section6-boot-chain.sh",
    relatedCases: ["boot.rollback", "boot.recovery", "security.measured-firmware"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout],
    takesWorkDirectory: true, workEvidenceFiles: ["section6-validation.tsv"]),
  HostSuiteEntry(
    script: "boot.section6-scenarios", suite: "boot-update",
    path: "conformance/e2e/check-section6-scenarios.sh",
    relatedCases: ["boot.ab-fallback", "boot.rollback", "boot.recovery"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout],
    takesWorkDirectory: true, workEvidenceFiles: ["section6-validation.tsv"]),
  HostSuiteEntry(
    script: "boot.section6-probes", suite: "boot-update",
    path: "conformance/e2e/check-section6-probes.sh",
    relatedCases: ["boot.soft-reboot", "boot.recovery", "sched.heterogeneous-placement"],
    additionalSuites: ["platform", "scheduling"], requirements: [.qemu, .timeout],
    takesWorkDirectory: true, workEvidenceFiles: ["section6-validation.tsv"]),
  HostSuiteEntry(
    script: "probe.aarch64.hard-lockup", suite: "devices",
    path: "tarwin-arch-aarch64/tests/HardLockupProbe/run.sh",
    relatedCases: ["diagnostic.TARWIN-P0006", "train.diagnostics"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.generic-watchdog", suite: "devices",
    path: "tarwin-arch-aarch64/tests/GenericWatchdogProbe/run.sh",
    relatedCases: ["diagnostic.TARWIN-P0006", "train.diagnostics"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.processor-admission", suite: "security",
    path: "tarwin-arch-aarch64/tests/ProcessorAdmissionProbe/run.sh",
    relatedCases: ["security.cpu-admission"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.sme-first-use", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/SMEFirstUseProbe/run.sh",
    relatedCases: ["sched.lazy-extended-vector"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.sve-first-use", suite: "scheduling",
    path: "tarwin-arch-aarch64/tests/SVEFirstUseProbe/run.sh",
    relatedCases: ["sched.lazy-extended-vector"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.syscall-entry", suite: "platform",
    path: "tarwin-arch-aarch64/tests/SyscallEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.user-fault", suite: "platform",
    path: "tarwin-arch-aarch64/tests/UserFaultProbe/run.sh",
    relatedCases: ["train.kernel-profile"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.fred-entry", suite: "platform",
    path: "tarwin-arch-x64/tests/FredEntryProbe/run.sh",
    relatedCases: ["train.kernel-profile"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.x64.hard-lockup", suite: "devices",
    path: "tarwin-arch-x64/tests/HardLockupProbe/run.sh",
    relatedCases: ["diagnostic.TARWIN-P0006", "train.diagnostics"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.aarch64.guest-entry", suite: "hypervisor",
    path: "tarwin-arch-aarch64/tests/GuestEntryProbe/run.sh",
    relatedCases: ["hv.vhe-stage2"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.aarch64-idle", suite: "power",
    path: "tarwin-power/power-ports/tests/Aarch64IdleProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.rv64-idle", suite: "power",
    path: "tarwin-power/power-ports/tests/Rv64IdleProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.x64-mwait-idle", suite: "power",
    path: "tarwin-power/power-ports/tests/MwaitIdleProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.aarch64-performance", suite: "power",
    path: "tarwin-power/power-ports/tests/Aarch64PerformanceProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
  HostSuiteEntry(
    script: "probe.power.rv64-performance", suite: "power",
    path: "tarwin-power/power-ports/tests/Rv64PerformanceProbe/run.sh",
    relatedCases: ["power.10000-cycles", "power.wake"],
    additionalSuites: ["platform"], requirements: [.qemu, .timeout]),
]

func hostSuiteEntrySuites(_ entry: HostSuiteEntry) -> [String] {
  [entry.suite] + entry.additionalSuites
}

func hostSuiteEntry(id: String, registry: [HostSuiteEntry] = hostSuiteEntries) -> HostSuiteEntry? {
  registry.first { $0.id == id }
}

func hostSuiteEntries(suite: String, registry: [HostSuiteEntry] = hostSuiteEntries) -> [HostSuiteEntry] {
  registry.filter { $0.suite == suite || $0.additionalSuites.contains(suite) }
}

/// Registration-order identifiers whose entries are ambiguous. An identifier
/// is a capability name: running the first registrant would silently hide the
/// second implementation rather than measuring both or choosing one by rule.
func hostSuiteDuplicateEntryIDs(_ registry: [HostSuiteEntry]) -> [String] {
  var seen = Set<String>()
  var duplicates = Set<String>()
  var ordered: [String] = []
  for entry in registry where !seen.insert(entry.id).inserted {
    if duplicates.insert(entry.id).inserted { ordered.append(entry.id) }
  }
  return ordered
}
