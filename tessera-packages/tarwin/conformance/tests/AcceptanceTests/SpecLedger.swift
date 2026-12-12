import Foundation
import Testing

@testable import Acceptance

private func normativeSpecification() throws -> String {
  let url = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // AcceptanceTests
    .deletingLastPathComponent()  // tests
    .deletingLastPathComponent()  // conformance
    .deletingLastPathComponent()  // tarwin
    .deletingLastPathComponent()  // tessera-packages
    .appendingPathComponent("tessera/roadmap/Tarwin.md")
  return try String(contentsOf: url, encoding: .utf8)
}

private func markdownTable(_ marker: String, _ heading: String) throws -> [String: String] {
  let text = try normativeSpecification()
  guard let start = text.range(of: marker + " " + heading + "\n") else {
    Issue.record("missing normative section \(heading)")
    return [:]
  }
  let body = text[start.upperBound...]
  var rows: [String: String] = [:]
  var headerSeen = false
  for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
    if line.hasPrefix("#") {
      let level = line.prefix(while: { $0 == "#" }).count
      if level <= marker.count { break }
    }
    guard line.hasPrefix("|") else { continue }
    let cells = line.split(separator: "|", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard cells.count == 2, cells[1] != "---", !cells[0].contains("---")
    else { continue }
    if !headerSeen {
      headerSeen = true
      continue
    }
    rows[cells[0]] = cells[1]
  }
  return rows
}

private func decimalTokens(in text: String) -> [UInt64] {
  guard let expression = try? NSRegularExpression(pattern: #"2\^[0-9]+|[0-9][0-9,]*"#)
  else { return [] }
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  return expression.matches(in: text, range: range).compactMap { match in
    guard let tokenRange = Range(match.range, in: text) else { return nil }
    let token = text[tokenRange]
    if token.hasPrefix("2^"), let exponent = Int(token.dropFirst(2)), exponent < 64 {
      return UInt64(1) << UInt64(exponent)
    }
    return UInt64(token.filter(\.isNumber))
  }
}

private func limitValue(_ key: String, _ field: KeyPath<LimitRequirement, String>) -> UInt64? {
  limitRequirements.first { $0.key == key }.flatMap { UInt64($0[keyPath: field]) }
}

// The acceptance definitions are the machine-readable contract given to lab
// adapters. Keep them anchored to the normative table itself: adding or
// changing a §32 row without updating the sealed definitions must fail here,
// not first in a lab run.
@Test func limitDefinitionsTrackTheNormativeSection32Table() throws {
  let rows = try markdownTable("##", "32. Limits")
  let expectedRows: Set<String> = [
    "CPUs", "Physical memory", "NUMA nodes", "Processes (system)",
    "Threads per process", "Handles per process", "Channel message", "Channel queue",
    "Port pending user packets", "Ring entries", "Mappings per process",
    "Memory object size", "Timers per process", "Virtual machines per process",
    "Virtual CPUs per machine", "Probe worst-case instructions", "Probe map capacity",
  ]
  #expect(Set(rows.keys) == expectedRows)

  func tokens(_ row: String) throws -> [UInt64] {
    let text = try #require(rows[row], Comment(rawValue: row))
    return decimalTokens(in: text)
  }
  func require(_ row: String, _ key: String) throws {
    try #expect(tokens(row) == [#require(limitValue(key, \.first))])
  }

  try require("CPUs", "limits.cpus")
  #expect(referenceMaximumLogicalCPUs == limitValue("limits.cpus", \.first))
  try require("Physical memory", "limits.physical-memory")
  try require("NUMA nodes", "limits.numa-nodes")
  try require("Processes (system)", "limits.processes")
  #expect(
    try tokens("Threads per process") == [
      #require(limitValue("limits.threads-default", \.first)),
      #require(limitValue("limits.threads-policy", \.first)),
    ])
  #expect(
    try tokens("Handles per process") == [
      #require(limitValue("limits.handles-default", \.first)),
      #require(limitValue("limits.handles-policy", \.first)),
    ])
  #expect(
    try tokens("Channel message") == [
      #require(limitValue("limits.channel-bytes", \.first)),
      #require(limitValue("limits.channel-handles", \.first)),
    ])
  #expect(
    try tokens("Channel queue") == [
      #require(limitValue("limits.queue-default", \.first)),
      #require(limitValue("limits.queue-option", \.first)),
    ])
  try require("Port pending user packets", "limits.port-packets")
  #expect(
    try tokens("Ring entries") == [
      #require(limitValue("limits.ring-range-and-power-of-two", \.first)),
      #require(limitValue("limits.ring-range-and-power-of-two", \.second)),
    ])
  try require("Mappings per process", "limits.mappings")
  try require("Memory object size", "limits.memory-object-bytes")
  try require("Timers per process", "limits.timers")
  try require("Virtual machines per process", "limits.virtual-machines")
  try require("Virtual CPUs per machine", "limits.vcpus")
  try require("Probe worst-case instructions", "limits.probe-instructions")
  try require("Probe map capacity", "limits.probe-map-entries")
}

// Section 34.2 is the train-blocking performance contract. This ledger does
// not remeasure anything; it proves every normative benchmark row has at
// least one sealed budget key, so a spec addition cannot silently fall out of
// collection plans.
@Test func performanceBudgetsTrackTheNormativeSection342Table() throws {
  let rows = try markdownTable("###", "34.2 Performance gates")
  let mapping: [String: [String]] = [
    "Thread switch, wake-up latency, IPC round trip (against futex, pipe and Unix-socket ping-pong)": [
      "switch", "wake", "ipc.pipe", "ipc.unix-socket", "ipc.futex",
    ],
    "Anonymous and file page-fault latency": ["fault.anon", "fault.file"],
    "Process launch to first instruction of `main` (against `posix_spawn` of an equivalent program)": [
      "launch.main"
    ],
    "fio 4 KiB random read and write, queue depth 1 and 32; sequential 1 MiB": [
      "fio.read4k.q1", "fio.write4k.q1", "fio.read4k.q32", "fio.write4k.q32",
      "fio.read1m.seq", "fio.write1m.seq",
    ],
    "File metadata operations (create, look up, rename, delete)": [
      "metadata.create", "metadata.lookup", "metadata.rename", "metadata.delete",
    ],
    "iperf3 TCP throughput; netperf TCP_RR; UDP packets per second": [
      "iperf3.tcp", "netperf.tcp_rr", "udp.pps",
    ],
    "SPEC CPU 2017 rate and speed (same compiler and options)": [
      "spec2017.rate", "spec2017.speed",
    ],
    "Building the corpus of Tarwin's Swift packages with SwiftPM": ["swiftpm.tarwin-corpus"],
    "Guest kernel build in a virtual machine": ["guest.kernel-build.rate"],
    "Idle and video-playback power on battery devices": ["power.idle", "power.video"],
    "Interactive targets": [
      "interactive.wake-p99-us", "deadline.release-p999-us", "switch.same-process-us",
      "switch.cross-process-us",
    ],
  ]
  #expect(Set(rows.keys) == Set(mapping.keys))
  let names = Set(budgets(true).map(\.name))
  for (row, keys) in mapping {
    #expect(rows[row] != nil, Comment(rawValue: row))
    #expect(keys.allSatisfy(names.contains), Comment(rawValue: row))
  }
}

private func microsecondCeiling(_ text: String) -> Double? {
  guard text.hasPrefix("≤ "), text.hasSuffix(" µs") else { return nil }
  return Double(text.dropFirst(2).dropLast(3).trimmingCharacters(in: .whitespaces))
}

private func budgetDefinition(named name: String) -> Budget? {
  budgets(true).first { $0.name == name }
}

// The interactive row of §34.2 delegates its exact numeric gates to §12.11.
// Read those targets as well as their names so a normative percentile or
// microsecond change cannot leave the absolute budget definitions stale.
@Test func interactiveBudgetsTrackTheNormativeSection1211Targets() throws {
  let rows = try markdownTable("###", "12.11 Targets")
  let mapping = [
    "Wake-up to running, `UserInteractive`, 99th percentile": "interactive.wake-p99-us",
    "Release jitter, `Deadline`, 99.9th percentile": "deadline.release-p999-us",
    "Thread switch within a process": "switch.same-process-us",
    "Thread switch between processes": "switch.cross-process-us",
  ]
  #expect(Set(rows.keys) == Set(mapping.keys))
  for (row, name) in mapping {
    let target = try #require(rows[row], Comment(rawValue: row))
    let ceiling = try #require(microsecondCeiling(target), Comment(rawValue: target))
    let budget = try #require(budgetDefinition(named: name), Comment(rawValue: name))
    #expect(budget.limit == ceiling, Comment(rawValue: row))
    #expect(budget.baseline == "absolute" && budget.lower && budget.unit == "microseconds")
  }
}

// Section 34.1 is a population requirement, not one blanket functional case.
// Anchor the catalog families to its suite rows so a newly added subsystem or
// a dropped acceptance key is visible before a lab adapter receives a plan.
@Test func functionalCatalogTracksTheNormativeSection341Suites() throws {
  let rows = try markdownTable("###", "34.1 Suites")
  let mapping: [String: [String]] = [
    "Objects and IPC": [
      "objects.types-rights-signals", "objects.handle-lifetime", "ipc.channel", "ipc.port",
      "ipc.ring", "ipc.call", "ipc.cancel", "ipc.peer-death",
    ],
    "System calls": [
      "syscall.valid-index", "syscall.invalid-index", "syscall.continuous-fuzz",
      "ring.continuous-fuzz",
    ],
    "Scheduling": [
      "sched.fairness", "sched.precedence-starvation", "sched.deadline-admission-budget",
      "sched.inheritance-donation", "sched.work-interval", "sched.heterogeneous-placement",
      "sched.kernel-floating-point", "sched.lazy-extended-vector", "sched.preemption-critical-section",
      "time.clock-page", "time.timer-deadlines",
    ],
    "Memory": [
      "memory.cow", "memory.file", "memory.compression-swap", "memory.purge-jetsam",
      "memory.large-pages", "memory.tags", "memory.sva",
    ],
    "Allocator": [
      "allocator.type-isolation", "allocator.zero-tag-quarantine", "allocator.failure",
    ],
    "Loader and code signing": [
      "loader.relocations", "loader.image-integrity", "loader.page-integrity",
      "loader.expiry-revocation", "loader.train-target", "loader.trust-state",
    ],
    "Security": [
      "security.control-flow", "security.shadow-stack", "security.user-memory",
      "security.gated-writer", "security.speculation-cpu-model",
    ],
    "Devices": [
      "device.dma-isolation", "device.interrupts", "device.restart-under-load",
      "device.hotplug-removal",
    ],
    "Storage": ["storage.power-cut", "storage.encryption", "storage.qos"],
    "Network": ["net.packetdrill", "net.ipv6", "net.offloads", "net.filters", "net.vpn"],
    "GPU": [
      "gpu.memory-charging", "gpu.device-local-aperture", "gpu.fences",
      "gpu.doorbell-revocation", "gpu.address-spaces", "gpu.user-mode-queues",
      "gpu.presentation-deadline", "gpu.device-interface", "device.kmetal-paravirtual-gpu",
    ],
    "Hypervisor": [
      "hv.guest-tessera", "hv.guest-linux", "hv.guest-android", "hv.guest-windows",
      "hv.architecture-suite", "hv.device-assignment", "hv.nested", "hv.reject-nested",
      "hv.confidential-attestation", "hv.reject-confidential",
    ],
    "Power": ["power.10000-cycles", "power.connected-standby", "power.wake", "power.thermal"],
    "Boot and update": [
      "boot.ab-fallback", "boot.rollback", "boot.recovery", "boot.soft-reboot",
      "boot.live-update",
    ],
    "Probes": [
      "probes.verifier-positive", "probes.verifier-negative", "probes.hooks", "probes.overhead",
    ],
  ]
  #expect(Set(rows.keys) == Set(mapping.keys))
  var catalog = Set(cases())
  catalog.formUnion([
    "hv.nested", "hv.reject-nested", "hv.confidential-attestation", "hv.reject-confidential",
  ])
  for (suite, keys) in mapping {
    #expect(keys.allSatisfy(catalog.contains), Comment(rawValue: suite))
  }
}

private func decimalScalar(in text: String, pattern: String) -> Double? {
  guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  guard let match = expression.firstMatch(in: text, range: range),
    let tokenRange = Range(match.range(at: 1), in: text)
  else { return nil }
  return Double(text[tokenRange])
}

private func performanceRatioAndDirection(_ requirement: String) -> (Double, Bool)? {
  let lower = requirement.hasPrefix("≤")
  guard lower || requirement.hasPrefix("≥") else { return nil }
  if requirement.contains("×") {
    guard let ratio = decimalScalar(in: requirement, pattern: #"([0-9]+(?:\.[0-9]+)?)×"#)
    else { return nil }
    return (ratio, lower)
  }
  return requirement.contains("Linux") ? (1, lower) : nil
}

private func performanceBaseline(_ requirement: String) -> String? {
  if requirement.contains("io_uring") { return "linux-io_uring" }
  if requirement.contains("ext4") && requirement.contains("btrfs") { return "best-fs" }
  if requirement.contains("KVM") { return "kvm" }
  return requirement.contains("Linux") ? "linux" : nil
}

// The table's ratios are normative, not merely reminders that a row exists.
// Compare every key assigned to a comparative benchmark with the exact
// multiplier, direction and comparator spelled by §34.2.
@Test func performanceBudgetLimitsTrackTheNormativeSection342Requirements() throws {
  let rows = try markdownTable("###", "34.2 Performance gates")
  let keysByRow: [String: [String]] = [
    "Thread switch, wake-up latency, IPC round trip (against futex, pipe and Unix-socket ping-pong)": [
      "switch", "wake", "ipc.pipe", "ipc.unix-socket", "ipc.futex",
    ],
    "Anonymous and file page-fault latency": ["fault.anon", "fault.file"],
    "Process launch to first instruction of `main` (against `posix_spawn` of an equivalent program)": [
      "launch.main"
    ],
    "fio 4 KiB random read and write, queue depth 1 and 32; sequential 1 MiB": [
      "fio.read4k.q1", "fio.write4k.q1", "fio.read4k.q32", "fio.write4k.q32",
      "fio.read1m.seq", "fio.write1m.seq",
    ],
    "File metadata operations (create, look up, rename, delete)": [
      "metadata.create", "metadata.lookup", "metadata.rename", "metadata.delete",
    ],
    "iperf3 TCP throughput; netperf TCP_RR; UDP packets per second": [
      "iperf3.tcp", "netperf.tcp_rr", "udp.pps",
    ],
    "SPEC CPU 2017 rate and speed (same compiler and options)": [
      "spec2017.rate", "spec2017.speed",
    ],
    "Building the corpus of Tarwin's Swift packages with SwiftPM": ["swiftpm.tarwin-corpus"],
    "Guest kernel build in a virtual machine": ["guest.kernel-build.rate"],
    "Idle and video-playback power on battery devices": ["power.idle", "power.video"],
  ]
  #expect(Set(rows.keys).isSuperset(of: Set(keysByRow.keys)))
  for (row, keys) in keysByRow {
    let requirement = try #require(rows[row], Comment(rawValue: row))
    let (ratio, lower) = try #require(
      performanceRatioAndDirection(requirement), Comment(rawValue: requirement))
    let baseline = try #require(performanceBaseline(requirement), Comment(rawValue: requirement))
    for key in keys {
      let budget = try #require(budgetDefinition(named: key), Comment(rawValue: key))
      #expect(budget.limit == ratio && budget.lower == lower && budget.baseline == baseline,
        Comment(rawValue: row + " / " + key))
    }
  }
}

// §12.9 is a hard tracing bound, unlike the geometric-mean comparator rows.
// The archive definition must carry the same microsecond ceiling so CI cannot
// average away one over-long preemption-disabled critical section.
@Test func preemptionTraceBoundTracksTheNormativeSection129Limit() throws {
  let text = try normativeSpecification()
  let microseconds = try #require(
    decimalScalar(
      in: text,
      pattern: #"MUST NOT exceed ([0-9]+(?:\.[0-9]+)?) µs on reference devices"#),
    Comment(rawValue: "missing §12.9 preemption-critical-section bound"))
  let requirement = try #require(
    traceBoundRequirements.first { $0.key == "sched.preemption-critical-section" },
    Comment(rawValue: "missing preemption trace-bound definition"))
  #expect(requirement.unit == "microseconds")
  #expect(Double(requirement.bound) == microseconds)
  #expect(requirement.measurement == "preemption-disabled-critical-section-maximum")
}

// §23.8's exact hypervisor targets are train-relevant budgets even though
// they are outside the summary table in §34.2. Anchor their direction,
// comparator and numeric limits rather than leaving them as unreviewed
// constants in the archive definitions.
@Test func hypervisorBudgetsTrackTheNormativeSection238Targets() throws {
  let rows = try markdownTable("###", "23.8 Targets")
  #expect(Set(rows.keys) == [
    "MMIO exit round trip to the VMM and back", "Hypercall handled in the kernel",
    "Guest CPU-bound performance",
  ])
  for (row, name) in [
    "MMIO exit round trip to the VMM and back": "hv.mmio-us",
    "Hypercall handled in the kernel": "hv.hypercall-us",
  ] {
    let target = try #require(rows[row], Comment(rawValue: row))
    let ceiling = try #require(microsecondCeiling(target), Comment(rawValue: target))
    let budget = try #require(budgetDefinition(named: name), Comment(rawValue: name))
    #expect(budget.limit == ceiling && budget.lower && budget.baseline == "absolute")
  }
  let cpuRow = try #require(rows["Guest CPU-bound performance"], Comment(rawValue: "cpu-bound"))
  let percent = try #require(
    decimalScalar(in: cpuRow, pattern: #"≥ ([0-9]+(?:\.[0-9]+)?)% of bare metal"#),
    Comment(rawValue: cpuRow))
  let cpu = try #require(budgetDefinition(named: "hv.cpu-bound"), Comment(rawValue: "hv.cpu-bound"))
  #expect(cpu.limit == percent / 100 && !cpu.lower && cpu.baseline == "bare-metal")
}

// The trivial-probe overhead budget is a single normative sentence in §27.4.
@Test func probeBudgetTracksTheNormativeTrivialHookOverhead() throws {
  let text = try normativeSpecification()
  let nanoseconds = try #require(
    decimalScalar(
      in: text,
      pattern: #"Overhead of an attached trivial probe: ≤ ([0-9]+(?:\.[0-9]+)?) ns per hook hit"#),
    Comment(rawValue: "missing §27.4 trivial-probe overhead"))
  let probe = try #require(budgetDefinition(named: "probe.trivial-ns"), Comment(rawValue: "probe.trivial-ns"))
  #expect(probe.limit == nanoseconds && probe.lower && probe.baseline == "absolute")
  #expect(probe.unit == "nanoseconds")
  #expect(performanceStatistic(probe.name) == probeTrivialOverheadStatistic)
  #expect(performanceMinimumSamples(probe.name) == probeTrivialOverheadMinimumSamples)
}

// Several subsystem chapters state numeric reference-device targets outside
// the summary table in §34.2. They are still train gates: represent each one
// as an absolute geometric-mean budget in the same units as the archive.
@Test func subsystemLatencyTargetsTrackTheirNormativeCeilings() throws {
  let text = try normativeSpecification()
  let ipcMicroseconds = try #require(
    decimalScalar(
      in: text,
      pattern: #"Round trip of a 64-byte call and reply between two processes on one CPU: ≤ ([0-9]+(?:\.[0-9]+)?) µs"#),
    Comment(rawValue: "missing §16.4 synchronous-call target"))
  let interruptMicroseconds = try #require(
    decimalScalar(
      in: text,
      pattern: #"Interrupt-to-driver-thread wake-up latency: ≤ ([0-9]+(?:\.[0-9]+)?) µs"#),
    Comment(rawValue: "missing §18.2 interrupt wake target"))
  let rebootSeconds = try #require(
    decimalScalar(
      in: text,
      pattern: #"system services running again in ≤ ([0-9]+(?:\.[0-9]+)?) s on reference devices"#),
    Comment(rawValue: "missing §29.3 soft-reboot target"))

  let ipc = try #require(budgetDefinition(named: "ipc.service-call-64b-us"), Comment(rawValue: "ipc budget"))
  #expect(ipc.limit == ipcMicroseconds && ipc.lower && ipc.baseline == "absolute")
  #expect(ipc.unit == "microseconds")
  let interrupt = try #require(budgetDefinition(named: "device.interrupt-wake-us"), Comment(rawValue: "interrupt budget"))
  #expect(interrupt.limit == interruptMicroseconds && interrupt.lower && interrupt.baseline == "absolute")
  #expect(interrupt.unit == "microseconds")
  let reboot = try #require(budgetDefinition(named: "boot.soft-reboot-services-us"), Comment(rawValue: "soft-reboot budget"))
  #expect(reboot.limit == rebootSeconds * 1_000_000 && reboot.lower && reboot.baseline == "absolute")
  #expect(reboot.unit == "microseconds")
}

// §21.6 gives one loopback latency ceiling and one per-core comparative UDP
// rate. Both are archive budgets; neither is a substitute for the separate
// one-flow line-rate target in the same table.
@Test func networkLoopbackAndPerCoreUdpTargetsTrackSection216() throws {
  let rows = try markdownTable("###", "21.6 Targets")
  let loopbackTarget = try #require(
    rows["TCP request-response round trip over loopback"], Comment(rawValue: "missing loopback row"))
  let loopbackCeiling = try #require(microsecondCeiling(loopbackTarget), Comment(rawValue: loopbackTarget))
  let loopback = try #require(budgetDefinition(named: "net.loopback-tcp-rr-us"), Comment(rawValue: "loopback budget"))
  #expect(loopback.limit == loopbackCeiling && loopback.lower && loopback.baseline == "absolute")
  #expect(loopback.unit == "microseconds")

  let udpTarget = try #require(
    rows["UDP small-packet rate per core"], Comment(rawValue: "missing UDP row"))
  let percent = try #require(
    decimalScalar(in: udpTarget, pattern: #"Within ([0-9]+(?:\.[0-9]+)?)% of Linux with io_uring"#),
    Comment(rawValue: udpTarget))
  let udp = try #require(budgetDefinition(named: "net.udp-small-packet-per-core"), Comment(rawValue: "UDP budget"))
  #expect(udp.limit == (100 - percent) / 100 && !udp.lower)
  #expect(udp.baseline == "linux-io_uring" && udp.unit == "packets-per-second-per-core")
}

// The §21.6 line-rate row is an absolute network target rather than a
// comparative §34.2 summary row. Anchor both sides of its method: the 100
// GbE bit rate is the floor, and the experiment remains one TCP flow using
// no more than the normative core allowance.
@Test func oneFlowLineRateBudgetTracksTheNormativeSection216Target() throws {
  let rows = try markdownTable("###", "21.6 Targets")
  let target = try #require(
    rows["TCP throughput, one flow, 100 GbE server"], Comment(rawValue: "missing one-flow row"))
  #expect(target.contains("Line rate"))
  let coreAllowance = try #require(
    decimalScalar(in: target, pattern: #"≤ ([0-9]+) cores"#), Comment(rawValue: target))
  let budget = try #require(
    budgetDefinition(named: performanceOneFlowLineRateKey),
    Comment(rawValue: performanceOneFlowLineRateKey))
  #expect(budget.limit == Double(performance100GbELineRateBitsPerSecond))
  #expect(!budget.lower && budget.baseline == "absolute" && budget.unit == "bits-per-second")
  #expect(coreAllowance == Double(performanceOneFlowLineRateMaximumCores))
  #expect(performanceStatistic(budget.name) == "one-flow-line-rate")

  let evidence = performanceEvidenceRow(budget)
  #expect(evidence.contains("network-flows-1"))
  #expect(
    evidence.contains(
      "network-link-bits-per-second-" + String(performance100GbELineRateBitsPerSecond)))
  #expect(
    evidence.contains(
      "maximum-measurement-cores-" + String(performanceOneFlowLineRateMaximumCores)))
}

// Appendix B grows as the specification is corrected. Every row of the log,
// and nothing else, is a decision case: a decision added to the
// specification without a case would never be asked of a train.
@Test func decisionCasesTrackTheNormativeAppendixBLog() throws {
  let text = try normativeSpecification()
  let start = try #require(
    text.range(of: "## 38. Appendix B: decision log\n"),
    Comment(rawValue: "missing Appendix B"))
  var logged: [String] = []
  for line in text[start.upperBound...].split(separator: "\n") {
    if line.hasPrefix("## ") { break }
    guard line.hasPrefix("| TW-") else { continue }
    let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    logged.append("decision." + (try #require(cells.first)))
  }
  #expect(!logged.isEmpty)
  #expect(Set(logged).count == logged.count)
  #expect(Set(logged) == Set(decisionCases))
  #expect(Set(decisionCases).count == decisionCases.count)
}

// §5.2's platform table is the reference-machine evidence contract. Keep the
// controller's byte minima and entropy vocabulary anchored to the table so a
// unit change or a new ISA entropy mechanism is reviewed here rather than
// drifting inside one parser.
@Test func platformCapabilityEvidenceTracksTheNormativeSection52Table() throws {
  let rows = try markdownTable("###", "5.2 Platform")
  #expect(Set(rows.keys) == [
    "Firmware", "Tables", "IOMMU", "Root of trust", "Memory", "Storage", "Random",
  ])

  let memory = try #require(rows["Memory"], Comment(rawValue: "missing memory row"))
  let memoryNumbers = decimalTokens(in: memory)
  #expect(memory.contains("GiB"))
  #expect(memoryNumbers == [
    UInt64(platformPhoneOrTabletMemoryMinimumBytes / (1 << 30)),
    UInt64(platformMemoryMinimumBytes / (1 << 30)),
  ])

  let storage = try #require(rows["Storage"], Comment(rawValue: "missing storage row"))
  #expect(storage.contains("NVMe 1.4") && storage.contains("UFS 4.0"))
  #expect(decimalTokens(in: storage).contains(platformStorageMinimumBytes / 1_000_000_000))

  let random = try #require(rows["Random"], Comment(rawValue: "missing random row"))
  for phrase in ["FEAT_RNG", "RDSEED", "Zkr", "TPM", "SoC TRNG"] {
    #expect(random.contains(phrase), Comment(rawValue: phrase))
  }
  #expect(platformRandomSources(arch: "aarch64").contains("feat-rng"))
  #expect(!platformRandomSources(arch: "aarch64").contains("rdseed"))
  #expect(!platformRandomSources(arch: "aarch64").contains("zkr"))
  #expect(platformRandomSources(arch: "x64").contains("rdseed"))
  #expect(!platformRandomSources(arch: "x64").contains("feat-rng"))
  #expect(!platformRandomSources(arch: "x64").contains("zkr"))
  #expect(platformRandomSources(arch: "rv64").contains("zkr"))
  #expect(!platformRandomSources(arch: "rv64").contains("feat-rng"))
  #expect(!platformRandomSources(arch: "rv64").contains("rdseed"))
  for arch in ["aarch64", "x64", "rv64"] {
    #expect(platformRandomSources(arch: arch).contains("tpm"))
    #expect(platformRandomSources(arch: arch).contains("soc-trng"))
  }
}

// Physical acceptance must prove that the laboratory machine implements the
// reference ISA, not merely that its inventory row names an architecture.
// Pin the machine-readable feature population to §5.1's mandatory column so
// a spec change cannot leave stale evidence vocabulary behind.
@Test func referenceISAFeatureInventoryTracksTheNormativeHardwareTable() throws {
  let text = try normativeSpecification()
  func mandatory(_ arch: String) throws -> String {
    let line = try #require(
      text.components(separatedBy: "\n").first { $0.hasPrefix("| " + arch + " |") },
      Comment(rawValue: "missing §5.1 row " + arch))
    let cells = line.split(separator: "|", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    let cell: String? = cells.count > 2 ? cells[2] : nil
    return try #require(cell)
  }

  let arm = try mandatory("aarch64")
  #expect(arm.contains("`aarch64.base`") && referenceISATarget("aarch64") == "aarch64.base")
  let armPhrases = [
    ("el2", "EL2"), ("feat-vhe", "FEAT_VHE"), ("feat-pan", "FEAT_PAN"),
    ("feat-pan2", "PAN2"), ("feat-tgran16", "FEAT_TGran16"), ("gicv3", "GICv3"),
    ("generic-timer", "generic timer"), ("psci-1.1", "PSCI 1.1"),
  ]
  #expect(referenceISAFeatures(arch: "aarch64", backend: nil).count == armPhrases.count)
  for (feature, phrase) in armPhrases {
    #expect(referenceISAFeatures(arch: "aarch64", backend: nil).contains(feature), Comment(rawValue: feature))
    #expect(arm.contains(phrase), Comment(rawValue: phrase))
  }

  let x64 = try mandatory("x64")
  #expect(x64.contains("`x64.v3`") && referenceISATarget("x64") == "x64.v3")
  let common = [
    "cet-shadow-stack-user", "cet-shadow-stack-supervisor", "ibt-user", "ibt-supervisor",
    "smep", "smap", "umip", "x2apic", "invariant-tsc", "tsc-deadline",
  ]
  for phrase in [
    "CET shadow stacks", "indirect branch tracking", "user and supervisor mode", "SMEP",
    "SMAP", "UMIP", "x2APIC", "invariant TSC", "TSC-deadline",
  ] {
    #expect(x64.contains(phrase), Comment(rawValue: phrase))
  }
  let vmx = referenceISAFeatures(arch: "x64", backend: "vmx")
  let svm = referenceISAFeatures(arch: "x64", backend: "svm")
  #expect(vmx.prefix(common.count).elementsEqual(common))
  #expect(svm.prefix(common.count).elementsEqual(common))
  #expect(vmx.count == common.count + 4 && svm.count == common.count + 3)
  for feature in ["vmx", "ept", "unrestricted-guest", "posted-interrupts"] {
    #expect(vmx.contains(feature) && !svm.contains(feature), Comment(rawValue: feature))
  }
  for feature in ["svm", "npt", "avic"] {
    #expect(svm.contains(feature) && !vmx.contains(feature), Comment(rawValue: feature))
  }
  #expect(x64.contains("VMX with EPT, unrestricted guest and posted interrupts"))
  #expect(x64.contains("SVM with NPT and AVIC"))

  let rv64 = try mandatory("rv64")
  #expect(rv64.contains("`rv64.base`") && referenceISATarget("rv64") == "rv64.base")
  let rvPhrases = [
    ("rva23s64", "RVA23S64"), ("h-extension", "H extension"), ("sstc", "Sstc"),
    ("svpbmt", "Svpbmt"), ("svinval", "Svinval"), ("svnapot", "Svnapot"),
    ("sv48", "Sv48"), ("zicfiss", "Zicfiss"), ("zicfilp", "Zicfilp"),
    ("ssaia", "Ssaia"), ("imsic", "IMSIC"), ("aplic", "APLIC"), ("sbi-2.0", "SBI 2.0"),
  ]
  #expect(referenceISAFeatures(arch: "rv64", backend: nil).count == rvPhrases.count)
  for (feature, phrase) in rvPhrases {
    #expect(referenceISAFeatures(arch: "rv64", backend: nil).contains(feature), Comment(rawValue: feature))
    #expect(rv64.contains(phrase), Comment(rawValue: phrase))
  }
}
