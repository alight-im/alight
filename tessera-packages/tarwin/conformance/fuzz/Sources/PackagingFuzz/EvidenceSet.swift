import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

/// Malformed-input harness for the train validation evidence set (TVE1)
/// boundary (Tarwin sections 29, 33 and 36): the self-contained audit object
/// release automation retains to prove exactly which canonical TVV records it
/// chose together. A set is hostile evidence even when its trailer digest
/// reproduces, because a missing member, a repeated member, host-order
/// reinterpretation or a noncanonical embedded record would make the retained
/// population differ from the validation population it claims to bind.
///
/// Byte 0 picks the surface:
///
///   0  one raw TVE1 artifact decoded as it is
///   1  a bounded mutation of a valid generated artifact
///   2  construction of one evidence population under hostile input ordering
public enum PackagingEvidenceSetFuzz: FuzzTarget {
  public static let name = "packaging-evidence-set"
  public static let surface = "train-validation-evidence-set-decode-construction"
  public static let maximumInputBytes = 2048
  public static let failureVocabulary = [
    "malformed-evidence-set-accepted", "valid-evidence-set-refused",
    "evidence-set-roundtrip-differs", "evidence-set-error-kind-differs",
    "evidence-set-members-differ", "evidence-set-construction-differs",
    "evidence-set-construction-error-differs",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 3 {
    case 0:
      return fuzzEvaluateEvidenceSetDocument(bytes.rest(), outcomeName: "evidence-set-document")
    case 1:
      return fuzzEvaluateEvidenceSetMutation(&bytes)
    default:
      return fuzzEvaluateEvidenceSetConstruction(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    seeds.append([0] + fuzzBaseEvidenceSet())
    seeds.append([0] + fuzzEncodeEvidenceSet(records: [fuzzEvidenceSetV3Record()]))
    seeds.append([0])
    seeds.append([0] + Array(fuzzBaseEvidenceSet().dropLast()))
    seeds.append([0] + Array(repeating: UInt8(0), count: 96))
    for variant in 0..<UInt8(24) {
      for repair in [UInt8(0), UInt8(1)] {
        seeds.append([1, variant, repair, 5, 2])
      }
    }
    for variant in 0..<UInt8(8) {
      seeds.append([2, variant, 3, 1])
    }
    return seeds
  }
}

// MARK: - Fixture generation

func fuzzEvidenceSetV1Record() -> [UInt8] {
  fuzzEvidenceRecord(version: 1, operation: 1, populationCount: 0)
}

func fuzzEvidenceSetV2Record() -> [UInt8] {
  fuzzEvidenceRecord(version: 2, operation: 11, populationCount: 3)
}

func fuzzEvidenceSetV3Record() -> [UInt8] {
  fuzzEvidenceRecord(version: 3, operation: 2, populationCount: 700)
}

/// The canonical mixed-version evidence population. Version 1, 2 and 3 spell
/// their version word at the same offset, so these records are already in the
/// strict embedded-byte order TVE1 demands.
func fuzzEvidenceSetRecords() -> [[UInt8]] {
  [fuzzEvidenceSetV1Record(), fuzzEvidenceSetV2Record(), fuzzEvidenceSetV3Record()]
}

/// Encode a TVE1 artifact with the records in exactly the order passed. The
/// builder deliberately does not canonicalise that order: mutation variants
/// pass exchanged or duplicated records to produce precisely the defect under
/// test. When `repairTrailer` is false the trailer remains zero.
func fuzzEncodeEvidenceSet(
  records: [[UInt8]], entryCount: UInt64? = nil, repairTrailer: Bool = true,
  mutateHeader: ((inout [UInt8]) -> Void)? = nil,
  mutateEntryHeader: ((Int, inout [UInt8]) -> Void)? = nil
) -> [UInt8] {
  var header = [UInt8](repeating: 0, count: trainValidationEvidenceSetHeaderBytes)
  header[0] = 0x54
  header[1] = 0x56
  header[2] = 0x45
  header[3] = 0x31
  fuzzPutWord(&header, at: 4, value: trainValidationEvidenceSetFormatVersion, count: 4)
  fuzzPutWord(&header, at: 8, value: entryCount ?? UInt64(records.count), count: 8)
  mutateHeader?(&header)

  var bytes = header
  for (index, record) in records.enumerated() {
    var entryHeader = [UInt8](repeating: 0, count: trainValidationEvidenceSetEntryHeaderBytes)
    fuzzPutWord(
      &entryHeader, at: 0, value: UInt64(record.count),
      count: trainValidationEvidenceSetEntryHeaderBytes)
    mutateEntryHeader?(index, &entryHeader)
    bytes += entryHeader
    bytes += record
  }
  var trailer = [UInt8](repeating: 0, count: trainValidationEvidenceSetTrailerBytes)
  if repairTrailer {
    let digest = Array(bytes).withUnsafeBytes { SHA256.hash($0) }
    for index in 0..<32 { trailer[index] = digest.byte(index) }
  }
  bytes += trailer
  return bytes
}

func fuzzBaseEvidenceSet() -> [UInt8] {
  fuzzEncodeEvidenceSet(records: fuzzEvidenceSetRecords())
}

func fuzzRepairEvidenceSetTrailer(_ bytes: inout [UInt8]) {
  guard bytes.count >= trainValidationEvidenceSetTrailerBytes else { return }
  let covered = bytes.count - trainValidationEvidenceSetTrailerBytes
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 { bytes[covered + index] = digest.byte(index) }
}

// MARK: - Independent oracle

/// The first failure class the independent byte oracle establishes. This is
/// finer than acceptance only so the harness can prove the decoder attributes
/// a malformed container, a damaged trailer, an invalid member and an exact
/// duplicate to different error contracts.
struct FuzzEvidenceSetOracle {
  enum Failure {
    case none
    case header
    case digest
    case malformed
    case invalidEvidence
    case duplicateEvidence
  }

  var stage = 0
  var failure: Failure = .header
  var records: [[UInt8]] = []
  var accepted: Bool { stage == 3 }
}

func fuzzEvidenceSetOracle(_ bytes: [UInt8]) -> FuzzEvidenceSetOracle {
  var oracle = FuzzEvidenceSetOracle()
  guard bytes.count >= trainValidationEvidenceSetHeaderBytes + trainValidationEvidenceSetTrailerBytes,
    bytes.count <= trainValidationEvidenceSetMaximumBytes
  else { return oracle }
  guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x45, bytes[3] == 0x31,
    fuzzWord(bytes, at: 4, count: 4) == trainValidationEvidenceSetFormatVersion
  else { return oracle }

  oracle.stage = 1
  oracle.failure = .digest
  let covered = bytes.count - trainValidationEvidenceSetTrailerBytes
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 where bytes[covered + index] != digest.byte(index) { return oracle }

  oracle.stage = 2
  oracle.failure = .malformed
  let entryCount = fuzzWord(bytes, at: 8, count: 8)
  guard entryCount >= 1, entryCount <= UInt64(trainValidationEvidenceSetMaximumEntries) else {
    return oracle
  }
  var offset = trainValidationEvidenceSetHeaderBytes
  var records: [[UInt8]] = []
  for _ in 0..<Int(entryCount) {
    guard offset + trainValidationEvidenceSetEntryHeaderBytes <= covered else { return oracle }
    let evidenceBytes = fuzzWord(
      bytes, at: offset, count: trainValidationEvidenceSetEntryHeaderBytes)
    offset += trainValidationEvidenceSetEntryHeaderBytes
    guard evidenceBytes == UInt64(trainValidationEvidenceBytes)
      || evidenceBytes == UInt64(trainValidationEvidenceV2Bytes)
      || evidenceBytes == UInt64(trainValidationEvidenceV3Bytes)
    else { return oracle }
    guard evidenceBytes <= UInt64(covered - offset) else { return oracle }
    let count = Int(evidenceBytes)
    let record = Array(bytes[offset..<(offset + count)])
    offset += count

    // Member validity is part of the embedded object's own canonical TVV
    // contract and is judged before this member's position in the set.
    guard fuzzEvidenceOracle(record).stage == 3 else {
      oracle.failure = .invalidEvidence
      return oracle
    }
    if let previous = records.last {
      if previous == record {
        oracle.failure = .duplicateEvidence
        return oracle
      }
      guard previous.lexicographicallyPrecedes(record) else { return oracle }
    }
    records.append(record)
  }
  guard offset == covered else { return oracle }

  oracle.stage = 3
  oracle.failure = .none
  oracle.records = records
  return oracle
}

// MARK: - Decode evaluation

func fuzzEvaluateEvidenceSetDocument(
  _ document: [UInt8], outcomeName: String
) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let oracle = fuzzEvidenceSetOracle(document)
  var decoded: TrainValidationEvidenceSet?
  var decodeError: TrainValidationEvidenceSetError?
  do {
    decoded = try decodeTrainValidationEvidenceSet(document)
  } catch let error as TrainValidationEvidenceSetError {
    decodeError = error
  } catch {}
  let accepted = decoded != nil
  evaluation.edge("evidence-set:oracle:\(oracle.accepted)")
  evaluation.edge("evidence-set:accepted:\(accepted)")
  evaluation.edge("evidence-set:stage:\(oracle.stage)")
  evaluation.require(accepted || !oracle.accepted, "malformed-evidence-set-accepted")
  evaluation.require(!accepted || oracle.accepted, "valid-evidence-set-refused")

  if accepted, let decoded {
    evaluation.require(
      encodeTrainValidationEvidenceSet(decoded) == document,
      "evidence-set-roundtrip-differs")
    evaluation.require(
      decoded.evidence.map { encodeTrainValidationEvidence($0) } == oracle.records,
      "evidence-set-members-differ")
  }

  if !accepted, let decodeError {
    switch oracle.failure {
    case .none:
      evaluation.fail("valid-evidence-set-refused")
    case .digest:
      evaluation.edge("evidence-set:error:digest")
      if case .evidenceSetDigestMismatch = decodeError {
      } else {
        evaluation.fail("evidence-set-error-kind-differs")
      }
    case .invalidEvidence:
      evaluation.edge("evidence-set:error:invalid")
      if case .invalidEvidence = decodeError {
      } else {
        evaluation.fail("evidence-set-error-kind-differs")
      }
    case .duplicateEvidence:
      evaluation.edge("evidence-set:error:duplicate")
      if case .duplicateEvidence = decodeError {
      } else {
        evaluation.fail("evidence-set-error-kind-differs")
      }
    case .header, .malformed:
      evaluation.edge("evidence-set:error:malformed")
      if case .malformedEvidenceSet = decodeError {
      } else {
        evaluation.fail("evidence-set-error-kind-differs")
      }
    }
  }
  return evaluation
}

// MARK: - Mutations

func fuzzEvaluateEvidenceSetMutation(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 24
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var evaluation = FuzzEvaluation(outcome: "evidence-set-mutation")
  evaluation.edge("evidence-set:variant:\(variant)")

  let records = fuzzEvidenceSetRecords()
  var document: [UInt8]
  switch variant {
  case 0:
    document = fuzzBaseEvidenceSet()
  case 1:
    document = fuzzEncodeEvidenceSet(records: [fuzzEvidenceSetV3Record()])
  case 2:
    document = fuzzBaseEvidenceSet()
    document[Int(valueA % 4)] ^= valueB | 1
    fuzzRepairEvidenceSetTrailer(&document)
  case 3:
    document = fuzzEncodeEvidenceSet(records: records, mutateHeader: {
      fuzzPutWord(&$0, at: 4, value: UInt64(valueA % 3 + 2), count: 4)
    })
  case 4:
    document = fuzzEncodeEvidenceSet(records: records, entryCount: 0)
  case 5:
    document = fuzzEncodeEvidenceSet(
      records: records, entryCount: UInt64(trainValidationEvidenceSetMaximumEntries) + 1)
  case 6:
    document = Array(fuzzBaseEvidenceSet().dropLast(Int(valueA % 40) + 1))
  case 7:
    document = fuzzBaseEvidenceSet() + [valueA]
    fuzzRepairEvidenceSetTrailer(&document)
  case 8:
    // Every member length is one of the three fixed TVV record sizes.
    document = fuzzEncodeEvidenceSet(records: records, mutateEntryHeader: { index, header in
      if index == Int(valueA % 3) {
        fuzzPutWord(&header, at: 0, value: UInt64(1 + valueB), count: 8)
      }
    })
    fuzzRepairEvidenceSetTrailer(&document)
  case 9:
    // A member header with a valid TVV size still may not claim bytes past
    // the artifact's covered end.
    document = fuzzEncodeEvidenceSet(records: [fuzzEvidenceSetV3Record()])
    let trailerAt = document.count - trainValidationEvidenceSetTrailerBytes
    document.removeSubrange((trailerAt - 1 - Int(valueA % 16))..<trailerAt)
    fuzzRepairEvidenceSetTrailer(&document)
  case 10:
    // A malformed member stays invalid evidence even when the outer TVE1
    // trailer is recomputed over it.
    var damaged = fuzzEvidenceSetV3Record()
    damaged[0] ^= 0x80
    document = fuzzEncodeEvidenceSet(records: [damaged])
  case 11:
    // A member whose own digest does not reproduce is invalid evidence even
    // when the container's digest reproduces.
    var damaged = fuzzEvidenceSetV2Record()
    damaged[damaged.count - 1] ^= 1
    document = fuzzEncodeEvidenceSet(records: [damaged])
  case 12:
    // Exact duplicate evidence is never deduplicated or accepted.
    document = fuzzEncodeEvidenceSet(records: [records[0], records[0]])
  case 13:
    // Entry order is strict embedded-record byte order, not operator order.
    document = fuzzEncodeEvidenceSet(records: [records[1], records[0]])
  case 14:
    // A count below the physical entries leaves trailing entry bytes before
    // the trailer.
    document = fuzzEncodeEvidenceSet(records: records, entryCount: 2)
  case 15:
    // A count above the physical entries runs off the covered bytes.
    document = fuzzEncodeEvidenceSet(records: records, entryCount: 4)
  case 16:
    // Noncanonical reserved bytes inside an otherwise well-formed member are
    // invalid member evidence, not merely a different container field.
    var damaged = fuzzEvidenceSetV3Record()
    damaged[21] = 1
    fuzzRepairEvidenceTrailer(&damaged)
    document = fuzzEncodeEvidenceSet(records: [damaged])
  case 17:
    document = fuzzEncodeEvidenceSet(records: [], entryCount: 1)
  case 18:
    // A container whose entry population ends exactly at the trailer is the
    // canonical spelling; changing one semantic member byte and repairing
    // both digests remains valid evidence.
    var changed = fuzzEvidenceSetV3Record()
    fuzzPutWord(&changed, at: 24, value: UInt64(valueA) &<< 32, count: 8)
    fuzzRepairEvidenceTrailer(&changed)
    document = fuzzEncodeEvidenceSet(records: [changed])
  case 19:
    // Reordering the second and third mixed-version members violates strict
    // byte order even though both are valid evidence.
    document = fuzzEncodeEvidenceSet(records: [records[0], records[2], records[1]])
  case 20:
    // The outer digest is checked before any entry population shape, so a
    // damaged trailer dominates an invalid member.
    var damaged = fuzzEvidenceSetV3Record()
    damaged[0] ^= 0x80
    document = fuzzEncodeEvidenceSet(records: [damaged], repairTrailer: false)
  case 21:
    // A length field that names the legacy record size makes the decoder
    // interpret a prefix of the format-version-2 member as its embedded TVV;
    // that prefix is invalid evidence before any trailing-byte verdict.
    document = fuzzEncodeEvidenceSet(records: [records[1]], mutateEntryHeader: { _, header in
      fuzzPutWord(&header, at: 0, value: UInt64(trainValidationEvidenceBytes), count: 8)
    })
    fuzzRepairEvidenceSetTrailer(&document)
  case 22:
    // Record bytes are compared exactly: a duplicate semantic record with a
    // repaired canonical member digest is still duplicate evidence.
    document = fuzzEncodeEvidenceSet(records: [records[2], records[2]])
  default:
    document = fuzzBaseEvidenceSet()
    document[document.count - 1 - Int(valueA % 32)] ^= 1
  }
  if !repair, variant != 6, variant != 20 {
    if document.count >= trainValidationEvidenceSetTrailerBytes {
      document[document.count - trainValidationEvidenceSetTrailerBytes] ^= 0x80
    }
  }
  var result = fuzzEvaluateEvidenceSetDocument(document, outcomeName: "evidence-set-mutation")
  result.edges.formUnion(evaluation.edges)
  return result
}

// MARK: - Construction evaluation

/// Decode the generated canonical fixture members. These are inputs to the
/// typed construction boundary; raw hostile member bytes are the decode
/// surface above rather than something the public construction API can name.
func fuzzEvidenceSetValues() -> [TrainValidationEvidence]? {
  var values: [TrainValidationEvidence] = []
  for record in fuzzEvidenceSetRecords() {
    guard let value = try? decodeTrainValidationEvidence(record) else { return nil }
    values.append(value)
  }
  return values
}

/// What construction of one typed evidence population must establish, written
/// from the container contract: a nonempty population whose members are each
/// canonical TVV and whose canonical encodings contain no exact duplicate is
/// accepted in strict byte order independent of input order.
func fuzzEvaluateEvidenceSetConstruction(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 8
  var evaluation = FuzzEvaluation(outcome: "evidence-set-construction")
  evaluation.edge("evidence-set:construction-variant:\(variant)")
  guard let base = fuzzEvidenceSetValues() else {
    evaluation.fail("valid-evidence-set-refused")
    return evaluation
  }

  var population: [TrainValidationEvidence]
  var expectedError: String?
  switch variant {
  case 0:
    population = base
  case 1:
    population = Array(base.reversed())
  case 2:
    population = [base[0], base[1], base[2], base[0]]
    expectedError = "duplicate"
  case 3:
    population = []
    expectedError = "malformed"
  case 4:
    var damaged = base[2]
    damaged.trainPackageObject = nil
    population = [damaged]
    expectedError = "invalid"
  case 5:
    var damaged = base[2]
    damaged.recoveryBootSetLineageDigest = nil
    population = [damaged]
    expectedError = "invalid"
  case 6:
    population = [base[1], base[2], base[0]]
  default:
    var damaged = base[2]
    damaged.trainPopulation = TrainValidationTrainPopulation(count: 2, digest: fuzzDigest(991))
    population = [damaged]
    expectedError = "invalid"
  }

  var made: TrainValidationEvidenceSet?
  var constructionError: TrainValidationEvidenceSetError?
  do {
    made = try makeTrainValidationEvidenceSet(evidence: population)
  } catch let error as TrainValidationEvidenceSetError {
    constructionError = error
  } catch {}

  if expectedError == nil {
    guard let made else {
      evaluation.fail("valid-evidence-set-refused")
      return evaluation
    }
    let expectedRecords = base.map { encodeTrainValidationEvidence($0) }
    evaluation.require(
      made.evidence.map { encodeTrainValidationEvidence($0) } == expectedRecords,
      "evidence-set-construction-differs")
    evaluation.require(
      encodeTrainValidationEvidenceSet(made) == fuzzBaseEvidenceSet(),
      "evidence-set-construction-differs")
  } else if let constructionError {
    var correct = false
    if expectedError == "duplicate", case .duplicateEvidence = constructionError { correct = true }
    if expectedError == "malformed", case .malformedEvidenceSet = constructionError { correct = true }
    if expectedError == "invalid", case .invalidEvidence = constructionError { correct = true }
    evaluation.require(correct, "evidence-set-construction-error-differs")
  } else {
    evaluation.fail("evidence-set-construction-error-differs")
  }
  return evaluation
}
