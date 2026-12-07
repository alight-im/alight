import Foundation

/// Adapter-facing preflight for one conformance-owned QEMU-suite machine
/// archive. The checks are evidence-format checks: they prove that the archived
/// machine description, controller inputs, execution record, framed transcript
/// and per-case byte pairs are bound to one another exactly. They do not turn a
/// passing transcript into physical-reference acceptance, and they do not
/// replace final scoring of the semantic health inside each case capture.
public enum QemuSuiteEvidenceKit {
  private static func collectionInventory(
    _ text: String
  ) -> (id: UUID, rows: [String], references: [Reference])? {
    guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
    var lines = text.components(separatedBy: "\n")
    guard lines.last == "" else { return nil }
    lines.removeLast()
    guard let idText = lines.first, lines.count >= 2,
      let collection = UUID(uuidString: idText), idText == collection.uuidString
    else { return nil }
    let rows = Array(lines.dropFirst())
    let references = rows.compactMap(qemuSuiteReference)
    guard references.count == rows.count else { return nil }
    var serials = Set<String>()
    guard references.allSatisfy({ serials.insert($0.serial.lowercased()).inserted }),
      rows == references.map(\.row).sorted()
    else { return nil }
    return (collection, rows, references)
  }

  /// Validates the immutable handoff of one QEMU-suite machine inside a
  /// collection archive. An empty result means the archive has exactly one
  /// canonical inventory row for `serial`, the exact controller definitions
  /// for that collection, and a semantically bound QEMU execution artifact
  /// whose framed transcript reproduces every planned result row and raw case
  /// capture in catalog order. Diagnostics are stable adapter-facing repair
  /// output, not acceptance evidence.
  ///
  /// This operation intentionally reparses the transcript once. Final
  /// acceptance independently recomputes the same contract together with the
  /// collection receipt; semantic PASS/FAIL/NOT VERIFIED interpretation of
  /// each capture remains the controller's scoring operation.
  public static func validateArchive(
    archiveRoot: String, serial: String
  ) -> [ReferenceEvidenceDiagnostic] {
    let rootURL = URL(fileURLWithPath: archiveRoot).standardizedFileURL
      .resolvingSymlinksInPath()
    let manifestURL = rootURL.appendingPathComponent("collection.tsv")
    guard regularUnlinkedFile(manifestURL, maximum: 16 * 1024 * 1024),
      let manifestText = try? String(contentsOf: manifestURL, encoding: .utf8),
      let manifest = collectionInventory(manifestText)
    else {
      return [ReferenceEvidenceDiagnostic(
        component: "collection-manifest", issue: "missing-malformed-or-unreadable")]
    }

    let matches = manifest.references.filter { $0.serial == serial }
    guard matches.count == 1, let ref = matches.first else {
      return [ReferenceEvidenceDiagnostic(
        component: "inventory-row", issue: matches.isEmpty ? "serial-not-enrolled" : "serial-duplicated")]
    }

    var diagnostics: [ReferenceEvidenceDiagnostic] = []
    func add(_ component: String, _ issue: String) {
      diagnostics.append(ReferenceEvidenceDiagnostic(component: component, issue: issue))
    }

    if readExactDefinitions(archiveRoot, ref, run: manifest.id) == nil {
      add("definitions", "missing-mutated-or-not-controller-canonical")
    }

    guard qemuExecutionEvidence(
      root: archiveRoot, ref: ref, collection: manifest.id, validateTranscript: false) != nil
    else {
      add("qemu-execution", "missing-malformed-inventory-inconsistent-or-digest-mismatched")
      return diagnostics
    }
    guard qemuExecutionEvidence(
      root: archiveRoot, ref: ref, collection: manifest.id, validateTranscript: true) != nil
    else {
      add("qemu-transcript", "missing-malformed-incomplete-or-inconsistent-with-case-evidence")
      return diagnostics
    }
    return diagnostics
  }
}
