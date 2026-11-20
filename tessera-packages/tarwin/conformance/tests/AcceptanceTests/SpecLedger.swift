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
  let end = body.range(of: "\n## ")?.lowerBound ?? body.endIndex
  var rows: [String: String] = [:]
  var headerSeen = false
  for line in body[..<end].split(separator: "\n", omittingEmptySubsequences: false) {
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
    "Building the corpus of TIR packages with `tirc`": ["tirc.corpus"],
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

private func budget(named name: String) -> Budget? {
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
    let budget = try #require(budget(named: name), Comment(rawValue: name))
    #expect(budget.limit == ceiling, Comment(rawValue: row))
    #expect(budget.baseline == "absolute" && budget.lower && budget.unit == "microseconds")
  }
}
