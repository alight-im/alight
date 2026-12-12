import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

/// Malformed-input harness for the canonical release inventory decoders
/// (Tarwin sections 29, 33 and 36): TRL1 release-layout inventories and TRB1
/// release-family inventories are the small fixed-width objects a mirror or
/// release host reads to detect missing, truncated, reordered or substituted
/// artifacts before validation starts. They are hostile discovery evidence
/// even when their trailing digest reproduces.
///
/// Byte 0 picks the surface:
///
///   0  one raw TRL1 inventory document
///   1  one raw TRB1 inventory document
///   2  a bounded mutation of a valid TRL1 document
///   3  a bounded mutation of a valid TRB1 document
public enum PackagingInventoryFuzz: FuzzTarget {
  public static let name = "packaging-inventory"
  public static let surface = "release-layout-bundle-inventory-decode"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "malformed-inventory-accepted", "valid-inventory-refused", "inventory-roundtrip-differs",
    "inventory-error-kind-differs", "inventory-fields-differ",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 4 {
    case 0:
      return fuzzEvaluateInventoryDocument(bytes.rest(), bundle: false, outcomeName: "trl-document")
    case 1:
      return fuzzEvaluateInventoryDocument(bytes.rest(), bundle: true, outcomeName: "trb-document")
    case 2:
      return fuzzEvaluateInventoryMutation(&bytes, bundle: false)
    default:
      return fuzzEvaluateInventoryMutation(&bytes, bundle: true)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    seeds.append([0] + fuzzInventoryDocument(bundle: false))
    seeds.append([1] + fuzzInventoryDocument(bundle: true))
    seeds.append([0])
    seeds.append([1])
    seeds.append([0] + Array(fuzzInventoryDocument(bundle: false).dropLast()))
    seeds.append([1] + Array(fuzzInventoryDocument(bundle: true).dropLast(40)))
    for variant in 0..<UInt8(12) {
      for repair in [UInt8(0), UInt8(1)] {
        seeds.append([2, variant, repair, 3, 1])
        seeds.append([3, variant, repair, 3, 1])
      }
    }
    return seeds
  }
}

// MARK: - Fixture generation

/// Encode a canonical inventory document of either family from explicit
/// fields. The builder does not validate the canonical shape: mutation
/// variants pass non-canonical combinations to produce exactly the defect
/// under test.
func fuzzInventoryDocument(
  bundle: Bool,
  version: UInt64? = nil,
  year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1,
  securityVersion: UInt64 = 9,
  objectCount: UInt64? = nil,
  repairTrailer: Bool = true,
  mutate: ((inout [UInt8]) -> Void)? = nil
) -> [UInt8] {
  let recordCount = bundle ? 3 : 6
  let byteCount = bundle ? 64 + 3 * 40 + 32 : 32 + 6 * 40 + 32
  var bytes = [UInt8](repeating: 0, count: byteCount)
  if bundle {
    bytes[0] = 0x54
    bytes[1] = 0x52
    bytes[2] = 0x42
    bytes[3] = 0x31
  } else {
    bytes[0] = 0x54
    bytes[1] = 0x52
    bytes[2] = 0x4C
    bytes[3] = 0x31
  }
  fuzzPutWord(&bytes, at: 4, value: version ?? (bundle ? 1 : 2), count: 4)
  bytes[8] = year
  bytes[9] = month
  bytes[10] = week
  fuzzPutWord(&bytes, at: 16, value: securityVersion, count: 8)
  if bundle {
    let root = fuzzDigest(24)
    for index in 0..<32 { bytes[24 + index] = root.byte(index) }
    fuzzPutWord(&bytes, at: 56, value: objectCount ?? 3, count: 8)
  } else {
    fuzzPutWord(&bytes, at: 24, value: objectCount ?? 6, count: 8)
  }
  let headerBytes = bundle ? 64 : 32
  for record in 0..<recordCount {
    let base = headerBytes + record * 40
    fuzzPutWord(&bytes, at: base, value: UInt64(1000 + record * 100), count: 8)
    let digest = fuzzDigest(UInt64(40 + record))
    for index in 0..<32 { bytes[base + 8 + index] = digest.byte(index) }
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

/// How far one inventory byte string passes the canonical decode contract:
/// 0 malformed size/magic/version/count/padding shape, 1 trailing-digest
/// mismatch, 2 malformed train field, 3 canonical. Written from the document
/// layouts rather than the decoders under test.
func fuzzInventoryOracleStage(_ bytes: [UInt8], bundle: Bool) -> Int {
  let expectedBytes = bundle ? 64 + 3 * 40 + 32 : 32 + 6 * 40 + 32
  guard bytes.count == expectedBytes else { return 0 }
  let magic: [UInt8] = bundle ? [0x54, 0x52, 0x42, 0x31] : [0x54, 0x52, 0x4C, 0x31]
  for index in 0..<4 where bytes[index] != magic[index] { return 0 }
  let version = fuzzWord(bytes, at: 4, count: 4)
  guard version == (bundle ? 1 : 2) else { return 0 }
  let countOffset = bundle ? 56 : 24
  guard fuzzWord(bytes, at: countOffset, count: 8) == UInt64(bundle ? 3 : 6) else { return 0 }
  for index in 11..<16 where bytes[index] != 0 { return 0 }

  let covered = bytes.count - 32
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 where bytes[covered + index] != digest.byte(index) { return 1 }
  guard fuzzValidTrainFields(year: bytes[8], month: bytes[9], week: bytes[10]) else { return 2 }
  return 3
}

// MARK: - Evaluation

func fuzzEvaluateInventoryDocument(
  _ document: [UInt8], bundle: Bool, outcomeName: String
) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let stage = fuzzInventoryOracleStage(document, bundle: bundle)
  var decodedTRL: TrainReleaseInventory?
  var decodedTRB: TrainReleaseBundleInventory?
  var malformed = false
  var digestMismatch = false
  var otherError = false
  do {
    if bundle {
      decodedTRB = try decodeTrainReleaseBundleInventory(document)
    } else {
      decodedTRL = try decodeTrainReleaseInventory(document)
    }
  } catch let error as TrainReleaseLayoutError {
    switch error {
    case .malformedInventory: malformed = true
    case .inventoryDigestMismatch: digestMismatch = true
    default: otherError = true
    }
  } catch let error as TrainReleaseBundleError {
    switch error {
    case .malformedInventory: malformed = true
    case .inventoryDigestMismatch: digestMismatch = true
    default: otherError = true
    }
  } catch {
    otherError = true
  }
  let accepted = decodedTRL != nil || decodedTRB != nil
  evaluation.edge("inventory:oracle:\(stage == 3)")
  evaluation.edge("inventory:accepted:\(accepted)")
  evaluation.edge("inventory:stage:\(stage)")
  evaluation.require(accepted || stage != 3, "malformed-inventory-accepted")
  evaluation.require(!accepted || stage == 3, "valid-inventory-refused")

  if let decodedTRL {
    evaluation.require(
      encodeTrainReleaseInventory(decodedTRL) == document,
      "inventory-roundtrip-differs")
    evaluation.require(
      decodedTRL.train.year == document[8] && decodedTRL.train.month == document[9]
        && decodedTRL.train.week == document[10]
        && decodedTRL.securityVersion == fuzzWord(document, at: 16, count: 8),
      "inventory-fields-differ")
  }
  if let decodedTRB {
    evaluation.require(
      encodeTrainReleaseBundleInventory(decodedTRB) == document,
      "inventory-roundtrip-differs")
    evaluation.require(
      decodedTRB.train.year == document[8] && decodedTRB.train.month == document[9]
        && decodedTRB.train.week == document[10]
        && decodedTRB.securityVersion == fuzzWord(document, at: 16, count: 8),
      "inventory-fields-differ")
  }

  if !accepted {
    // Decode order is structural shape, then the trailing digest, then the
    // train field: a structural failure dominates the digest verdict and the
    // digest verdict dominates the train field.
    evaluation.require(!otherError, "inventory-error-kind-differs")
    switch stage {
    case 3:
      evaluation.fail("valid-inventory-refused")
    case 1:
      evaluation.edge("inventory:error:digest")
      evaluation.require(digestMismatch, "inventory-error-kind-differs")
    default:
      evaluation.edge("inventory:error:malformed")
      evaluation.require(malformed, "inventory-error-kind-differs")
    }
  }
  return evaluation
}

// MARK: - Mutations

func fuzzEvaluateInventoryMutation(_ bytes: inout FuzzBytes, bundle: Bool) -> FuzzEvaluation {
  let variant = bytes.u8() % 12
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var evaluation = FuzzEvaluation(outcome: bundle ? "trb-mutation" : "trl-mutation")
  evaluation.edge("inventory:variant:\(variant)")

  var document: [UInt8]
  switch variant {
  case 0:
    document = fuzzInventoryDocument(bundle: bundle)
  case 1:
    document = fuzzInventoryDocument(bundle: bundle)
    document[Int(valueA % 4)] ^= valueB | 1
  case 2:
    // The format version word is the document family's own.
    document = fuzzInventoryDocument(bundle: bundle, version: UInt64(valueA % 3))
  case 3:
    document = Array(fuzzInventoryDocument(bundle: bundle).dropLast(Int(valueA % 40) + 1))
  case 4:
    document = fuzzInventoryDocument(bundle: bundle) + [valueA]
  case 5:
    // The object count is fixed by the layout contract.
    document = fuzzInventoryDocument(bundle: bundle, objectCount: UInt64(valueA % 8))
  case 6:
    // Reserved header padding stays zero in canonical documents.
    document = fuzzInventoryDocument(bundle: bundle)
    document[11 + Int(valueA % 5)] = valueB | 1
    fuzzRepairInventoryTrailer(&document)
  case 7:
    document = fuzzInventoryDocument(bundle: bundle, month: 13)
  case 8:
    document = fuzzInventoryDocument(bundle: bundle, week: 0)
  case 9:
    // Object record fields are unconstrained semantic facts: any size and
    // any digest bytes remain canonical.
    document = fuzzInventoryDocument(bundle: bundle, mutate: { bytes in
      let headerBytes = bundle ? 64 : 32
      fuzzPutWord(&bytes, at: headerBytes + Int(valueA % 3) * 40, value: UInt64(valueB) &<< 32, count: 8)
    })
  case 10:
    document = fuzzInventoryDocument(bundle: bundle)
    document[document.count - 1 - Int(valueA % 32)] ^= 1
  default:
    document = fuzzInventoryDocument(
      bundle: bundle, securityVersion: UInt64(valueA) &<< 40,
      year: 99, month: 12, week: 5)
  }
  if !repair, variant != 3, variant != 4 {
    if document.count >= 32 {
      document[document.count - 32] ^= 0x40
    }
  }
  var result = fuzzEvaluateInventoryDocument(
    document, bundle: bundle, outcomeName: bundle ? "trb-mutation" : "trl-mutation")
  result.edges.formUnion(evaluation.edges)
  return result
}

func fuzzRepairInventoryTrailer(_ bytes: inout [UInt8]) {
  guard bytes.count >= 32 else { return }
  let covered = bytes.count - 32
  let digest = Array(bytes[..<covered]).withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 { bytes[covered + index] = digest.byte(index) }
}
