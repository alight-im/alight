import Foundation
import QemuExecutionEvidence

extension Reference {
  var row: String {
    if target != .physical {
      var fields = [target.rawValue, arch, serial, tarwin]
      if target == .qemuSuite {
        fields += [nested ? "yes" : "no", confidential ? "yes" : "no"]
      }
      return (fields + (backend.map { [$0] } ?? [])).joined(separator: "\t")
    }
    return
      ([
        "physical", arch, serial, tarwin, linux, battery ? "yes" : "no",
        nested ? "yes" : "no", confidential ? "yes" : "no",
      ] + (backend.map { [$0] } ?? [])
      + (storage.map {
        ["storage=" + ($0.isEmpty ? "none" : $0.joined(separator: ","))]
      } ?? [])).joined(separator: "\t")
  }
}

// The controller owns this metadata. A read-only archive is still required:
// unkeyed hashes detect changed captures, not an operator replacing a whole run.
func archiveID(_ root: String, _ refs: [Reference], create: Bool) -> UUID? {
  let dir = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
  let url = dir.appendingPathComponent("collection.tsv")
  let manifest = refs.map(\.row).sorted().joined(separator: "\n") + "\n"
  if create {
    let id = UUID()
    let data = Data((id.uuidString + "\n" + manifest).utf8)
    guard (try? data.write(to: url, options: .withoutOverwriting)) != nil else { return nil }
    return id
  }
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    info.fileSize == 37 + manifest.utf8.count,
    let text = try? String(contentsOf: url, encoding: .utf8),
    let id = UUID(uuidString: String(text.prefix(36))),
    text == id.uuidString + "\n" + manifest
  else { return nil }
  return id
}

// Collection receipt digests are controller-owned evidence operations, not
// host-tool output. Streaming every artifact through the same SHA-256
// implementation as the rest of the harness keeps very large captures bounded
// in memory and removes any dependence on PATH, a platform-specific digest
// executable or the exact option dialect of that executable. The emitted rows
// retain the established `hex *path` receipt format byte for byte.
func captureHashes(
  _ root: String, _ ref: Reference, _ plan: [Sample], collection: UUID
) -> Data? {
  let dir = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial)
  let samplePaths = plan.flatMap { [$0.stem + ".tsv", $0.stem + ".log"] }
  let referencePaths = ref.target == .physical ? referenceEvidenceRelativePaths() : []
  let executionPaths = ref.target == .qemuSuite ? QemuExecutionEvidenceFormat.relativePaths : []
  let paths = referencePaths + executionPaths + samplePaths
  for path in paths {
    let url = dir.appendingPathComponent(path)
    let exists =
      path.hasPrefix("reference/") && path != "reference/evidence.tsv"
      ? referenceArtifactExists(url)
      : captureExists(url, allowEmpty: path == "qemu/process.log")
    guard exists else { return nil }
  }
  // The execution record is semantic evidence, not merely four hashed files.
  // Validate its inventory binding, machine width and embedded digests before
  // the controller seals the collection receipt.
  if ref.target == .qemuSuite {
    guard qemuExecutionEvidence(
      root: root, ref: ref, collection: collection, validateTranscript: false) != nil
    else { return nil }
  }
  var data = Data()
  data.reserveCapacity(paths.count * 128)
  for path in paths {
    guard let digest = QemuExecutionEvidenceFormat.sha256Hex(
      contentsOf: dir.appendingPathComponent(path))
    else { return nil }
    data.append(contentsOf: digest.utf8)
    data.append(0x20)  // space
    data.append(0x2a)  // asterisk: the binary-file marker of the receipt format
    data.append(contentsOf: path.utf8)
    data.append(0x0a)
  }
  return data
}
