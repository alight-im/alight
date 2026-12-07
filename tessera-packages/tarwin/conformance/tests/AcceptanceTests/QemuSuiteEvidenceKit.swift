import Foundation
import Testing

@testable import Acceptance

private func qemuPreflightFixture(
) throws -> (base: URL, root: URL, ref: Reference, collection: UUID) {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let root = base.appendingPathComponent("archive")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let ref = try #require(qemuSuiteReference("qemu-suite\tx64\tvirt\ttrain\tyes\tno\tvmx"))
  let collection = UUID()
  try Data((collection.uuidString + "\n" + ref.row + "\n").utf8)
    .write(to: root.appendingPathComponent("collection.tsv"))
  try Data(requiredDefinitions(ref, run: collection).utf8)
    .write(to: root.appendingPathComponent(ref.serial + ".definitions.tsv"))
  try writeQemuExecutionEvidence(root: root, ref: ref, collection: collection)
  return (base, root, ref, collection)
}

@Test func qemuSuiteEvidencePreflightAcceptsExactlyBoundExecutionHandoff() throws {
  let (base, root, ref, _) = try qemuPreflightFixture()
  defer { try? FileManager.default.removeItem(at: base) }
  #expect(QemuSuiteEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: ref.serial).isEmpty)
}

@Test func qemuSuiteEvidencePreflightNamesEnrollmentAndDefinitionsDefects() throws {
  let (base, root, ref, _) = try qemuPreflightFixture()
  defer { try? FileManager.default.removeItem(at: base) }
  #expect(!QemuSuiteEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: "not-enrolled").isEmpty)

  let definitions = root.appendingPathComponent(ref.serial + ".definitions.tsv")
  let original = try Data(contentsOf: definitions)
  try Data("tampered definitions\n".utf8).write(to: definitions)
  #expect(!QemuSuiteEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: ref.serial).isEmpty)
  try original.write(to: definitions)
  #expect(QemuSuiteEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: ref.serial).isEmpty)
}

@Test func qemuSuiteEvidencePreflightRechecksFramedTranscriptDeeply() throws {
  let (base, root, ref, _) = try qemuPreflightFixture()
  defer { try? FileManager.default.removeItem(at: base) }
  try mutateQemuTranscript(root: root, ref: ref) { transcript in
    guard let range = transcript.range(of: Data("\tpass\t".utf8)) else { return }
    transcript.replaceSubrange(range, with: Data("\tfail\t".utf8))
  }
  let diagnostics = QemuSuiteEvidenceKit.validateArchive(
    archiveRoot: root.path, serial: ref.serial)
  #expect(!diagnostics.isEmpty)
  #expect(diagnostics.allSatisfy { $0.component != "inventory-row" })
}
