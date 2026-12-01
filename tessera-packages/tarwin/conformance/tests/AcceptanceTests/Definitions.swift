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

@Test func suiteCatalogCoversSchedulingMechanismsAndEveryTrainDecision() {
  let keys = cases()
  #expect(keys.contains("sched.kernel-floating-point"))
  #expect(keys.contains("sched.lazy-extended-vector"))
  #expect(keys.contains("decision.TW-023"))
  #expect(!keys.contains("decision.TW-024"))
}

@Test func physicalDefinitionsBindLimitsBudgetsAndUnits() throws {
  let ref = try #require(reference("physical\tx64\tboard\tt1\tl1\tyes\tno\tno\tvmx"))
  let text = requiredDefinitions(ref)
  #expect(text.hasPrefix("tarwin-conformance-definitions\tv3\t26.11.1\n"))
  #expect(text.contains("case\tdecision.TW-023\n"))
  #expect(text.contains("limit\tlimits.vcpus\tmaximum\t512\t-\tvirtual-cpus-per-machine\n"))
  #expect(text.contains("budget\tfault.anon\tlinux\t1.05\tlower-is-better\tmicroseconds\t10\n"))
  #expect(text.contains("budget\tfio.read4k.q1\tlinux-io_uring\t0.95\thigher-is-better\toperations-per-second\t10\n"))
  #expect(text.contains("budget\tpower.idle\tlinux\t1.0\tlower-is-better\twatts\t10\n"))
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
  #expect(collect("/usr/bin/true", root.path, ref, id))
  #expect(completedCollection(root.path, ref, id))
  let definitions = root.appendingPathComponent("board.definitions.tsv")
  let exact = try Data(contentsOf: definitions)
  try Data(requiredDefinitions(ref).replacingOccurrences(of: "1000000", with: "999999").utf8)
    .write(to: definitions)
  #expect(!completedCollection(root.path, ref, id))
  try exact.write(to: definitions)
  #expect(completedCollection(root.path, ref, id))
}
