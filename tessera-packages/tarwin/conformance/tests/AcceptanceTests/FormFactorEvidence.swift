import Foundation
import Testing

@testable import Acceptance

private func writeFormFactorCapture(
  root: URL, ref: Reference, collection: UUID, result: String,
  captureRole: String? = nil, raw: String = "physical inspection notes\n",
  transform: ((String) -> String)? = nil
) throws {
  let directory = root.appendingPathComponent(ref.serial).appendingPathComponent(roleKey)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let stem = directory.appendingPathComponent("tarwin-1")
  var prefix = requiredFormFactorEvidence(
    ref: ref, collection: collection, role: captureRole ?? result)
  if let transform { prefix = transform(prefix) }
  try Data((prefix + raw).utf8).write(to: stem.appendingPathExtension("log"))
  let row = [
    "26.11.1", ref.target.rawValue, ref.arch, ref.serial, roleKey, "tarwin", ref.tarwin,
    "1", result,
  ].joined(separator: "\t")
  try Data(row.utf8).write(to: stem.appendingPathExtension("tsv"))
}

@Test func formFactorCaptureEstablishesEverySealedRole() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let row = "physical\taarch64\tboard\ttarwin-build\tlinux-build\tno\tno\tno\tstorage=none"
  let ref = try #require(reference(row))
  let collection = UUID()
  for role in platformFormFactorRoles {
    try? FileManager.default.removeItem(at: root.appendingPathComponent(ref.serial))
    try writeFormFactorCapture(root: root, ref: ref, collection: collection, result: role)
    #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == role)
    #expect(
      ReferenceEvidenceKit.validFormFactorCapturePair(
        archiveRoot: root.path, inventoryRow: row, collectionID: collection.uuidString))
  }
}

@Test func adapterKitSerializesTheControllerCanonicalFormFactorPrefix() throws {
  let row = "physical\taarch64\tboard\ttarwin-build\tlinux-build\tno\tno\tno\tstorage=none"
  let ref = try #require(reference(row))
  let collection = UUID()
  for role in ReferenceEvidenceKit.formFactorRoles {
    #expect(
      ReferenceEvidenceKit.formFactorCapturePrefix(
        inventoryRow: row, collectionID: collection.uuidString, role: role)
        == requiredFormFactorEvidence(ref: ref, collection: collection, role: role))
  }
  #expect(
    ReferenceEvidenceKit.formFactorCapturePrefix(
      inventoryRow: row, collectionID: collection.uuidString, role: "mainframe") == nil)
  #expect(
    ReferenceEvidenceKit.formFactorCapturePrefix(
      inventoryRow: row, collectionID: collection.uuidString.lowercased(), role: "desktop") == nil)
}

@Test func formFactorCaptureCannotBeUnboundHeaderOnlyOrContradictory() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ref = try #require(
    reference("physical\tx64\tboard\ttarwin-build\tlinux-build\tno\tno\tno\tvmx\tstorage=none"))
  let collection = UUID()

  try writeFormFactorCapture(root: root, ref: ref, collection: collection, result: "desktop")
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == "desktop")
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: UUID()) == nil)

  // The result row cannot choose a different role from the machine-readable
  // capture after scoring has already trusted the capture structure.
  try writeFormFactorCapture(
    root: root, ref: ref, collection: collection, result: "server", captureRole: "desktop")
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == nil)

  // A header alone is not an executed physical observation: at least one raw
  // byte of laboratory evidence must follow the exact terminator.
  try writeFormFactorCapture(
    root: root, ref: ref, collection: collection, result: "desktop", raw: "")
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == nil)

  // The approved machine identity is cross-bound, not merely named somewhere
  // in prose. Substitution is malformed evidence even when every other row is exact.
  try writeFormFactorCapture(
    root: root, ref: ref, collection: collection, result: "desktop",
    transform: { $0.replacingOccurrences(of: "machine-identity\tboard", with: "machine-identity\tother-board") })
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == nil)

  // Row order and population are canonical. An additional fact cannot hide
  // inside the strict prefix; it belongs in raw review notes instead.
  try writeFormFactorCapture(
    root: root, ref: ref, collection: collection, result: "desktop",
    transform: { $0.replacingOccurrences(of: "observation\tcomplete", with: "observation\tcomplete\nasset-tag\tA42") })
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == nil)

  // An unknown role and a non-physical target can never become a canonical
  // physical machine classification by reusing this capture shape.
  try writeFormFactorCapture(
    root: root, ref: ref, collection: collection, result: "mainframe")
  #expect(formFactorEvidence(root: root.path, ref: ref, collection: collection) == nil)
  let qemu = try #require(qemuReference("qemu\taarch64\tvirt\ttrain"))
  #expect(formFactorEvidence(root: root.path, ref: qemu, collection: collection) == nil)
}

@Test func formFactorDefinitionsSealTheCaptureFormatAndRolePopulation() throws {
  let ref = try #require(
    reference("physical\taarch64\tboard\ttarwin\tlinux\tno\tno\tno\tstorage=none"))
  let text = requiredDefinitions(ref, run: UUID())
  #expect(text.contains("form-factor-format\ttarwin-form-factor-health\tv1\t"))
  #expect(text.contains("collection-key-arch-serial-build-machine-identity-bound"))
  #expect(text.contains("nonempty-raw-evidence"))
  let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("form-factor-role\t") }
  #expect(rows.count == platformFormFactorRoles.count)
  for role in platformFormFactorRoles {
    #expect(rows.contains("form-factor-role\t" + role + "\tallowed"))
  }
}
