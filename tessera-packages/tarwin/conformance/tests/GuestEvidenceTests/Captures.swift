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
        planSHA256: sha256Hex(planData), definitionsSHA256: sha256Hex(definitionsData)),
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
