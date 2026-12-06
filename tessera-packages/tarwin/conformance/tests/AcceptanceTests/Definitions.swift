import Foundation
import Testing

@testable import Acceptance

@Test func section32DefinitionsAreSpecExactAndComplete() {
  #expect(limitRequirements.count == 21)
  #expect(limitRequirements.map(\.key) == [
    "limits.cpus", "limits.physical-memory", "limits.numa-nodes", "limits.processes",
    "limits.threads-default", "limits.threads-policy", "limits.handles-default",
    "limits.handles-policy", "limits.channel-bytes", "limits.channel-handles",
    "limits.queue-default", "limits.queue-option", "limits.port-packets",
    "limits.ring-range-and-power-of-two", "limits.mappings", "limits.memory-object-bytes",
    "limits.timers", "limits.virtual-machines", "limits.vcpus", "limits.probe-instructions",
    "limits.probe-map-entries",
  ])
  let rows = Dictionary(uniqueKeysWithValues: limitRequirements.map { ($0.key, $0.row) })
  #expect(rows["limits.cpus"] == "limits.cpus\tmaximum\t4096\t-\tcpus")
  #expect(rows["limits.physical-memory"] == "limits.physical-memory\tmaximum\t4503599627370496\t-\tbytes")
  #expect(rows["limits.numa-nodes"] == "limits.numa-nodes\tmaximum\t64\t-\tnodes")
  #expect(rows["limits.processes"] == "limits.processes\tmaximum\t1048576\t-\tprocesses")
  #expect(rows["limits.threads-default"] == "limits.threads-default\tmaximum\t8192\t-\tthreads-per-process")
  #expect(rows["limits.threads-policy"] == "limits.threads-policy\tmaximum\t65536\t-\tthreads-per-process")
  #expect(rows["limits.handles-default"] == "limits.handles-default\tmaximum\t65536\t-\thandles-per-process")
  #expect(rows["limits.handles-policy"] == "limits.handles-policy\tmaximum\t1048576\t-\thandles-per-process")
  #expect(rows["limits.channel-bytes"] == "limits.channel-bytes\tmaximum\t65536\t-\tbytes-per-message")
  #expect(rows["limits.channel-handles"] == "limits.channel-handles\tmaximum\t64\t-\thandles-per-message")
  #expect(rows["limits.queue-default"] == "limits.queue-default\tmaximum\t1024\t-\tmessages-per-channel")
  #expect(rows["limits.queue-option"] == "limits.queue-option\tmaximum\t65536\t-\tmessages-per-channel")
  #expect(rows["limits.port-packets"] == "limits.port-packets\tmaximum\t65536\t-\tpending-user-packets-per-port")
  #expect(rows["limits.ring-range-and-power-of-two"] == "limits.ring-range-and-power-of-two\tinclusive-power-of-two-range\t64\t65536\tentries")
  #expect(rows["limits.mappings"] == "limits.mappings\tmaximum\t1048576\t-\tmappings-per-process")
  #expect(rows["limits.memory-object-bytes"] == "limits.memory-object-bytes\tmaximum\t70368744177664\t-\tbytes")
  #expect(rows["limits.timers"] == "limits.timers\tmaximum\t65536\t-\ttimers-per-process")
  #expect(rows["limits.virtual-machines"] == "limits.virtual-machines\tmaximum\t64\t-\tvirtual-machines-per-process")
  #expect(rows["limits.vcpus"] == "limits.vcpus\tmaximum\t512\t-\tvirtual-cpus-per-machine")
  #expect(rows["limits.probe-instructions"] == "limits.probe-instructions\tmaximum\t1000000\t-\tworst-case-instructions")
  #expect(rows["limits.probe-map-entries"] == "limits.probe-map-entries\tmaximum\t16777216\t-\tentries-per-map")
}

@Test func limitDefinitionsSealTheHealthV3EvidencePopulation() throws {
  let ref = try #require(qemuSuiteReference("qemu-suite\taarch64\tvirt\ttrain\tno\tno"))
  let text = requiredDefinitions(ref, run: UUID())
  let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("limit-evidence\t") }
  #expect(rows.count == limitRequirements.count)
  #expect(Set(rows).count == rows.count)
  for requirement in limitRequirements {
    let row = try #require(rows.first { $0.hasPrefix("limit-evidence\t" + requirement.key + "\t") })
    let fields = row.components(separatedBy: "\t")
    #expect(fields.count == 5)
    #expect(fields[2] == "tarwin-limit-health" && fields[3] == "v3")
    let names = fields[4].components(separatedBy: ",")
    #expect(Array(names.prefix(6)) == ["collection", "key", "arch", "build", "rule", "unit"])
    if requirement.rule == "maximum" {
      #expect(names.contains("boundary-accepted") && names.contains("beyond-rejected"))
      #expect(!names.contains("non-power-rejected"))
    } else {
      #expect(names.contains("lower-boundary-accepted") && names.contains("upper-boundary-accepted"))
      #expect(names.contains("below-range-rejected") && names.contains("above-range-rejected"))
      #expect(names.contains("non-power-rejected"))
    }
    for required in [
      "override", "cleanup", "partial-success", "machine-processors", "concurrent-actors", "concurrent-use",
      "concurrent-overcommit", "concurrent-cleanup",
    ] {
      #expect(names.contains(required), Comment(rawValue: requirement.key + ": " + required))
    }
    #expect(Set(names).count == names.count)
  }
}

@Test func suiteCatalogCoversSchedulingMechanismsAndEveryTrainDecision() {
  let keys = cases()
  #expect(keys.contains("sched.kernel-floating-point"))
  #expect(keys.contains("sched.lazy-extended-vector"))
  #expect(keys.contains("sched.preemption-critical-section"))
  #expect(decisionCases.allSatisfy(keys.contains))
}

@Test func section34PerformanceGateDefinitionsAreSpecExact() {
  #expect(budgets(true).map(\.name) == [
    "switch", "wake", "ipc.pipe", "ipc.unix-socket", "ipc.futex",
    "fault.anon", "fault.file", "launch.main",
    "fio.read4k.q1", "fio.write4k.q1", "fio.read4k.q32", "fio.write4k.q32",
    "fio.read1m.seq", "fio.write1m.seq",
    "metadata.create", "metadata.lookup", "metadata.rename", "metadata.delete",
    "iperf3.tcp", "netperf.tcp_rr", "udp.pps",
    "spec2017.rate", "spec2017.speed", "swiftpm.tarwin-corpus", "guest.kernel-build.rate",
    "power.idle", "power.video",
    "ipc.service-call-64b-us", "device.interrupt-wake-us", "net.loopback-tcp-rr-us",
    "net.tcp-one-flow-100gbe-line-rate", "net.udp-small-packet-per-core",
    "boot.soft-reboot-services-us",
    "interactive.wake-p99-us", "deadline.release-p999-us",
    "switch.same-process-us", "switch.cross-process-us",
    "hv.mmio-us", "hv.hypercall-us", "hv.cpu-bound", "probe.trivial-ns",
  ])
  #expect(budgets(true).count == 41)
  #expect(budgets(false).count == 39)
  let rows = Dictionary(uniqueKeysWithValues: budgets(true).map { ($0.name, $0) })
  func require(
    _ key: String, baseline: String, limit: Double, lower: Bool, unit: String
  ) -> Bool {
    guard let budget = rows[key] else { return false }
    return budget.baseline == baseline && budget.limit == limit && budget.lower == lower
      && budget.unit == unit
  }

  for key in ["switch", "wake", "ipc.pipe", "ipc.unix-socket", "ipc.futex"] {
    #expect(require(key, baseline: "linux", limit: 1, lower: true, unit: "microseconds"))
  }
  for key in ["fault.anon", "fault.file", "launch.main"] {
    #expect(require(key, baseline: "linux", limit: 1.05, lower: true, unit: "microseconds"))
  }
  for key in ["fio.read4k.q1", "fio.write4k.q1", "fio.read4k.q32", "fio.write4k.q32"] {
    #expect(require(key, baseline: "linux-io_uring", limit: 0.95, lower: false, unit: "operations-per-second"))
  }
  for key in ["fio.read1m.seq", "fio.write1m.seq"] {
    #expect(require(key, baseline: "linux-io_uring", limit: 0.95, lower: false, unit: "bytes-per-second"))
  }
  for key in ["metadata.create", "metadata.lookup", "metadata.rename", "metadata.delete"] {
    #expect(require(key, baseline: "best-fs", limit: 0.95, lower: false, unit: "operations-per-second"))
  }
  #expect(require("iperf3.tcp", baseline: "linux", limit: 0.95, lower: false, unit: "bits-per-second"))
  #expect(require("netperf.tcp_rr", baseline: "linux", limit: 0.95, lower: false, unit: "transactions-per-second"))
  #expect(require("udp.pps", baseline: "linux", limit: 0.95, lower: false, unit: "packets-per-second"))
  for key in ["spec2017.rate", "spec2017.speed"] {
    #expect(require(key, baseline: "linux", limit: 0.99, lower: false, unit: "spec-score"))
  }
  #expect(require("swiftpm.tarwin-corpus", baseline: "linux", limit: 0.95, lower: false, unit: "builds-per-second"))
  #expect(require("guest.kernel-build.rate", baseline: "kvm", limit: 0.95, lower: false, unit: "builds-per-second"))
  #expect(require("power.idle", baseline: "linux", limit: 1, lower: true, unit: "watts"))
  #expect(require("power.video", baseline: "linux", limit: 1, lower: true, unit: "watts"))
  #expect(budgets(false).contains { $0.name == "power.idle" } == false)
  #expect(budgets(false).contains { $0.name == "power.video" } == false)

  #expect(require("ipc.service-call-64b-us", baseline: "absolute", limit: 0.6, lower: true, unit: "microseconds"))
  #expect(require("device.interrupt-wake-us", baseline: "absolute", limit: 5, lower: true, unit: "microseconds"))
  #expect(require("net.loopback-tcp-rr-us", baseline: "absolute", limit: 8, lower: true, unit: "microseconds"))
  #expect(require("net.tcp-one-flow-100gbe-line-rate", baseline: "absolute", limit: 100_000_000_000, lower: false, unit: "bits-per-second"))
  #expect(require("net.udp-small-packet-per-core", baseline: "linux-io_uring", limit: 0.95, lower: false, unit: "packets-per-second-per-core"))
  #expect(require("boot.soft-reboot-services-us", baseline: "absolute", limit: 3_000_000, lower: true, unit: "microseconds"))
  #expect(require("interactive.wake-p99-us", baseline: "absolute", limit: 50, lower: true, unit: "microseconds"))
  #expect(require("deadline.release-p999-us", baseline: "absolute", limit: 20, lower: true, unit: "microseconds"))
  #expect(require("switch.same-process-us", baseline: "absolute", limit: 0.8, lower: true, unit: "microseconds"))
  #expect(require("switch.cross-process-us", baseline: "absolute", limit: 1.2, lower: true, unit: "microseconds"))
  #expect(require("hv.mmio-us", baseline: "absolute", limit: 2, lower: true, unit: "microseconds"))
  #expect(require("hv.hypercall-us", baseline: "absolute", limit: 0.5, lower: true, unit: "microseconds"))
  #expect(require("hv.cpu-bound", baseline: "bare-metal", limit: 0.98, lower: false, unit: "work-per-second"))
  #expect(require("probe.trivial-ns", baseline: "absolute", limit: 50, lower: true, unit: "nanoseconds"))
}

@Test func continuousFuzzDefinitionsBindTheSpecExactSurfacesAndEvidence() throws {
  #expect(fuzzRequirements.map(\.key) == ["syscall.continuous-fuzz", "ring.continuous-fuzz"])
  let rows = Dictionary(uniqueKeysWithValues: fuzzRequirements.map { ($0.key, $0.row) })
  #expect(
    rows["syscall.continuous-fuzz"]
      == "fuzz\tsyscall.continuous-fuzz\tcoverage-guided\tsystem-call-entry\tcall-numbers,argument-registers,argument-blocks,user-memory\tvalid-and-invalid\tactive-run,coverage,corpus,executions,counterexamples\tkernel-fault,panic,hang,register-or-memory-corruption")
  #expect(
    rows["ring.continuous-fuzz"]
      == "fuzz\tring.continuous-fuzz\tcoverage-guided\tport-ring-protocol\tring-geometries,cursors,operation-records,completion-capacity\tvalid-and-invalid\tactive-run,coverage,corpus,executions,counterexamples\tkernel-fault,panic,hang,lost-duplicated-or-misordered-completion")
  let ref = try #require(qemuSuiteReference("qemu-suite\trv64\tvirt\ttrain\tyes\tno"))
  let id = UUID()
  let text = requiredDefinitions(ref, run: id)
  for row in rows.values {
    #expect(text.contains(row + "\n"))
  }
  #expect(text.contains("coverage\tobjects.types-rights-signals\ttarwin-object-coverage\tv1\tobject-type:defined-pass|reserved-rejected,object-right:enforced,object-signal:observed\n"))
  #expect(text.contains("coverage\tsyscall.valid-index\ttarwin-syscall-coverage\tv1\tcall:valid-executed\n"))
  #expect(text.contains("coverage\tsyscall.invalid-index\ttarwin-syscall-coverage\tv1\tcall:invalid-rejected\n"))
  #expect(!text.components(separatedBy: "\n").contains { $0.hasPrefix("budget\t") })
}

@Test func physicalDefinitionsBindLimitsBudgetsAndUnits() throws {
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tyes\tno\tno\tvmx"))
  let id = UUID()
  let text = requiredDefinitions(ref, run: id)
  #expect(text.hasPrefix("tarwin-conformance-definitions\tv7\t26.11.1\t" + id.uuidString + "\n"))
  for decision in decisionCases { #expect(text.contains("case\t" + decision + "\n")) }
  #expect(text.contains("limit\tlimits.vcpus\tmaximum\t512\t-\tvirtual-cpus-per-machine\n"))
  #expect(text.contains("budget\tfault.anon\tlinux\t1.05\tlower-is-better\tmicroseconds\t10\n"))
  #expect(text.contains("budget\tfio.read4k.q1\tlinux-io_uring\t0.95\thigher-is-better\toperations-per-second\t10\n"))
  #expect(text.contains("budget\tpower.idle\tlinux\t1.0\tlower-is-better\twatts\t10\n"))
  #expect(text.contains("trace-bound\tsched.preemption-critical-section\tpreemption-disabled-critical-section-maximum\tmicroseconds\t20\ttarwin-trace-bound-health\tv1\tcollection,key,arch,build,measurement,unit,bound,samples,worst,violations\n"))
}

@Test func changedDefinitionsInvalidateASealedCollection() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tno\tyes\tno\tvmx"))
  let id = try #require(archiveID(root.path, [ref], create: true))
  for sample in samples(ref) {
    let url = root.appendingPathComponent(ref.serial).appendingPathComponent(sample.stem)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: url.appendingPathExtension("log"))
    try Data("x".utf8).write(to: url.appendingPathExtension("tsv"))
  }
  try writeReferenceEvidence(root: root, ref: ref, collection: id)
  #expect(collect(try acceptanceTool("true"), root.path, ref, id))
  #expect(completedCollection(root.path, ref, id))
  let definitions = root.appendingPathComponent("board.definitions.tsv")
  let exact = try Data(contentsOf: definitions)
  try Data(requiredDefinitions(ref, run: id).replacingOccurrences(of: "1000000", with: "999999").utf8)
    .write(to: definitions)
  #expect(!completedCollection(root.path, ref, id))
  try exact.write(to: definitions)
  #expect(completedCollection(root.path, ref, id))
}
