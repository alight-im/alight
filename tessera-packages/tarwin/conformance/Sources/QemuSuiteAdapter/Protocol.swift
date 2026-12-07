import Foundation
import QemuExecutionEvidence
import TarwinSecurity

// The emulator protocol is deliberately length-framed. A case capture is the
// exact byte string the on-target conformance composition emitted; the adapter
// must not reformat it into a stricter health header or invent missing rows.
let qemuSuiteProtocolHeader = QemuExecutionEvidenceFormat.transcriptHeader
let qemuSuiteMaximumTranscriptBytes = QemuExecutionEvidenceFormat.maximumTranscriptBytes
let qemuSuiteMaximumCaseCaptureBytes = QemuExecutionEvidenceFormat.maximumCaseCaptureBytes
let qemuSuiteMaximumCaseCount = QemuExecutionEvidenceFormat.maximumCaseCount
let qemuSuiteMaximumFirmwarePreambleBytes = QemuExecutionEvidenceFormat.maximumFirmwarePreambleBytes

func qemuSuiteSafeToken(_ value: String, maximum: Int = 128) -> Bool {
  !value.isEmpty && value.utf8.count <= maximum && value != "." && value != ".."
    && value.utf8.allSatisfy {
      (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        || [45, 46, 95].contains($0)
    }
}

func qemuSuiteDecimal(_ text: String) -> Int? {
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

private func lowerHex(_ bytes: some Sequence<UInt8>) -> String {
  let digits = Array("0123456789abcdef".utf8)
  var output = String()
  output.reserveCapacity(64)
  for byte in bytes {
    output.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
    output.append(Character(UnicodeScalar(digits[Int(byte & 15)])))
  }
  return output
}

func sha256Hex(_ data: Data) -> String {
  var digest = [UInt8](repeating: 0, count: 32)
  data.withUnsafeBytes { input in
    digest.withUnsafeMutableBytes { output in
      TarwinSecurity.sha256(input, into: output)
    }
  }
  return lowerHex(digest)
}

func sha256Hex(contentsOf url: URL) -> String? {
  guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
  defer { try? handle.close() }
  var state = SHA256()
  while true {
    do {
      // Foundation on Linux returns nil at end of file rather than an empty
      // Data value. Treat nil as EOF here; a thrown read error remains fatal.
      guard let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
      chunk.withUnsafeBytes { state.update($0) }
    } catch { return nil }
  }
  var digest = [UInt8](repeating: 0, count: 32)
  digest.withUnsafeMutableBytes { state.finalize(into: $0) }
  return lowerHex(digest)
}

// The QEMU-suite adapter is a qemu-suite adapter, not a physical laboratory
// executor: every planned row is one Tarwin trial. Rejecting every other shape
// here prevents a miswired controller invocation from producing evidence under
// the wrong target or system.
func parseQemuSuitePlan(_ text: String) -> [String]? {
  var keys: [String] = []
  var seen = Set<String>()
  var lines = text.components(separatedBy: "\n")
  if lines.last == "" { lines.removeLast() }
  guard !lines.isEmpty else { return nil }
  for line in lines {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 3, fields[1] == "tarwin", fields[2] == "1",
      qemuSuiteSafeToken(fields[0]), seen.insert(fields[0]).inserted
    else { return nil }
    keys.append(fields[0])
  }
  return keys
}

func qemuSuiteDefinitionsCollection(_ text: String) -> UUID? {
  guard let first = text.components(separatedBy: "\n").first else { return nil }
  let fields = first.components(separatedBy: "\t")
  guard fields.count == 4,
    fields[0] == "tarwin-conformance-definitions", fields[1] == "v8", fields[2] == "26.11.1",
    let id = UUID(uuidString: fields[3]), fields[3] == id.uuidString
  else { return nil }
  return id
}

enum QemuSuiteCaseResult: String, Equatable, Sendable {
  case pass
  case fail
}

struct QemuSuiteCaseFrame: Equatable, Sendable {
  let key: String
  let result: QemuSuiteCaseResult
  let capture: Data
}

enum QemuSuiteCompletion: String, Equatable, Sendable {
  case complete
  case incomplete
}

struct QemuSuiteTranscript: Equatable, Sendable {
  let collection: UUID
  let arch: String
  let build: String
  let planSHA256: String
  let definitionsSHA256: String
  let machineProcessors: Int
  let startedProcessors: Int
  let cases: [QemuSuiteCaseFrame]
  let completion: QemuSuiteCompletion
}

private func validHash(_ value: String) -> Bool {
  value.utf8.count == 64
    && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

// Parses one complete serial transcript. Control lines are UTF-8 TSV; capture
// payloads are length-counted bytes followed by one framing LF. Bytes before
// the terminating end line or after it make the whole transcript malformed:
// partial serial noise must never be reinterpreted as conformance evidence.
func parseQemuSuiteTranscript(
  _ data: Data,
  maximumCaseCaptureBytes: Int = qemuSuiteMaximumCaseCaptureBytes,
  maximumCaseCount: Int = qemuSuiteMaximumCaseCount,
  firmwarePreamble: Bool = false
) -> QemuSuiteTranscript? {
  guard !data.isEmpty, data.count <= qemuSuiteMaximumTranscriptBytes else { return nil }
  var position = data.startIndex

  func lineBytes() -> Data? {
    guard position < data.endIndex,
      let newline = data[position...].firstIndex(of: 0x0a)
    else { return nil }
    let bytes = data[position..<newline]
    position = data.index(after: newline)
    return Data(bytes)
  }

  func line() -> String? {
    lineBytes().flatMap { String(data: $0, encoding: .utf8) }
  }

  // The transcript starts at the first byte of the serial log, except on a
  // machine whose firmware owns that port before the guest does: rv64's
  // supervisor firmware prints its banner there. Whole lines ahead of the
  // header are then that preamble, bounded so a guest cannot hide a
  // transcript behind arbitrary output. Nothing in it is evidence, and
  // everything from the header on is parsed exactly.
  var preamble = 0
  var foundHeader = false
  while let candidate = lineBytes() {
    if candidate.elementsEqual(qemuSuiteProtocolHeader.utf8) {
      foundHeader = true
      break
    }
    guard firmwarePreamble else { return nil }
    preamble += candidate.count + 1
    guard preamble <= qemuSuiteMaximumFirmwarePreambleBytes else { return nil }
  }
  guard foundHeader,
    let collectionLine = line(), let archLine = line(), let buildLine = line(),
    let planHashLine = line(), let definitionsHashLine = line(),
    let machineProcessorsLine = line(), let startedProcessorsLine = line()
  else { return nil }

  func single(_ line: String, _ name: String) -> String? {
    let fields = line.components(separatedBy: "\t")
    guard fields.count == 2, fields[0] == name else { return nil }
    return fields[1]
  }
  guard let collectionText = single(collectionLine, "collection"),
    let collection = UUID(uuidString: collectionText), collectionText == collection.uuidString,
    let arch = single(archLine, "arch"), ["aarch64", "x64", "rv64"].contains(arch),
    let build = single(buildLine, "build"), qemuSuiteSafeToken(build),
    let planHash = single(planHashLine, "plan-sha256"), validHash(planHash),
    let definitionsHash = single(definitionsHashLine, "definitions-sha256"), validHash(definitionsHash),
    let machineProcessors = single(machineProcessorsLine, "machine-processors")
      .flatMap(qemuSuiteDecimal),
    let startedProcessors = single(startedProcessorsLine, "started-processors")
      .flatMap(qemuSuiteDecimal),
    machineProcessors >= 1, machineProcessors <= 4_096,
    startedProcessors >= 1, startedProcessors <= machineProcessors,
    line() == "begin\ttarwin-qemu-suite"
  else { return nil }

  var frames: [QemuSuiteCaseFrame] = []
  var completion: QemuSuiteCompletion?
  while completion == nil {
    guard let control = line() else { return nil }
    if control == "end\ttarwin-qemu-suite\tcomplete" {
      completion = .complete
      break
    }
    if control == "end\ttarwin-qemu-suite\tincomplete" {
      completion = .incomplete
      break
    }
    let fields = control.components(separatedBy: "\t")
    guard fields.count == 4, fields[0] == "case-begin",
      qemuSuiteSafeToken(fields[1]), let result = QemuSuiteCaseResult(rawValue: fields[2]),
      let byteCount = qemuSuiteDecimal(fields[3]), byteCount > 0,
      byteCount <= maximumCaseCaptureBytes,
      frames.count < maximumCaseCount,
      data.distance(from: position, to: data.endIndex) >= byteCount + 1
    else { return nil }
    let captureEnd = data.index(position, offsetBy: byteCount)
    let capture = Data(data[position..<captureEnd])
    position = captureEnd
    guard data[position] == 0x0a else { return nil }
    position = data.index(after: position)
    guard let endLine = line(), endLine == "case-end\t" + fields[1] else { return nil }
    frames.append(QemuSuiteCaseFrame(key: fields[1], result: result, capture: capture))
  }
  guard let completion, position == data.endIndex else { return nil }
  return QemuSuiteTranscript(
    collection: collection, arch: arch, build: build, planSHA256: planHash,
    definitionsSHA256: definitionsHash, machineProcessors: machineProcessors,
    startedProcessors: startedProcessors, cases: frames, completion: completion)
}

// Binds the guest transcript to the controller's exact dynamic inputs and the
// plan order. An incomplete transcript may prove a prefix/subsequence of cases
// for diagnostics, but only a complete transcript contains every planned key.
func validatedQemuSuiteTranscript(
  _ transcript: QemuSuiteTranscript,
  arch: String,
  build: String,
  collection: UUID,
  planKeys: [String],
  planSHA256: String,
  definitionsSHA256: String,
  processors: Int
) -> Bool {
  guard transcript.collection == collection, transcript.arch == arch, transcript.build == build,
    transcript.planSHA256 == planSHA256, transcript.definitionsSHA256 == definitionsSHA256,
    transcript.machineProcessors == processors, transcript.startedProcessors == processors,
    !planKeys.isEmpty
  else { return false }
  var searchStart = 0
  for frame in transcript.cases {
    guard searchStart < planKeys.count,
      let found = planKeys[searchStart...].firstIndex(of: frame.key)
    else { return false }
    searchStart = found + 1
  }
  if transcript.completion == .complete {
    return transcript.cases.count == planKeys.count
  }
  return true
}
