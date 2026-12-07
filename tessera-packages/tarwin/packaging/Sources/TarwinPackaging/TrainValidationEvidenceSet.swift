import Foundation
import TarwinUpdate

// Train validation evidence sets (TVE1): one self-contained canonical audit
// artifact carrying every TVV record a release pipeline chose to retain.
// Individual TVV records answer one validation operation. Release automation
// normally runs several such operations before publication - package,
// layout, transports, recovery images, mirror layout and post-upload gates -
// and without a set artifact those answers remain a directory convention:
// a missing file, a stale extra file or a substitution between two valid
// records is invisible to anyone given only the directory. TVE1 embeds the
// exact canonical TVV bytes in one digest-trailered artifact, so the audit
// boundary is itself one reproducible object rather than a mutable collection
// of filenames.
//
// | Offset | Field |
// | --- | --- |
// | 0 | magic `54 56 45 31` ("TVE1"), `u32` format version 1 |
// | 8 | `u64` evidence entry count (1...4096) |
// | 16 | entry records in canonical order |
// | end - 32 | SHA-256 of every preceding byte |
//
// Each entry is a `u64` byte count followed by one complete canonical TVV
// record. Entries are ordered strictly by those canonical record bytes. The
// ordering is deliberately independent of host paths, input order and the
// time at which release automation ran the validations. An exact duplicate
// is malformed rather than deduplicated: a repeated record usually means the
// operator supplied the same validation twice while omitting another gate.
// The fixed 4096-entry bound is far beyond the finite operation count of one
// release pipeline and keeps decoding memory proportional to the artifact's
// small contract rather than to hostile input.
//
// TVE1 is audit and reproduction evidence only. It is not installation
// trust, not a signature and not a substitute for rerunning validation with
// `evidencecheck`; it binds the complete retained validation population so
// release automation and auditors can prove exactly which successful gates
// were retained.

/// The only canonical TVE1 format version.
public let trainValidationEvidenceSetFormatVersion: UInt64 = 1
/// Bytes in the fixed magic/version/count header.
public let trainValidationEvidenceSetHeaderBytes = 16
/// Bytes in the length field preceding each embedded TVV record.
public let trainValidationEvidenceSetEntryHeaderBytes = 8
/// Bytes in the trailing whole-artifact SHA-256.
public let trainValidationEvidenceSetTrailerBytes = 32
/// Maximum number of validation records one canonical set may carry.
public let trainValidationEvidenceSetMaximumEntries = 4096
/// Largest canonical embedded TVV record currently defined.
public let trainValidationEvidenceSetMaximumEvidenceBytes = trainValidationEvidenceV2Bytes
/// Maximum possible byte size of one canonical TVE1 artifact.
public let trainValidationEvidenceSetMaximumBytes = trainValidationEvidenceSetHeaderBytes
  + trainValidationEvidenceSetMaximumEntries
    * (trainValidationEvidenceSetEntryHeaderBytes + trainValidationEvidenceSetMaximumEvidenceBytes)
  + trainValidationEvidenceSetTrailerBytes
/// The conventional object name release automation uses for the canonical
/// evidence-set artifact.
public let trainValidationEvidenceSetObjectName = "validation.tve"

/// The first way evidence-set emission or validation fails its contract.
public enum TrainValidationEvidenceSetError: Error, Equatable, CustomStringConvertible {
  /// The byte record is truncated, oversized, wrongly ordered or otherwise
  /// not the canonical TVE1 spelling.
  case malformedEvidenceSet(String)
  /// The trailing SHA-256 does not reproduce from the preceding bytes.
  case evidenceSetDigestMismatch
  /// One embedded TVV record is malformed or non-canonical.
  case invalidEvidence(String)
  /// The same canonical TVV record appears more than once.
  case duplicateEvidence
  /// A retained set does not reproduce exactly from the evidence population
  /// being checked.
  case evidenceSetMismatch(String)
  /// An input artifact cannot be read.
  case unreadable(String)
  /// An output artifact cannot be written.
  case unwritable(String)
  /// The output path already exists; evidence output never replaces audit
  /// artifacts.
  case outputConflict(String)

  public var description: String {
    switch self {
    case .malformedEvidenceSet(let detail): return "malformed validation evidence set: \(detail)"
    case .evidenceSetDigestMismatch: return "validation evidence set digest mismatch"
    case .invalidEvidence(let detail): return "validation evidence set member is invalid: \(detail)"
    case .duplicateEvidence: return "validation evidence set contains a duplicate record"
    case .evidenceSetMismatch(let detail):
      return "validation evidence set does not reproduce: \(detail)"
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "validation evidence set output exists: \(path)"
    }
  }
}

/// A canonical population of validation evidence records. `evidence` is in
/// canonical embedded-record byte order, not input order.
public struct TrainValidationEvidenceSet: Equatable {
  public var evidence: [TrainValidationEvidence]

  public init(evidence: [TrainValidationEvidence]) {
    self.evidence = evidence
  }
}

private func evidenceSetWriteWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
}

private func evidenceSetReadWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func evidenceSetSHA256(_ bytes: ArraySlice<UInt8>) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func orderedEvidenceRecords(
  _ evidence: [TrainValidationEvidence]
) throws -> [(evidence: TrainValidationEvidence, encoded: [UInt8])] {
  guard !evidence.isEmpty, evidence.count <= trainValidationEvidenceSetMaximumEntries else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("entry count")
  }
  let records = evidence.map { (evidence: $0, encoded: encodeTrainValidationEvidence($0)) }
    .sorted { $0.encoded.lexicographicallyPrecedes($1.encoded) }
  for (index, record) in records.enumerated() {
    guard canonicalTrainValidationEvidence(record.evidence, encoded: record.encoded)
    else { throw TrainValidationEvidenceSetError.invalidEvidence("member \(index) is non-canonical") }
  }
  for index in 1..<records.count where records[index].encoded == records[index - 1].encoded {
    throw TrainValidationEvidenceSetError.duplicateEvidence
  }
  return records
}

/// Canonicalise one population of decoded validation evidence records. Input
/// order and host filenames do not enter the result. An empty or oversized
/// population, an exact duplicate record or a member whose operation and
/// single-train/train-population format shape cannot itself round-trip as
/// canonical TVV is refused before an artifact is made. The round-trip check
/// matters because TVV has a public value constructor: TVE1 must never become
/// a container that emits bytes its own decoder will later reject.
public func makeTrainValidationEvidenceSet(
  evidence: [TrainValidationEvidence]
) throws -> TrainValidationEvidenceSet {
  TrainValidationEvidenceSet(
    evidence: try orderedEvidenceRecords(evidence).map(\.evidence))
}

/// The canonical byte encoding of one evidence-set artifact. Every member is
/// embedded as its complete canonical TVV record; the artifact is therefore
/// self-contained and does not depend on the filenames or directory layout
/// release automation happened to use.
public func encodeTrainValidationEvidenceSet(_ set: TrainValidationEvidenceSet) -> [UInt8] {
  guard let records = try? orderedEvidenceRecords(set.evidence) else {
    // A set decoded or constructed through the public constructor is already
    // canonical. A manually constructed invalid value is encoded as the empty
    // population so the failure remains total at decode or checking time
    // rather than becoming a partial artifact spelling.
    return []
  }
  let byteCount = trainValidationEvidenceSetHeaderBytes
    + records.reduce(0) { $0 + trainValidationEvidenceSetEntryHeaderBytes + $1.encoded.count }
    + trainValidationEvidenceSetTrailerBytes
  var bytes = [UInt8](repeating: 0, count: byteCount)
  bytes[0] = 0x54
  bytes[1] = 0x56
  bytes[2] = 0x45
  bytes[3] = 0x31
  evidenceSetWriteWord(&bytes, at: 4, value: trainValidationEvidenceSetFormatVersion, count: 4)
  evidenceSetWriteWord(&bytes, at: 8, value: UInt64(records.count), count: 8)
  var offset = trainValidationEvidenceSetHeaderBytes
  for record in records {
    evidenceSetWriteWord(
      &bytes, at: offset, value: UInt64(record.encoded.count),
      count: trainValidationEvidenceSetEntryHeaderBytes)
    offset += trainValidationEvidenceSetEntryHeaderBytes
    bytes.replaceSubrange(offset..<(offset + record.encoded.count), with: record.encoded)
    offset += record.encoded.count
  }
  let digest = evidenceSetSHA256(bytes[0..<offset])
  for index in 0..<32 { bytes[offset + index] = digest.byte(index) }
  return bytes
}

/// Decode one self-contained validation evidence set. The artifact must use
/// exactly the canonical TVE1 spelling: bounded count and size, strict
/// embedded-record ordering, no duplicate evidence, every embedded TVV record
/// itself canonical, no trailing bytes and a reproducing trailer digest.
public func decodeTrainValidationEvidenceSet(_ bytes: [UInt8]) throws -> TrainValidationEvidenceSet {
  guard bytes.count >= trainValidationEvidenceSetHeaderBytes + trainValidationEvidenceSetTrailerBytes,
    bytes.count <= trainValidationEvidenceSetMaximumBytes
  else { throw TrainValidationEvidenceSetError.malformedEvidenceSet("size") }
  guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x45, bytes[3] == 0x31 else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("magic")
  }
  let version = bytes.withUnsafeBytes { evidenceSetReadWord($0, at: 4, count: 4) }
  guard version == trainValidationEvidenceSetFormatVersion else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("format version")
  }
  let covered = bytes.count - trainValidationEvidenceSetTrailerBytes
  let stored = bytes.withUnsafeBytes { Digest256($0, at: covered) }
  guard evidenceSetSHA256(bytes[0..<covered]) == stored else {
    throw TrainValidationEvidenceSetError.evidenceSetDigestMismatch
  }

  let entryCount = bytes.withUnsafeBytes { evidenceSetReadWord($0, at: 8, count: 8) }
  guard entryCount > 0, entryCount <= UInt64(trainValidationEvidenceSetMaximumEntries) else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("entry count")
  }
  var offset = trainValidationEvidenceSetHeaderBytes
  var encodedRecords: [[UInt8]] = []
  encodedRecords.reserveCapacity(Int(entryCount))
  var decodedRecords: [TrainValidationEvidence] = []
  decodedRecords.reserveCapacity(Int(entryCount))
  for index in 0..<Int(entryCount) {
    guard offset + trainValidationEvidenceSetEntryHeaderBytes <= covered else {
      throw TrainValidationEvidenceSetError.malformedEvidenceSet("truncated entry header")
    }
    let evidenceBytes = bytes.withUnsafeBytes {
      evidenceSetReadWord($0, at: offset, count: trainValidationEvidenceSetEntryHeaderBytes)
    }
    offset += trainValidationEvidenceSetEntryHeaderBytes
    guard evidenceBytes == UInt64(trainValidationEvidenceBytes)
      || evidenceBytes == UInt64(trainValidationEvidenceV2Bytes)
    else {
      throw TrainValidationEvidenceSetError.malformedEvidenceSet("entry byte count")
    }
    guard evidenceBytes <= UInt64(covered - offset) else {
      throw TrainValidationEvidenceSetError.malformedEvidenceSet("truncated entry")
    }
    let count = Int(evidenceBytes)
    let encoded = Array(bytes[offset..<(offset + count)])
    offset += count
    let decoded: TrainValidationEvidence
    do {
      decoded = try decodeTrainValidationEvidence(encoded)
      guard encodeTrainValidationEvidence(decoded) == encoded else {
        throw TrainValidationEvidenceSetError.invalidEvidence("member \(index) is non-canonical")
      }
    } catch let error as TrainValidationEvidenceSetError {
      throw error
    } catch let error as TrainValidationEvidenceError {
      throw TrainValidationEvidenceSetError.invalidEvidence("member \(index): \(error.description)")
    } catch {
      throw TrainValidationEvidenceSetError.invalidEvidence("member \(index)")
    }
    if let previous = encodedRecords.last {
      if previous == encoded { throw TrainValidationEvidenceSetError.duplicateEvidence }
      guard previous.lexicographicallyPrecedes(encoded) else {
        throw TrainValidationEvidenceSetError.malformedEvidenceSet("canonical order")
      }
    }
    encodedRecords.append(encoded)
    decodedRecords.append(decoded)
  }
  guard offset == covered else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("trailing entry bytes")
  }
  return TrainValidationEvidenceSet(evidence: decodedRecords)
}

/// Write one evidence-set artifact through the package's durability-ordered
/// atomic output boundary. The output must not already exist.
public func emitTrainValidationEvidenceSet(
  _ set: TrainValidationEvidenceSet, output: String
) throws {
  let encoded = encodeTrainValidationEvidenceSet(set)
  guard !encoded.isEmpty else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("entry count")
  }
  var file: AtomicFileOutput
  do { file = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw TrainValidationEvidenceSetError.outputConflict(output) }
  catch { throw TrainValidationEvidenceSetError.unwritable(output) }
  do {
    try file.handle.write(contentsOf: Data(encoded))
    try file.finish()
  } catch {
    file.abandon()
    if let error = error as? TrainValidationEvidenceSetError { throw error }
    throw TrainValidationEvidenceSetError.unwritable(output)
  }
}

/// Read and decode one evidence-set artifact. Input is bounded before
/// allocation to the format's fixed maximum plus one byte, so a foreign large
/// file cannot become a memory-sized input merely because it carries a TVE1
/// prefix.
public func verifyTrainValidationEvidenceSet(path: String) throws -> TrainValidationEvidenceSet {
  let url = URL(fileURLWithPath: path)
  guard let handle = try? FileHandle(forReadingFrom: url) else {
    throw TrainValidationEvidenceSetError.unreadable(path)
  }
  defer { try? handle.close() }
  let data: Data
  do {
    data = try handle.read(upToCount: trainValidationEvidenceSetMaximumBytes + 1) ?? Data()
  } catch {
    throw TrainValidationEvidenceSetError.unreadable(path)
  }
  guard data.count <= trainValidationEvidenceSetMaximumBytes else {
    throw TrainValidationEvidenceSetError.malformedEvidenceSet("size")
  }
  return try decodeTrainValidationEvidenceSet([UInt8](data))
}

/// Require a retained evidence set to decode and reproduce exactly the
/// canonical set of the supplied evidence population. This is a structural
/// audit check: it proves which validation records were retained together,
/// while `evidencecheck` remains responsible for rerunning the validations
/// those records describe.
@discardableResult
public func checkTrainValidationEvidenceSet(
  path: String, evidence: [TrainValidationEvidence]
) throws -> TrainValidationEvidenceSet {
  let actual = try verifyTrainValidationEvidenceSet(path: path)
  let expected = try makeTrainValidationEvidenceSet(evidence: evidence)
  guard actual == expected else {
    throw TrainValidationEvidenceSetError.evidenceSetMismatch(path)
  }
  return actual
}
