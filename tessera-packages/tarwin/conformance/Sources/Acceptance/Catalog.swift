import Foundation

func nativeStorageCases(_ transports: [String]?) -> [String] {
  guard let transports else { return ["storage.native.inventory"] }
  return ["storage.native.unenrolled-denied"]
    + transports.flatMap { transport in
      [
        "bounded-read-bytes", "isolated-requester", "protected-pages-denied",
        "adjacent-pages-denied",
        "wrong-direction-denied", "stale-generation-denied", "failed-invalidation-quarantine",
        "queue-specific-authority", "revoke-before-reuse",
      ].map { "storage.native.\(transport).\($0)" }
    }
}

// Each key is an independently required result, not a suite-wide "pass".
func cases() -> [String] {
  return [
    "objects.types-rights-signals", "objects.handle-lifetime", "ipc.channel", "ipc.port",
    "ipc.ring", "ipc.call", "ipc.cancel", "ipc.peer-death",
    "syscall.valid-index", "syscall.invalid-index", "syscall.continuous-fuzz",
    "ring.continuous-fuzz",
    "sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget",
    "sched.inheritance-donation", "sched.work-interval", "sched.heterogeneous-placement",
    "sched.kernel-floating-point", "sched.lazy-extended-vector", "sched.preemption-critical-section",
    "time.clock-page", "time.timer-deadlines",
    "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
    "memory.large-pages", "memory.tags", "memory.sva", "allocator.type-isolation",
    "allocator.zero-tag-quarantine", "allocator.failure", "loader.relocations",
    "loader.image-integrity", "loader.page-integrity", "loader.expiry-revocation",
    "loader.train-target", "loader.trust-state", "security.control-flow", "security.shadow-stack",
    "security.user-memory", "security.gated-writer", "security.speculation-cpu-model",
    "device.dma-isolation", "device.interrupts", "device.restart-under-load",
    "device.hotplug-removal", "gpu.memory-charging", "gpu.device-local-aperture",
    "gpu.fences", "gpu.doorbell-revocation", "gpu.address-spaces", "gpu.user-mode-queues",
    "gpu.presentation-deadline", "gpu.device-interface", "storage.trfs-format-reference",
    "storage.power-cut",
    "storage.encryption", "storage.qos", "net.packetdrill", "net.ipv6", "net.offloads",
    "net.filters", "net.vpn", "hv.guest-tessera", "hv.guest-linux", "hv.guest-android",
    "hv.guest-windows", "hv.architecture-suite", "hv.device-assignment", "hv.dirty-log",
    "tvmm.snapshot-restore", "tvmm.migration", "tvmm.hotplug", "tvmm.job-limits",
    "tvmm.venus", "tvmm.tvgpu-kmetal", "tvmm.console", "android.per-window-surfaces",
    "android.grant-isolation",
    "power.10000-cycles", "power.connected-standby", "power.wake", "power.thermal",
    "boot.ab-fallback", "boot.rollback",
    "boot.recovery", "boot.soft-reboot", "boot.live-update", "probes.verifier-positive",
    "probes.verifier-negative", "probes.hooks", "probes.overhead", "trace.log-filter-ring",
    "trace.perfetto",
    "trace.counters-ownership", "trace.panic-warm-reset", "trace.debug-only",
    "train.native-abi", "train.driver-window", "train.bib-window", "train.limits",
    "train.diagnostics", "train.kernel-profile", "train.layers",
    "security.capability-only", "security.measured-firmware", "security.cpu-admission",
    "security.return-control-flow", "security.indirect-control-flow",
    "security.code-pointer-integrity",
    "platform.driver-boundary", "platform.completion-rings", "platform.no-loadable-modules",
    "hv.access", "hv.creator-thread", "hv.register-sets", "hv.cancel-running",
    "hv.map-protect-unmap", "hv.remote-shootdown", "hv.interrupt-routing", "hv.timer-offset",
    "hv.assignment-iommu", "hv.assignment-interrupt", "hv.assignment-mmio",
    "hv.exit.mmio", "hv.exit.hypercall", "hv.exit.system-register", "hv.exit.wait",
    "hv.exit.exception", "hv.exit.debug", "hv.exit.shutdown-reset",
    "hv.guest.pv-clock", "hv.guest.steal-time", "hv.guest.spin-yield", "hv.guest.detect",
    "tvmm.pci-msi-msix", "tvmm.cpu-topology", "tvmm.direct-boot-tbib", "tvmm.secure-uefi-vtpm",
    "tvmm.block-multiqueue", "tvmm.net-nat-bridge", "tvmm.rng", "tvmm.vsock", "tvmm.input",
    "tvmm.audio", "tvmm.fs-grant-dax", "tvmm.iommu", "tvmm.balloon", "tvmm.pmem", "tvmm.ptp",
    "tvmm.scanout-surfaces", "tvmm.snapshot-incremental", "tvmm.cpu-hotplug",
    "android.input", "android.clipboard", "android.notifications", "android.audio",
    "android.camera-grant", "android.file-grant", "android.job-sandbox",
    "probes.signed-native", "probes.resource", "probes.maps-and-rings", "probes.helper-isolation",
    "trace.per-cpu-events", "trace.user-ring", "trace.monotonic", "trace.counter-callchains",
    "trace.crash-report", "trace.debug-dump", "trace.stop-all", "trace.release-no-debugger",
    "train.hv-version", "train.changelog", "train.decisions", "train.external-contracts",
    "security.attestation-challenge", "security.key-isolation", "device.kmetal-paravirtual-gpu",
    "tvmm.kmetal-context-grants", "tvmm.kmetal-clear-blit", "tvmm.kmetal-ordered-release",
    "tvmm.kmetal-quarantine", "tvmm.mosaic-present-deadline",
  ] + limitCases + diagnosticCases + probeHooks + decisionCases
}

// One case for every row of Appendix B (section 38), superseded rows
// included: a train proves each decision of the log it was built from.
// `decisionCasesTrackTheNormativeAppendixBLog` holds this to the table.
let decisionCases =
  (1...54).map { String(format: "decision.TW-%03d", $0) }

struct LimitRequirement {
  let key, rule, first, second, unit: String

  var row: String {
    [key, rule, first, second, unit].joined(separator: "\t")
  }
}

// §32, in the same order as the normative table except that independent
// default/policy and message byte/handle rows are separately addressable.
// The numeric spellings are decimal and exact; adapters must not parse them
// through a floating-point type.
let limitRequirements = [
  LimitRequirement(key: "limits.cpus", rule: "maximum", first: "4096", second: "-", unit: "cpus"),
  LimitRequirement(
    key: "limits.physical-memory", rule: "maximum", first: "4503599627370496", second: "-",
    unit: "bytes"),
  LimitRequirement(key: "limits.numa-nodes", rule: "maximum", first: "64", second: "-", unit: "nodes"),
  LimitRequirement(
    key: "limits.processes", rule: "maximum", first: "1048576", second: "-", unit: "processes"),
  LimitRequirement(
    key: "limits.threads-default", rule: "maximum", first: "8192", second: "-",
    unit: "threads-per-process"),
  LimitRequirement(
    key: "limits.threads-policy", rule: "maximum", first: "65536", second: "-",
    unit: "threads-per-process"),
  LimitRequirement(
    key: "limits.handles-default", rule: "maximum", first: "65536", second: "-",
    unit: "handles-per-process"),
  LimitRequirement(
    key: "limits.handles-policy", rule: "maximum", first: "1048576", second: "-",
    unit: "handles-per-process"),
  LimitRequirement(
    key: "limits.channel-bytes", rule: "maximum", first: "65536", second: "-",
    unit: "bytes-per-message"),
  LimitRequirement(
    key: "limits.channel-handles", rule: "maximum", first: "64", second: "-",
    unit: "handles-per-message"),
  LimitRequirement(
    key: "limits.queue-default", rule: "maximum", first: "1024", second: "-",
    unit: "messages-per-channel"),
  LimitRequirement(
    key: "limits.queue-option", rule: "maximum", first: "65536", second: "-",
    unit: "messages-per-channel"),
  LimitRequirement(
    key: "limits.port-packets", rule: "maximum", first: "65536", second: "-",
    unit: "pending-user-packets-per-port"),
  LimitRequirement(
    key: "limits.ring-range-and-power-of-two", rule: "inclusive-power-of-two-range", first: "64",
    second: "65536", unit: "entries"),
  LimitRequirement(
    key: "limits.mappings", rule: "maximum", first: "1048576", second: "-",
    unit: "mappings-per-process"),
  LimitRequirement(
    key: "limits.memory-object-bytes", rule: "maximum", first: "70368744177664", second: "-",
    unit: "bytes"),
  LimitRequirement(
    key: "limits.timers", rule: "maximum", first: "65536", second: "-", unit: "timers-per-process"),
  LimitRequirement(
    key: "limits.virtual-machines", rule: "maximum", first: "64", second: "-",
    unit: "virtual-machines-per-process"),
  LimitRequirement(
    key: "limits.vcpus", rule: "maximum", first: "512", second: "-",
    unit: "virtual-cpus-per-machine"),
  LimitRequirement(
    key: "limits.probe-instructions", rule: "maximum", first: "1000000", second: "-",
    unit: "worst-case-instructions"),
  LimitRequirement(
    key: "limits.probe-map-entries", rule: "maximum", first: "16777216", second: "-",
    unit: "entries-per-map"),
]

private let limitCases = limitRequirements.map(\.key)

// The adapter must not transcribe the health-prefix contract from prose. The
// sealed definitions therefore carry the exact header/version and positional
// field sequence for every limit. The numeric field names differ between a
// plain maximum and the ring's inclusive power-of-two range; the strict parser
// binds their values to the decimal boundaries in the corresponding `limit`
// row rather than trusting the capture. Reordering these names is malformed
// evidence even when the population is otherwise complete.
func limitEvidenceFields(_ rule: String) -> String {
  let identity = ["collection", "key", "arch", "build", "rule", "unit"]
  let numeric =
    rule == "maximum"
    ? ["boundary-accepted", "beyond-rejected"]
    : [
      "lower-boundary-accepted", "upper-boundary-accepted", "below-range-rejected",
      "above-range-rejected", "non-power-rejected",
    ]
  let health = [
    "override", "cleanup", "partial-success", "machine-processors", "concurrent-actors",
    "concurrent-use", "concurrent-overcommit", "concurrent-cleanup",
  ]
  return (identity + numeric + health).joined(separator: ",")
}

func limitEvidenceRow(_ requirement: LimitRequirement) -> String {
  [
    "limit-evidence", requirement.key, "tarwin-limit-health", "v3",
    limitEvidenceFields(requirement.rule),
  ].joined(separator: "\t")
}

struct FuzzRequirement {
  let key, method, surface, mutations, inputs, evidence, failure: String

  var row: String {
    ["fuzz", key, method, surface, mutations, inputs, evidence, failure].joined(separator: "\t")
  }
}

// §34.1 makes coverage-guided fuzzing continuous. The controller does not
// invent a finite completion count: a pass is a current-health capture from
// the always-on fuzzer for this exact architecture and build, not a one-off
// seed run. The capture is reviewed with the archive; these machine-readable
// fields tell the adapter exactly what it must bind.
let fuzzRequirements = [
  FuzzRequirement(
    key: "syscall.continuous-fuzz", method: "coverage-guided", surface: "system-call-entry",
    mutations: "call-numbers,argument-registers,argument-blocks,user-memory",
    inputs: "valid-and-invalid",
    evidence: "active-run,coverage,corpus,executions,counterexamples",
    failure: "kernel-fault,panic,hang,register-or-memory-corruption"),
  FuzzRequirement(
    key: "ring.continuous-fuzz", method: "coverage-guided", surface: "port-ring-protocol",
    mutations: "ring-geometries,cursors,operation-records,completion-capacity",
    inputs: "valid-and-invalid",
    evidence: "active-run,coverage,corpus,executions,counterexamples",
    failure: "kernel-fault,panic,hang,lost-duplicated-or-misordered-completion"),
]

private let diagnosticCases = diagnosticDefinitions.map(\.key)

private let probeHooks = [
  "tracepoint", "function", "scheduler", "syscall", "block-file", "packet", "endpoint", "audit",
].map { "probes.hook." + $0 }

func platformCases(_ arch: String, backend: String?) -> [String] {
  switch arch {
  case "aarch64":
    return [
      "hv.vhe-stage2", "hv.vgic-its", "hv.vgic-ack-eoi", "hv.vgic-masked-pending",
      "hv.cntvoff", "hv.virtual-timer-ppi", "hv.arm-scalar-mmio",
    ]
  case "rv64":
    return [
      "hv.hs-gstage", "hv.imsic", "hv.imsic-guest-file", "hv.imsic-claim",
      "hv.htimedelta", "hv.vstimecmp", "hv.rv-scalar-mmio", "hv.rv-compressed-mmio",
    ]
  case "x64":
    let common = ["hv.exit.port-io", "hv.tsc-offset-scale"]
    if backend == "vmx" { return common + ["hv.vmx-ept", "hv.apicv"] }
    if backend == "svm" { return common + ["hv.svm-npt", "hv.avic"] }
    return common + ["hv.vmx-ept", "hv.apicv", "hv.svm-npt", "hv.avic"]
  default: return []
  }
}

struct Budget {
  let name: String
  let baseline: String
  /// Exact positive positional decimal threshold sealed in definitions and
  /// used by scoring. Keeping it as text avoids making the host's binary
  /// floating-point spelling part of a train-blocking requirement.
  let limitText: String
  let lower: Bool
  let unit: String

  /// Host convenience form for diagnostics and spec-ledger comparisons. It
  /// is never the scoring representation.
  var limit: Double { Double(limitText) ?? .infinity }

  init(name: String, baseline: String, limit: String, lower: Bool, unit: String) {
    precondition(exactPositiveMeasurement(limit) != nil, "budget limit is not positive decimal")
    self.name = name
    self.baseline = baseline
    self.limitText = limit
    self.lower = lower
    self.unit = unit
  }
}

func budgets(_ battery: Bool) -> [Budget] {
  var all: [Budget] = []
  for key in ["switch", "wake", "ipc.pipe", "ipc.unix-socket", "ipc.futex"] {
    all.append(Budget(name: key, baseline: "linux", limit: "1", lower: true, unit: "microseconds"))
  }
  for key in ["fault.anon", "fault.file", "launch.main"] {
    all.append(Budget(name: key, baseline: "linux", limit: "1.05", lower: true, unit: "microseconds"))
  }
  for key in [
    "fio.read4k.q1", "fio.write4k.q1", "fio.read4k.q32", "fio.write4k.q32",
  ] {
    all.append(
      Budget(name: key, baseline: "linux-io_uring", limit: "0.95", lower: false, unit: "operations-per-second"))
  }
  for key in ["fio.read1m.seq", "fio.write1m.seq"] {
    all.append(
      Budget(name: key, baseline: "linux-io_uring", limit: "0.95", lower: false, unit: "bytes-per-second"))
  }
  for key in ["create", "lookup", "rename", "delete"] {
    all.append(
      Budget(
        name: "metadata." + key, baseline: "best-fs", limit: "0.95", lower: false,
        unit: "operations-per-second"))
  }
  all.append(Budget(name: "iperf3.tcp", baseline: "linux", limit: "0.95", lower: false, unit: "bits-per-second"))
  all.append(Budget(name: "netperf.tcp_rr", baseline: "linux", limit: "0.95", lower: false, unit: "transactions-per-second"))
  all.append(Budget(name: "udp.pps", baseline: "linux", limit: "0.95", lower: false, unit: "packets-per-second"))
  for key in ["spec2017.rate", "spec2017.speed"] {
    all.append(Budget(name: key, baseline: "linux", limit: "0.99", lower: false, unit: "spec-score"))
  }
  all.append(Budget(name: "swiftpm.tarwin-corpus", baseline: "linux", limit: "0.95", lower: false, unit: "builds-per-second"))
  all.append(
    Budget(
      name: "guest.kernel-build.rate", baseline: "kvm", limit: "0.95", lower: false,
      unit: "builds-per-second"))
  if battery {
    for key in ["power.idle", "power.video"] {
      all.append(Budget(name: key, baseline: "linux", limit: "1", lower: true, unit: "watts"))
    }
  }
  all.append(Budget(name: "ipc.service-call-64b-us", baseline: "absolute", limit: "0.6", lower: true, unit: "microseconds"))
  all.append(Budget(name: "device.interrupt-wake-us", baseline: "absolute", limit: "5", lower: true, unit: "microseconds"))
  all.append(Budget(name: "net.loopback-tcp-rr-us", baseline: "absolute", limit: "8", lower: true, unit: "microseconds"))
  all.append(
    Budget(
      name: "net.tcp-one-flow-100gbe-line-rate", baseline: "absolute",
      limit: "100000000000", lower: false, unit: "bits-per-second"))
  all.append(Budget(name: "net.udp-small-packet-per-core", baseline: "linux-io_uring", limit: "0.95", lower: false, unit: "packets-per-second-per-core"))
  all.append(Budget(name: "boot.soft-reboot-services-us", baseline: "absolute", limit: "3000000", lower: true, unit: "microseconds"))
  all.append(Budget(name: "interactive.wake-p99-us", baseline: "absolute", limit: "50", lower: true, unit: "microseconds"))
  all.append(Budget(name: "deadline.release-p999-us", baseline: "absolute", limit: "20", lower: true, unit: "microseconds"))
  all.append(Budget(name: "switch.same-process-us", baseline: "absolute", limit: "0.8", lower: true, unit: "microseconds"))
  all.append(Budget(name: "switch.cross-process-us", baseline: "absolute", limit: "1.2", lower: true, unit: "microseconds"))
  all.append(Budget(name: "hv.mmio-us", baseline: "absolute", limit: "2", lower: true, unit: "microseconds"))
  all.append(Budget(name: "hv.hypercall-us", baseline: "absolute", limit: "0.5", lower: true, unit: "microseconds"))
  all.append(Budget(name: "hv.cpu-bound", baseline: "bare-metal", limit: "0.98", lower: false, unit: "work-per-second"))
  all.append(Budget(name: "probe.trivial-ns", baseline: "absolute", limit: "50", lower: true, unit: "nanoseconds"))
  return all
}
