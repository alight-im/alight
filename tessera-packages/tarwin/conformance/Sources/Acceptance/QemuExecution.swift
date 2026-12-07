import Foundation
import QemuExecutionEvidence

private func immutableBoundedFile(_ url: URL, minimum: Int, maximum: Int) -> Data? {
  guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
    let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .linkCountKey]),
    info.isRegularFile == true, info.linkCount == 1,
    let size = info.fileSize, size >= minimum, size <= maximum,
    let data = try? Data(contentsOf: url)
  else { return nil }
  return data
}

private func validMachineDescriptionCopy(_ data: Data, ref: Reference) -> Bool {
  guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n"), !text.contains("\r")
  else { return false }
  var lines = text.components(separatedBy: "\n")
  guard lines.last == "" else { return false }
  lines.removeLast()
  guard lines.first == "tarwin-qemu-machine\tv1", lines.last == "end\ttarwin-qemu-machine",
    lines.count == (ref.backend == nil ? 4 : 5)
  else { return false }
  var values: [String: String] = [:]
  for line in lines.dropFirst().dropLast() {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, values[fields[0]] == nil else { return false }
    values[fields[0]] = fields[1]
  }
  return values.count == (ref.backend == nil ? 2 : 3)
    && values["nested"] == (ref.nested ? "yes" : "no")
    && values["confidential"] == (ref.confidential ? "yes" : "no")
    && (ref.backend == nil ? values["backend"] == nil : values["backend"] == ref.backend)
}

private func transcriptDecimal(_ text: String) -> Int? {
  guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
  var value = 0
  for byte in text.utf8 {
    let digit = Int(byte - 48)
    let multiplied = value.multipliedReportingOverflow(by: 10)
    guard !multiplied.overflow else { return nil }
    let added = multiplied.partialValue.addingReportingOverflow(digit)
    guard !added.overflow else { return nil }
    value = added.partialValue
  }
  return value
}

/// Independently reparses the archived length-framed transcript and binds
/// every frame to the result row and raw capture the scorer is about to read.
/// This keeps the execution artifact from becoming trusted adapter prose: its
/// transcript digest names bytes whose machine population, input digests,
/// completion and case order must themselves satisfy the controller contract.
private func validQemuSuiteTranscriptEvidence(
  _ data: Data, root: String, ref: Reference, collection: UUID,
  record: QemuExecutionEvidenceRecord
) -> Bool {
  guard !data.isEmpty, data.count <= QemuExecutionEvidenceFormat.maximumTranscriptBytes
  else { return false }
  var position = data.startIndex
  func lineBytes() -> Data? {
    guard position < data.endIndex, let newline = data[position...].firstIndex(of: 0x0a)
    else { return nil }
    let bytes = data[position..<newline]
    position = data.index(after: newline)
    return Data(bytes)
  }
  func line() -> String? {
    lineBytes().flatMap { String(data: $0, encoding: .utf8) }
  }

  var foundHeader = false
  var preamble = 0
  while let candidate = lineBytes() {
    if candidate.elementsEqual(QemuExecutionEvidenceFormat.transcriptHeader.utf8) {
      foundHeader = true
      break
    }
    guard ref.arch == "rv64" else { return false }
    preamble += candidate.count + 1
    guard preamble <= QemuExecutionEvidenceFormat.maximumFirmwarePreambleBytes else { return false }
  }
  func single(_ line: String?, _ name: String) -> String? {
    guard let line else { return nil }
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, fields[0] == name else { return nil }
    return fields[1]
  }
  guard foundHeader,
    single(line(), "collection") == collection.uuidString,
    single(line(), "arch") == ref.arch,
    single(line(), "build") == ref.tarwin,
    single(line(), "plan-sha256") == record.planSHA256,
    single(line(), "definitions-sha256") == record.definitionsSHA256,
    single(line(), "machine-processors").flatMap(transcriptDecimal) == Int(record.machineProcessors),
    single(line(), "started-processors").flatMap(transcriptDecimal) == Int(record.startedProcessors),
    line() == "begin\ttarwin-qemu-suite"
  else { return false }

  let keys = samples(ref).map(\.key)
  guard keys.count <= QemuExecutionEvidenceFormat.maximumCaseCount else { return false }
  let serialDirectory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial)
  for key in keys {
    guard let control = line() else { return false }
    let fields = control.components(separatedBy: "\t")
    guard fields.count == 4, fields[0] == "case-begin", fields[1] == key,
      fields[2] == "pass" || fields[2] == "fail",
      let byteCount = transcriptDecimal(fields[3]), byteCount > 0,
      byteCount <= QemuExecutionEvidenceFormat.maximumCaseCaptureBytes,
      data.distance(from: position, to: data.endIndex) >= byteCount + 1
    else { return false }
    let captureEnd = data.index(position, offsetBy: byteCount)
    let capture = Data(data[position..<captureEnd])
    position = captureEnd
    guard data[position] == 0x0a else { return false }
    position = data.index(after: position)
    guard line() == "case-end\t" + key else { return false }

    let stem = serialDirectory.appendingPathComponent(key).appendingPathComponent("tarwin-1")
    guard evidence(root, ref, key, "tarwin", 1) == fields[2],
      immutableBoundedFile(
        stem.appendingPathExtension("log"), minimum: 1,
        maximum: QemuExecutionEvidenceFormat.maximumCaseCaptureBytes) == capture
    else { return false }
  }
  return line() == "end\ttarwin-qemu-suite\tcomplete" && position == data.endIndex
}

/// Validates and returns the QEMU execution provenance for one enrolled
/// machine. The record is strict rather than self-describing: its identity
/// rows must equal the inventory row and collection, its machine width must
/// be exactly the guest-started width, and every archived byte it names is
/// rehashed here. The canonical plan and definitions are regenerated from the
/// conformance catalog, so replacing the controller's input files after the
/// run cannot make a stale execution record match a different plan.
func qemuExecutionEvidence(
  root: String, ref: Reference, collection: UUID, validateTranscript: Bool = true
) -> QemuExecutionEvidenceRecord? {
  guard ref.target == .qemuSuite else { return nil }
  let directory = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
    .appendingPathComponent(ref.serial).appendingPathComponent("qemu")
  guard let executionData = immutableBoundedFile(
    directory.appendingPathComponent("execution.tsv"), minimum: 1, maximum: 8192),
    let executionText = String(data: executionData, encoding: .utf8),
    let record = QemuExecutionEvidenceFormat.parse(
      executionText, collection: collection, arch: ref.arch, serial: ref.serial,
      build: ref.tarwin, nested: ref.nested, confidential: ref.confidential,
      backend: ref.backend),
    let machineData = immutableBoundedFile(
      directory.appendingPathComponent("machine.tsv"), minimum: 1, maximum: 4096),
    let serialData = immutableBoundedFile(
      directory.appendingPathComponent("serial.log"), minimum: 1,
      maximum: QemuExecutionEvidenceFormat.maximumTranscriptBytes),
    let processData = immutableBoundedFile(
      directory.appendingPathComponent("process.log"), minimum: 0, maximum: 16 << 20)
  else { return nil }
  let canonicalPlan = samples(ref).map(\.row).joined()
  let canonicalDefinitions = requiredDefinitions(ref, run: collection)
  guard validMachineDescriptionCopy(machineData, ref: ref),
    QemuExecutionEvidenceFormat.sha256Hex(machineData) == record.machineDescriptionSHA256,
    QemuExecutionEvidenceFormat.sha256Hex(serialData) == record.transcriptSHA256,
    QemuExecutionEvidenceFormat.sha256Hex(processData) == record.processLogSHA256,
    QemuExecutionEvidenceFormat.sha256Hex(Data(canonicalPlan.utf8)) == record.planSHA256,
    QemuExecutionEvidenceFormat.sha256Hex(Data(canonicalDefinitions.utf8))
      == record.definitionsSHA256
  else { return nil }
  // Receipt recomputation already establishes byte immutability. The deeper
  // length-framed transcript/capture consistency pass runs once at archive
  // admission rather than again for every receipt or limit cross-check.
  if validateTranscript,
    !validQemuSuiteTranscriptEvidence(
      serialData, root: root, ref: ref, collection: collection, record: record)
  { return nil }
  return record
}
