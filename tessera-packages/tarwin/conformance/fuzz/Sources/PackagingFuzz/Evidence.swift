import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

/// Malformed-input harness for the TVV train validation evidence decoder
/// (Tarwin sections 29, 33 and 36): the small canonical artifact release CI
/// retains after an offline packaging gate succeeds. Retained evidence is
/// hostile audit input even when its trailing digest reproduces, because the
/// canonical operation/population/lineage shape is what binds the record to
/// the exact validation it claims to attest.
///
/// Byte 0 picks the surface:
///
///   0  one raw TVV evidence record
///   1  a bounded mutation of a valid generated record
public enum PackagingEvidenceFuzz: FuzzTarget {
  public static let name = "packaging-evidence"
  public static let surface = "train-validation-evidence-decode"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "malformed-evidence-accepted", "valid-evidence-refused", "evidence-roundtrip-differs",
    "evidence-error-kind-differs",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 2 {
    case 0:
      return fuzzEvaluateEvidenceDocument(bytes.rest(), outcomeName: "evidence-document")
    default:
      return fuzzEvaluateEvidenceMutation(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    seeds.append([0] + fuzzEvidenceRecord())
    seeds.append([0] + fuzzEvidenceRecord(version: 2, operation: 11, populationCount: 3))
    seeds.append([0] + fuzzEvidenceRecord(version: 1, operation: 1, populationCount: 0))
    seeds.append([0])
    seeds.append([0] + Array(fuzzEvidenceRecord().dropLast()))
    seeds.append([0] + Array(repeating: UInt8(0), count: 376))
    for variant in 0..<UInt8(20) {
      for repair in [UInt8(0), UInt8(1)] {
        seeds.append([1, variant, repair, 5, 2])
      }
    }
    return seeds
  }
}

// MARK: - Fixture generation

/// Encode a TVV record from explicit fields, repairing the trailing digest.
/// The builder does not validate the canonical shape: mutation variants pass
/// non-canonical combinations to produce exactly the defect under test.
/// Format version selects the record size; extension fields beyond a
/// version's layout are ignored.
func fuzzEvidenceRecord(
  version: UInt64 = 3, operation: UInt64 = 2,
  year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1,
  architecture: UInt8 = 1, trust: UInt8 = 1,
  securityVersion: UInt64 = 9, now: UInt64 = 5000, securityFloor: UInt64 = 7,
  trustedRoots: UInt64 = 2, bootDrivers: UInt64 = 3, revocationBytes: UInt64 = 128,
  subjectBytes: UInt64 = 4096,
  populationCount: UInt64 = 700, populationDigestNonzero: Bool = true,
  publicationLineageNonzero: Bool = true, recoveryLineageNonzero: Bool = true,
  repairTrailer: Bool = true,
  mutate: ((inout [UInt8]) -> Void)? = nil
) -> [UInt8] {
  let byteCount = version == 1
    ? trainValidationEvidenceBytes
    : (version == 2 ? trainValidationEvidenceV2Bytes : trainValidationEvidenceV3Bytes)
  var bytes = [UInt8](repeating: 0, count: byteCount)
  bytes[0] = 0x54
  bytes[1] = 0x56
  bytes[2] = 0x56
  bytes[3] = 0x31
  fuzzPutWord(&bytes, at: 4, value: version, count: 4)
  fuzzPutWord(&bytes, at: 8, value: operation, count: 8)
  bytes[16] = year
  bytes[17] = month
  bytes[18] = week
  bytes[19] = architecture
  bytes[20] = trust
  fuzzPutWord(&bytes, at: 24, value: securityVersion, count: 8)
  fuzzPutWord(&bytes, at: 32, value: now, count: 8)
  fuzzPutWord(&bytes, at: 40, value: securityFloor, count: 8)
  fuzzPutWord(&bytes, at: 48, value: trustedRoots, count: 8)
  fuzzPutWord(&bytes, at: 56, value: bootDrivers, count: 8)
  fuzzPutWord(&bytes, at: 64, value: revocationBytes, count: 8)
  fuzzPutWord(&bytes, at: 72, value: subjectBytes, count: 8)
  for (index, marker) in [UInt8(80), 112, 144, 176, 208].enumerated() {
    let digest = fuzzDigest(UInt64(marker) &+ UInt64(index))
    for byte in 0..<32 { bytes[Int(marker) + byte] = digest.byte(byte) }
  }
  if version >= 2 {
    fuzzPutWord(&bytes, at: 240, value: populationCount, count: 8)
    if populationDigestNonzero {
      let digest = fuzzDigest(240)
      for byte in 0..<32 { bytes[248 + byte] = digest.byte(byte) }
    }
  }
  if version == 3 {
    if publicationLineageNonzero {
      let digest = fuzzDigest(280)
      for byte in 0..<32 { bytes[280 + byte] = digest.byte(byte) }
    }
    if recoveryLineageNonzero {
      let digest = fuzzDigest(312)
      for byte in 0..<32 { bytes[312 + byte] = digest.byte(byte) }
    }
  }
  mutate?(&bytes)
  if repairTrailer {
    let covered = byteCount - 32
    let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
    for index in 0..<32 { bytes[covered + index] = digest.byte(index) }
  }
  return bytes
}

// MARK: - Independent oracle

/// What the independent oracle establishes about one TVV byte string,
/// written from the format layout and the decode contract rather than the
/// decoder under test. `stage` is how far the record passes: 0 malformed
/// size/magic/version/reserved shape, 1 digest mismatch, 2 malformed field
/// shape, 3 canonical.
struct FuzzEvidenceOracle {
  var stage = 0
  var accepted: Bool { stage == 3 }
}

/// The decode-time operation shape facts, written from the operation
/// contract: which operations attest a train population, which consume a
/// TPK1 package object and which authenticate a recovery boot-set pair.
func fuzzEvidencePopulationOperation(_ operation: UInt64) -> Bool {
  operation == 11 || operation == 14
}

func fuzzEvidenceConsumesPackage(_ operation: UInt64) -> Bool {
  switch operation {
  case 17, 11, 14: return false
  default: return (1...17).contains(operation)
  }
}

func fuzzEvidenceAuthenticatesRecovery(_ operation: UInt64) -> Bool {
  switch operation {
  case 2, 3, 4, 5, 6, 7, 10: return true
  default: return false
  }
}

func fuzzEvidenceOracle(_ bytes: [UInt8]) -> FuzzEvidenceOracle {
  var oracle = FuzzEvidenceOracle()
  let isV1 = bytes.count == trainValidationEvidenceBytes
  let isV2 = bytes.count == trainValidationEvidenceV2Bytes
  let isV3 = bytes.count == trainValidationEvidenceV3Bytes
  guard isV1 || isV2 || isV3 else { return oracle }
  guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x56, bytes[3] == 0x31 else {
    return oracle
  }
  let version = fuzzWord(bytes, at: 4, count: 4)
  guard
    (isV1 && version == 1) || (isV2 && version == 2) || (isV3 && version == 3)
  else { return oracle }
  for index in [21, 22, 23] where bytes[index] != 0 { return oracle }
  if isV1 {
    for index in 240..<248 where bytes[index] != 0 { return oracle }
  }
  oracle.stage = 1

  let covered = bytes.count - 32
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 where bytes[covered + index] != digest.byte(index) { return oracle }
  oracle.stage = 2

  let operation = fuzzWord(bytes, at: 8, count: 8)
  guard (1...17).contains(operation) else { return oracle }
  let populationOperation = fuzzEvidencePopulationOperation(operation)
  let populationCount = (isV2 || isV3) ? fuzzWord(bytes, at: 240, count: 8) : 0
  let populationDigestZero = !isV2 && !isV3
    ? true
    : bytes[248..<280].allSatisfy { $0 == 0 }
  let hasPopulationShape = isV2 || (isV3 && populationOperation && populationCount != 0)
  guard populationOperation == hasPopulationShape else { return oracle }
  guard fuzzValidTrainFields(year: bytes[16], month: bytes[17], week: bytes[18]),
    (1...3).contains(bytes[19]), (1...2).contains(bytes[20])
  else { return oracle }
  if isV2 || isV3 {
    if isV2, populationCount == 0 { return oracle }
    if populationCount != 0 {
      if populationDigestZero { return oracle }
      if isV2 || populationOperation {
        guard populationCount <= UInt64(trainReleaseCatalogMaximumEntries) else { return oracle }
      }
    } else if !populationDigestZero {
      return oracle
    }
  }
  if isV3, !populationOperation {
    let consumes = fuzzEvidenceConsumesPackage(operation)
    let hasPackageObject = populationCount != 0
    guard consumes == hasPackageObject else { return oracle }
  }
  if isV3 {
    let publicationZero = bytes[280..<312].allSatisfy { $0 == 0 }
    let recoveryZero = bytes[312..<344].allSatisfy { $0 == 0 }
    guard !publicationZero else { return oracle }
    let expectsRecovery = fuzzEvidenceAuthenticatesRecovery(operation)
    guard expectsRecovery == !recoveryZero else { return oracle }
  }
  oracle.stage = 3
  return oracle
}

// MARK: - Evaluation

func fuzzEvaluateEvidenceDocument(_ document: [UInt8], outcomeName: String) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let oracle = fuzzEvidenceOracle(document)
  var decoded: TrainValidationEvidence?
  var decodeError: TrainValidationEvidenceError?
  do {
    decoded = try decodeTrainValidationEvidence(document)
  } catch let error as TrainValidationEvidenceError {
    decodeError = error
  } catch {}
  let accepted = decoded != nil
  evaluation.edge("evidence:oracle:\(oracle.accepted)")
  evaluation.edge("evidence:accepted:\(accepted)")
  evaluation.edge("evidence:stage:\(oracle.stage)")
  evaluation.require(accepted || !oracle.accepted, "malformed-evidence-accepted")
  evaluation.require(!accepted || oracle.accepted, "valid-evidence-refused")

  if accepted, let decoded {
    evaluation.require(
      encodeTrainValidationEvidence(decoded) == document,
      "evidence-roundtrip-differs")
  }
  if !accepted, let decodeError {
    // Decode order is structural shape, then the trailing digest, then the
    // field shape: a digest failure hides any later field defect, and a
    // structural failure hides both.
    switch oracle.stage {
    case 3:
      evaluation.fail("valid-evidence-refused")
    case 1:
      evaluation.edge("evidence:error:digest")
      if case .evidenceDigestMismatch = decodeError {
      } else {
        evaluation.fail("evidence-error-kind-differs")
      }
    default:
      evaluation.edge("evidence:error:malformed")
      if case .malformedEvidence = decodeError {
      } else {
        evaluation.fail("evidence-error-kind-differs")
      }
    }
  }
  return evaluation
}

// MARK: - Mutations

func fuzzEvaluateEvidenceMutation(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 20
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var evaluation = FuzzEvaluation(outcome: "evidence-mutation")
  evaluation.edge("evidence:variant:\(variant)")

  var document: [UInt8]
  switch variant {
  case 0:
    document = fuzzEvidenceRecord()
  case 1:
    document = fuzzEvidenceRecord(version: 2, operation: 11, populationCount: UInt64(valueA % 4 + 1))
  case 2:
    document = fuzzEvidenceRecord(version: 1, operation: 1, populationCount: 0)
  case 3:
    document = fuzzEvidenceRecord()
    document[Int(valueA % 4)] ^= valueB | 1
  case 4:
    // The version word must match the fixed size of its own format.
    document = fuzzEvidenceRecord()
    fuzzPutWord(&document, at: 4, value: UInt64(valueA % 2 + 1), count: 4)
    fuzzRepairEvidenceTrailer(&document)
  case 5:
    document = Array(fuzzEvidenceRecord().dropLast(Int(valueA % 32) + 1))
  case 6:
    // Reserved bytes beside the train fields stay zero in canonical records.
    document = fuzzEvidenceRecord()
    document[21 + Int(valueA % 3)] = valueB | 1
    fuzzRepairEvidenceTrailer(&document)
  case 7:
    // Format version 1 reserves the extension field entirely.
    document = fuzzEvidenceRecord(version: 1, operation: 1, populationCount: 0)
    document[240 + Int(valueA % 8)] = valueB | 1
    fuzzRepairEvidenceTrailer(&document)
  case 8:
    document = fuzzEvidenceRecord()
    fuzzPutWord(&document, at: 8, value: valueA % 2 == 0 ? 0 : 18, count: 8)
    fuzzRepairEvidenceTrailer(&document)
  case 9:
    // A population operation in a single-train shape, or a single-train
    // operation carrying a population, is not canonical evidence.
    if valueA % 2 == 0 {
      document = fuzzEvidenceRecord(version: 1, operation: 11, populationCount: 0)
    } else {
      document = fuzzEvidenceRecord(version: 3, operation: 2, populationCount: 3)
    }
  case 10:
    // A format-version-2 record without its train population.
    document = fuzzEvidenceRecord(version: 2, operation: 11, populationCount: 0)
  case 11:
    // A nonzero population count never binds a zero digest.
    document = fuzzEvidenceRecord(version: 2, operation: 11, populationCount: 3, populationDigestNonzero: false)
  case 12:
    // Nor a zero count a nonzero digest.
    document = fuzzEvidenceRecord(version: 3, operation: 17, populationCount: 0)
    let digest = fuzzDigest(99)
    for byte in 0..<32 { document[248 + byte] = digest.byte(byte) }
    fuzzRepairEvidenceTrailer(&document)
  case 13:
    // Package-consuming operations carry the exact package object in version
    // 3; non-consuming operations never do.
    if valueA % 2 == 0 {
      document = fuzzEvidenceRecord(version: 3, operation: 1, populationCount: 0)
    } else {
      document = fuzzEvidenceRecord(version: 3, operation: 17, populationCount: 4)
    }
  case 14:
    document = fuzzEvidenceRecord(publicationLineageNonzero: false)
  case 15:
    // The recovery lineage is exactly the operations that authenticate a
    // recovery pair.
    if valueA % 2 == 0 {
      document = fuzzEvidenceRecord(operation: 1, recoveryLineageNonzero: true)
    } else {
      document = fuzzEvidenceRecord(operation: 2, recoveryLineageNonzero: false)
    }
  case 16:
    document = fuzzEvidenceRecord(month: 13)
  case 17:
    document = fuzzEvidenceRecord(architecture: valueA % 2 == 0 ? 0 : 4)
  case 18:
    document = fuzzEvidenceRecord(trust: valueA % 2 == 0 ? 0 : 3)
  default:
    document = fuzzEvidenceRecord()
    document[document.count - 1 - Int(valueA % 32)] ^= 1
  }
  if !repair, variant != 5 {
    if document.count >= 32 {
      document[document.count - 32] ^= 0x40
    }
  }
  var result = fuzzEvaluateEvidenceDocument(document, outcomeName: "evidence-mutation")
  result.edges.formUnion(evaluation.edges)
  return result
}

func fuzzRepairEvidenceTrailer(_ bytes: inout [UInt8]) {
  guard bytes.count >= 32 else { return }
  let covered = bytes.count - 32
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 { bytes[covered + index] = digest.byte(index) }
}
