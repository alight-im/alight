import Foundation
import TarwinSecurity

/// Machine-readable execution provenance for one conformance-owned QEMU-suite
/// machine. The result frames answer what the guest reported; this artifact
/// binds the machine description, image digest, exact input digests, raw
/// transcript, QEMU process log, machine width and clean emulator exit into
/// the same sealed archive. It is provenance evidence for review, not proof
/// beyond the already trusted adapter that QEMU behaved in a particular way.
public struct QemuExecutionEvidenceRecord: Equatable, Sendable {
  public let machineProcessors: UInt64
  public let startedProcessors: UInt64
  public let memoryMiB: UInt64
  public let accelerator: String
  public let nested: Bool
  public let confidential: Bool
  public let backend: String?
  public let imageSHA256: String
  public let machineDescriptionSHA256: String
  public let planSHA256: String
  public let definitionsSHA256: String
  public let transcriptSHA256: String
  public let processLogSHA256: String

  public init(
    machineProcessors: UInt64, startedProcessors: UInt64, memoryMiB: UInt64,
    accelerator: String, nested: Bool, confidential: Bool, backend: String?,
    imageSHA256: String, machineDescriptionSHA256: String, planSHA256: String,
    definitionsSHA256: String, transcriptSHA256: String, processLogSHA256: String
  ) {
    self.machineProcessors = machineProcessors
    self.startedProcessors = startedProcessors
    self.memoryMiB = memoryMiB
    self.accelerator = accelerator
    self.nested = nested
    self.confidential = confidential
    self.backend = backend
    self.imageSHA256 = imageSHA256
    self.machineDescriptionSHA256 = machineDescriptionSHA256
    self.planSHA256 = planSHA256
    self.definitionsSHA256 = definitionsSHA256
    self.transcriptSHA256 = transcriptSHA256
    self.processLogSHA256 = processLogSHA256
  }
}

public enum QemuExecutionEvidenceFormat {
  /// Maximum serial transcript accepted by both the executing adapter and
  /// archive evaluator. The two sides share this value so an artifact near
  /// the boundary cannot pass one and fail the other.
  public static let maximumTranscriptBytes = 64 * 1024 * 1024
  public static let maximumCaseCaptureBytes = 4 * 1024 * 1024
  public static let maximumCaseCount = 4_096
  public static let maximumFirmwarePreambleBytes = 64 * 1024
  public static let transcriptHeader = "tarwin-qemu-suite\tv2\t26.11.1"

  /// Paths below one reference serial directory sealed into the collection
  /// receipt beside every result and raw case capture.
  public static let relativePaths = [
    "qemu/execution.tsv", "qemu/machine.tsv", "qemu/serial.log", "qemu/process.log",
  ]

  private static func validHash(_ text: String) -> Bool {
    text.utf8.count == 64
      && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static func canonicalDecimal(_ value: UInt64) -> Bool {
    value > 0 && value <= 4_096
  }

  /// Parses only the canonical unsigned decimal spelling emitted by
  /// `artifactText`. `UInt64.init` accepts leading zeroes, while the archive
  /// contract intentionally has one byte representation for each population
  /// so two differently formatted artifacts cannot carry the same meaning.
  private static func canonicalDecimalValue(_ text: String) -> UInt64? {
    guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
      text == "0" || !text.hasPrefix("0")
    else { return nil }
    return UInt64(text)
  }

  /// Canonical artifact text. Row order is part of the archive contract so
  /// two executions cannot differ only by an unreviewable permutation.
  public static func artifactText(
    collection: UUID, arch: String, serial: String, build: String,
    record: QemuExecutionEvidenceRecord
  ) -> String {
    [
      "tarwin-qemu-execution\tv1\t26.11.1",
      "collection\t" + collection.uuidString,
      "arch\t" + arch,
      "serial\t" + serial,
      "build\t" + build,
      "machine-processors\t" + String(record.machineProcessors),
      "started-processors\t" + String(record.startedProcessors),
      "memory-mib\t" + String(record.memoryMiB),
      "accelerator\t" + record.accelerator,
      "nested\t" + (record.nested ? "yes" : "no"),
      "confidential\t" + (record.confidential ? "yes" : "no"),
      "backend\t" + (record.backend ?? "-"),
      "image-sha256\t" + record.imageSHA256,
      "machine-description-sha256\t" + record.machineDescriptionSHA256,
      "plan-sha256\t" + record.planSHA256,
      "definitions-sha256\t" + record.definitionsSHA256,
      "transcript-sha256\t" + record.transcriptSHA256,
      "process-log-sha256\t" + record.processLogSHA256,
      "qemu-exit\t0",
      "end\ttarwin-qemu-execution",
    ].joined(separator: "\n") + "\n"
  }

  /// Parses the canonical artifact for one inventory row. The artifact is
  /// malformed unless its machine width is positive, within the §32 CPU
  /// maximum and exactly the started population; a partial SMP boot cannot be
  /// execution evidence for the full-machine concurrency cases.
  public static func parse(
    _ text: String, collection: UUID, arch: String, serial: String, build: String,
    nested: Bool, confidential: Bool, backend: String?
  ) -> QemuExecutionEvidenceRecord? {
    guard text.hasSuffix("\n"), !text.contains("\r") else { return nil }
    var lines = text.components(separatedBy: "\n")
    guard lines.last == "" else { return nil }
    lines.removeLast()
    guard lines.count == 20,
      lines[0] == "tarwin-qemu-execution\tv1\t26.11.1",
      lines[1] == "collection\t" + collection.uuidString,
      lines[2] == "arch\t" + arch,
      lines[3] == "serial\t" + serial,
      lines[4] == "build\t" + build,
      lines.last == "end\ttarwin-qemu-execution"
    else { return nil }
    var values: [String: String] = [:]
    let order = [
      "machine-processors", "started-processors", "memory-mib", "accelerator",
      "nested", "confidential", "backend", "image-sha256",
      "machine-description-sha256", "plan-sha256", "definitions-sha256",
      "transcript-sha256", "process-log-sha256", "qemu-exit",
    ]
    for (line, expected) in zip(lines.dropFirst(5).dropLast(), order) {
      let fields = line.components(separatedBy: "\t")
      guard fields.count == 2, fields[0] == expected, values[fields[0]] == nil else { return nil }
      values[fields[0]] = fields[1]
    }
    guard let machineProcessors = values["machine-processors"].flatMap(canonicalDecimalValue),
      let startedProcessors = values["started-processors"].flatMap(canonicalDecimalValue),
      let memoryMiB = values["memory-mib"].flatMap(canonicalDecimalValue),
      canonicalDecimal(machineProcessors), machineProcessors == startedProcessors,
      memoryMiB >= 64 && memoryMiB <= 65_536,
      values["accelerator"] == "tcg" || values["accelerator"] == "kvm",
      values["nested"] == (nested ? "yes" : "no"),
      values["confidential"] == (confidential ? "yes" : "no"),
      values["backend"] == (backend ?? "-"),
      values["qemu-exit"] == "0"
    else { return nil }
    let hashNames = [
      "image-sha256", "machine-description-sha256", "plan-sha256",
      "definitions-sha256", "transcript-sha256", "process-log-sha256",
    ]
    guard hashNames.allSatisfy({ values[$0].map(validHash) == true }) else { return nil }
    return QemuExecutionEvidenceRecord(
      machineProcessors: machineProcessors, startedProcessors: startedProcessors,
      memoryMiB: memoryMiB, accelerator: values["accelerator"] ?? "",
      nested: nested, confidential: confidential, backend: backend,
      imageSHA256: values["image-sha256"] ?? "",
      machineDescriptionSHA256: values["machine-description-sha256"] ?? "",
      planSHA256: values["plan-sha256"] ?? "",
      definitionsSHA256: values["definitions-sha256"] ?? "",
      transcriptSHA256: values["transcript-sha256"] ?? "",
      processLogSHA256: values["process-log-sha256"] ?? "")
  }

  private static func lowerHex(_ digest: [UInt8]) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var output = ""
    output.reserveCapacity(64)
    for byte in digest {
      output.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
      output.append(Character(UnicodeScalar(digits[Int(byte & 15)])))
    }
    return output
  }

  public static func sha256Hex(_ data: Data) -> String {
    var digest = [UInt8](repeating: 0, count: 32)
    data.withUnsafeBytes { input in
      digest.withUnsafeMutableBytes { output in
        TarwinSecurity.sha256(input, into: output)
      }
    }
    return lowerHex(digest)
  }

  /// Streaming SHA-256 for an execution artifact. Streaming keeps raw serial
  /// logs bounded in memory even when the transcript reaches its archival cap.
  public static func sha256Hex(contentsOf url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    var state = SHA256()
    while true {
      do {
        guard let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
        chunk.withUnsafeBytes { state.update($0) }
      } catch { return nil }
    }
    var digest = [UInt8](repeating: 0, count: 32)
    digest.withUnsafeMutableBytes { state.finalize(into: $0) }
    return lowerHex(digest)
  }
}
