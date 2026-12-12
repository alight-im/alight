import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

func fuzzWord(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

func fuzzPutWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

func fuzzValidTrainFields(year: UInt8, month: UInt8, week: UInt8) -> Bool {
  year >= 1 && year <= 99 && month >= 1 && month <= 12 && week >= 1 && week <= 5
}

func fuzzDigestBytes(_ bytes: [UInt8], at offset: Int) -> [UInt8] {
  Array(bytes[offset..<(offset + 32)])
}

/// An independent TRM1 validity oracle. It implements the document contract
/// from the bytes rather than reusing the decoder under test.
func fuzzMetadataOracle(_ bytes: [UInt8]) -> Bool {
  guard bytes.count >= trainReleaseMetadataHeaderBytes + trainReleaseMetadataTrailerBytes,
    bytes.count <= trainReleaseMetadataMaximumBytes,
    bytes[0] == 0x54, bytes[1] == 0x52, bytes[2] == 0x4d, bytes[3] == 0x31,
    fuzzWord(bytes, at: 4, count: 4) == trainReleaseMetadataFormatVersion,
    bytes[14] == 0, bytes[15] == 0
  else { return false }
  let editionCount = fuzzWord(bytes, at: 160, count: 8)
  guard editionCount >= 1, editionCount <= UInt64(trainReleaseMetadataMaximumEditions)
  else { return false }
  let expected = trainReleaseMetadataHeaderBytes
    + Int(editionCount) * trainReleaseMetadataRecordBytes
    + trainReleaseMetadataTrailerBytes
  guard bytes.count == expected else { return false }
  let digest = Array(bytes[..<(bytes.count - trainReleaseMetadataTrailerBytes)])
    .withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 where bytes[bytes.count - 32 + index] != digest.byte(index) {
    return false
  }
  let flags = bytes[12]
  guard flags & 0xf8 == 0 else { return false }
  guard fuzzValidTrainFields(year: bytes[8], month: bytes[9], week: bytes[10]),
    bytes[11] >= 1, bytes[11] <= 3
  else { return false }
  let windowCount = Int(bytes[13])
  guard windowCount >= 1, windowCount <= TrainWindow.capacity else { return false }
  var previous: (year: UInt8, month: UInt8, week: UInt8)?
  for index in 0..<TrainWindow.capacity {
    let at = 168 + index * 3
    let year = bytes[at]
    let month = bytes[at + 1]
    let week = bytes[at + 2]
    if index < windowCount {
      guard fuzzValidTrainFields(year: year, month: month, week: week) else { return false }
      if let before = previous {
        let ascending = before.year < year
          || (before.year == year && before.month < month)
          || (before.year == year && before.month == month && before.week < week)
        guard ascending else { return false }
      }
      previous = (year, month, week)
    } else if year != 0 || month != 0 || week != 0 {
      return false
    }
  }
  guard let last = previous,
    last.year == bytes[8], last.month == bytes[9], last.week == bytes[10]
  else { return false }
  if windowCount == 1, flags & 1 == 0 { return false }

  guard fuzzDigestBytes(bytes, at: trainReleaseMetadataHeaderBytes).allSatisfy({ $0 == 0 })
  else { return false }
  for index in 1..<Int(editionCount) {
    let beforeAt = trainReleaseMetadataHeaderBytes + (index - 1) * trainReleaseMetadataRecordBytes
    let afterAt = trainReleaseMetadataHeaderBytes + index * trainReleaseMetadataRecordBytes
    guard fuzzDigestBytes(bytes, at: beforeAt).lexicographicallyPrecedes(
      fuzzDigestBytes(bytes, at: afterAt))
    else { return false }
  }
  return true
}

func fuzzEvaluateMetadataDocument(_ document: [UInt8], outcomeName: String) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let oracle = fuzzMetadataOracle(document)
  var decoded: TrainReleaseMetadata?
  var accepted = false
  do {
    decoded = try decodeTrainReleaseMetadata(document)
    accepted = true
  } catch {}
  evaluation.edge("metadata:oracle:\(oracle)")
  evaluation.edge("metadata:accepted:\(accepted)")
  evaluation.require(accepted || !oracle, "malformed-metadata-accepted")
  evaluation.require(!accepted || oracle, "valid-metadata-refused")
  if accepted, let decoded {
    evaluation.require(
      encodeTrainReleaseMetadata(decoded) == document,
      "metadata-roundtrip-differs")
  }
  return evaluation
}

func fuzzEvaluateMetadataMutation(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 16
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var document = fuzzEncodedMetadata(editionCount: 2)
  switch variant {
  case 0:
    break
  case 1:
    document[0] ^= 0x40
  case 2:
    fuzzPutWord(&document, at: 4, value: trainReleaseMetadataFormatVersion + 1, count: 4)
  case 3:
    document[14] = 1 + (valueA & 0x7f)
  case 4:
    document[12] |= 0x08 << (valueA % 5)
  case 5:
    document[9] = valueA & 1 == 0 ? 0 : 13
  case 6:
    document[13] = valueA & 1 == 0 ? 0 : UInt8(TrainWindow.capacity + 1)
  case 7:
    let paddingIndex = 168 + (Int(valueA % UInt8(TrainWindow.capacity - 1)) + 1) * 3
    document[paddingIndex] = 1
  case 8:
    document[170] = 2
  case 9:
    document[12] &= ~1
  case 10:
    document[11] = valueA & 1 == 0 ? 0 : 4
  case 11:
    let invalidCount: UInt64 = switch valueA % 3 {
    case 0: 0
    case 1: UInt64(trainReleaseMetadataMaximumEditions + 1)
    default: 3
    }
    fuzzPutWord(&document, at: 160, value: invalidCount, count: 8)
  case 12:
    let base = trainReleaseMetadataHeaderBytes + trainReleaseMetadataRecordBytes
    for index in 0..<32 { document[base + index] = 0 }
  case 13:
    document.removeLast()
  case 14:
    if valueA & 1 == 0 {
      let at = valueA & 2 == 0 ? 16 : 24
      var value = fuzzWord(document, at: at, count: 8)
      value ^= UInt64(valueB) + 1
      fuzzPutWord(&document, at: at, value: value, count: 8)
    } else {
      document[64 + Int(valueB % 32)] ^= valueA == 0 ? 1 : valueA
    }
  default:
    document.append(valueA)
  }
  if repair { fuzzRepairTrailer(&document, trailerBytes: trainReleaseMetadataTrailerBytes) }
  let semanticallyValid = variant == 0 || variant == 14
  let expectedValid = semanticallyValid && (variant == 0 || repair)
  var evaluation = fuzzEvaluateMetadataDocument(document, outcomeName: "metadata-mutation")
  evaluation.edge("metadata:variant:\(variant)")
  evaluation.edge("metadata:repair:\(repair)")
  evaluation.edge("metadata:expected-valid:\(expectedValid)")
  evaluation.require(fuzzMetadataOracle(document) == expectedValid, "metadata-oracle-mismatch")
  if variant == 0 {
    do {
      let decoded = try decodeTrainReleaseMetadata(document)
      evaluation.require(
        decoded == fuzzMetadata(editionCount: 2), "metadata-fields-differ")
    } catch {
      evaluation.fail("valid-metadata-refused")
    }
  }
  return evaluation
}
