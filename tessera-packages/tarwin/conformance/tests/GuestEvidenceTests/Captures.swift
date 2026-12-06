import Foundation
import Testing

@testable import Acceptance
@testable import QemuSuiteAdapter

// Scores what the conformance guest wrote on a real machine with the real
// adapter parser and the controller's real checker for each planned key (the
// §32 limit checker, the object-population coverage checker, the plain case
// verdict). conformance/guest/run-plan.sh boots the guest on every
// architecture and then runs this test with
// TARWIN_GUEST_EVIDENCE naming the directory that holds the plan, the
// definitions and each machine's serial log; without that directory there is
// no machine output to score and the test is reported as skipped.
private let evidenceDirectory = ProcessInfo.processInfo.environment["TARWIN_GUEST_EVIDENCE"]

@Test(.enabled(if: evidenceDirectory != nil))
func guestCapturesPassTheAdapterParserAndTheControllerCheckers() throws {
  let directory = URL(fileURLWithPath: try #require(evidenceDirectory))
  let planData = try Data(contentsOf: directory.appendingPathComponent("plan.tsv"))
  let definitionsData = try Data(contentsOf: directory.appendingPathComponent("definitions.tsv"))
  let planKeys = try #require(parseQemuSuitePlan(String(decoding: planData, as: UTF8.self)))
  let collection = try #require(
    qemuSuiteDefinitionsCollection(String(decoding: definitionsData, as: UTF8.self)))
  let build = try String(
    contentsOf: directory.appendingPathComponent("build.txt"), encoding: .utf8
  ).trimmingCharacters(in: .whitespacesAndNewlines)
  let processors = Int(try String(
    contentsOf: directory.appendingPathComponent("smp.txt"), encoding: .utf8
  ).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 4

  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-guest-evidence-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  // The machines that ran: all three unless the plan's cases exist on fewer.
  let ran = try String(contentsOf: directory.appendingPathComponent("archs.txt"), encoding: .utf8)
    .split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
  let accepted = ["aarch64", "x64", "rv64"]
  try #require(!ran.isEmpty && ran.allSatisfy { accepted.contains($0) })
  for arch in ran {
    let serialLog = try Data(contentsOf: directory.appendingPathComponent(arch + ".serial.log"))
    let transcript = try #require(
      parseQemuSuiteTranscript(
        serialLog, firmwarePreamble: qemuSuiteFirmwareOwnsSerialFirst(arch: arch)),
      Comment(rawValue: arch))
    #expect(
      validatedQemuSuiteTranscript(
        transcript, arch: arch, build: build, collection: collection, planKeys: planKeys,
        planSHA256: sha256Hex(planData), definitionsSHA256: sha256Hex(definitionsData), processors: processors),
      Comment(rawValue: arch))
    #expect(transcript.completion == .complete, Comment(rawValue: arch))

    let serial = "guest-" + arch
    #expect(
      writeQemuSuiteEvidence(
        root: root, serial: serial, frames: transcript.cases, arch: arch, build: build))
    let reference = Reference(
      target: .qemuSuite, arch: arch, serial: serial, tarwin: build, linux: "none",
      battery: false, nested: false, confidential: false, backend: nil, storage: nil)
    for key in planKeys {
      #expect(
        suiteVerdict(root: root.path, ref: reference, key: key, collection: collection) == .passed,
        Comment(rawValue: arch + " " + key))
    }
  }
}

// The System calls suite (§34.1) on the guest. Each capture must be a
// complete account of the train's calls that the controller's coverage
// checker accepts as a record (PASS or FAIL, never NOT VERIFIED). A call the
// image composes must have executed with valid arguments, or refused invalid
// ones; a call no provider of the image serves is `not-composed`, which is
// why the suite's verdict is FAIL until the kernel composition serves every
// call. `syscall-boundary.tsv` records which calls reach their outcome on
// every machine: fewer is a regression, more means the record is out of date
// (`check-syscalls-guest.sh --record` rewrites it in the same request).
private let syscallBoundary = ProcessInfo.processInfo.environment["TARWIN_GUEST_SYSCALL_BOUNDARY"]

@Test(.enabled(if: evidenceDirectory != nil && syscallBoundary != nil))
func guestSyscallCoverageMatchesTheRecordedBoundary() throws {
  let directory = URL(fileURLWithPath: try #require(evidenceDirectory))
  let boundaryURL = URL(fileURLWithPath: try #require(syscallBoundary))
  let record = ProcessInfo.processInfo.environment["TARWIN_GUEST_SYSCALL_RECORD"] == "1"
  let planData = try Data(contentsOf: directory.appendingPathComponent("plan.tsv"))
  let definitionsData = try Data(contentsOf: directory.appendingPathComponent("definitions.tsv"))
  let planKeys = try #require(parseQemuSuitePlan(String(decoding: planData, as: UTF8.self)))
  try #require(Set(planKeys) == ["syscall.valid-index", "syscall.invalid-index"])
  let collection = try #require(
    qemuSuiteDefinitionsCollection(String(decoding: definitionsData, as: UTF8.self)))
  let build = try String(
    contentsOf: directory.appendingPathComponent("build.txt"), encoding: .utf8
  ).trimmingCharacters(in: .whitespacesAndNewlines)
  let processors = Int(try String(
    contentsOf: directory.appendingPathComponent("smp.txt"), encoding: .utf8
  ).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 4
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-guest-syscalls-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let ran = try String(contentsOf: directory.appendingPathComponent("archs.txt"), encoding: .utf8)
    .split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
  try #require(Set(ran) == ["aarch64", "x64", "rv64"])

  // key -> rows reached on every machine.
  var reached: [String: Set<String>] = [:]
  for arch in ran {
    let serialLog = try Data(contentsOf: directory.appendingPathComponent(arch + ".serial.log"))
    let transcript = try #require(
      parseQemuSuiteTranscript(
        serialLog, firmwarePreamble: qemuSuiteFirmwareOwnsSerialFirst(arch: arch)),
      Comment(rawValue: arch))
    #expect(
      validatedQemuSuiteTranscript(
        transcript, arch: arch, build: build, collection: collection, planKeys: planKeys,
        planSHA256: sha256Hex(planData), definitionsSHA256: sha256Hex(definitionsData), processors: processors),
      Comment(rawValue: arch))
    #expect(transcript.completion == .complete, Comment(rawValue: arch))
    let serial = "guest-" + arch
    #expect(
      writeQemuSuiteEvidence(
        root: root, serial: serial, frames: transcript.cases, arch: arch, build: build))
    let reference = Reference(
      target: .qemuSuite, arch: arch, serial: serial, tarwin: build, linux: "none",
      battery: false, nested: false, confidential: false, backend: nil, storage: nil)
    for key in planKeys {
      let health = syscallCoverageHealth(
        root: root.path, ref: reference, key: key, collection: collection)
      #expect(health != nil, Comment(rawValue: arch + " " + key + ": not a coverage record"))
      let wanted = key == "syscall.valid-index" ? "valid-executed" : "invalid-rejected"
      let capture = try String(
        contentsOf: root.appendingPathComponent(serial).appendingPathComponent(key)
          .appendingPathComponent("tarwin-1.log"), encoding: .utf8)
      var rows = Set<String>()
      for line in capture.components(separatedBy: "\n") {
        let fields = line.components(separatedBy: "\t")
        guard fields.count == 4, fields[0] == "call" else { continue }
        // A composed call that did not reach its outcome is a kernel defect,
        // not a missing composition.
        #expect(
          fields[3] == wanted || fields[3] == "not-composed",
          Comment(rawValue: arch + " " + key + " " + line))
        if fields[3] == wanted { rows.insert(key + "\t" + fields[1] + "\t" + fields[2]) }
      }
      #expect(!capture.contains("\nFAILED "), Comment(rawValue: arch + " " + key))
      reached[key] = reached[key].map { $0.intersection(rows) } ?? rows
    }
  }
  let all = reached.values.reduce(into: Set<String>()) { $0.formUnion($1) }
  func order(_ a: String, _ b: String) -> Bool {
    let x = a.components(separatedBy: "\t"), y = b.components(separatedBy: "\t")
    return x[0] != y[0] ? x[0] > y[0] : UInt64(x[1])! < UInt64(y[1])!
  }
  let header = [
    "# System calls the conformance guest executes on aarch64, x64 and rv64 (see README.md).",
    "# key, call number, symbol. Written by `check-syscalls-guest.sh --record`; do not edit by hand.",
  ]
  if record {
    let text = (header + all.sorted(by: order)).joined(separator: "\n") + "\n"
    try text.write(to: boundaryURL, atomically: true, encoding: .utf8)
  } else {
    let recorded = Set(
      try String(contentsOf: boundaryURL, encoding: .utf8).components(separatedBy: "\n")
        .filter { !$0.isEmpty && !$0.hasPrefix("#") })
    #expect(recorded.subtracting(all).isEmpty, "regression: recorded calls no longer reach their outcome")
    #expect(all.subtracting(recorded).isEmpty, "the recorded boundary is out of date: record it again")
  }
}
