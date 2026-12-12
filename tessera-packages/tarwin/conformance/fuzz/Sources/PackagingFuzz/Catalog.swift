import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

private struct FuzzCatalogOracleEntry {
  var architecture: UInt8
  var train: UInt32
  var securityVersion: UInt64
  var prefix: [UInt8]
}

private func fuzzPackedCatalogTrain(year: UInt8, month: UInt8, week: UInt8) -> UInt32 {
  UInt32(year) << 16 | UInt32(month) << 8 | UInt32(week)
}

private func fuzzValidCatalogPrefixBytes(_ bytes: [UInt8]) -> Bool {
  guard bytes.count >= 1, bytes.count <= trainReleaseCatalogMaximumPrefixBytes,
    bytes.first == 0x2f, bytes.last == 0x2f
  else { return false }
  if bytes.count == 1 { return true }
  let inner = bytes.dropFirst().dropLast()
  guard !inner.isEmpty else { return false }
  for component in inner.split(separator: 0x2f, omittingEmptySubsequences: false) {
    guard !component.isEmpty else { return false }
    let first = component[component.startIndex]
    let singleDot = component.count == 1 && first == 0x2e
    let doubleDot = component.count == 2 && first == 0x2e
      && component[component.index(after: component.startIndex)] == 0x2e
    guard !singleDot, !doubleDot else { return false }
    for byte in component {
      let digit = byte >= 0x30 && byte <= 0x39
      let upper = byte >= 0x41 && byte <= 0x5a
      let lower = byte >= 0x61 && byte <= 0x7a
      let punctuation = byte == 0x2d || byte == 0x2e || byte == 0x5f || byte == 0x7e
      guard digit || upper || lower || punctuation else { return false }
    }
  }
  return true
}

private func fuzzCatalogEntryOrdered(
  _ lhs: FuzzCatalogOracleEntry, _ rhs: FuzzCatalogOracleEntry
) -> Bool {
  if lhs.architecture != rhs.architecture { return lhs.architecture < rhs.architecture }
  if lhs.train != rhs.train { return lhs.train > rhs.train }
  return lhs.prefix.lexicographicallyPrecedes(rhs.prefix)
}

/// An independent TRC1 validity oracle. It implements the document contract
/// from the bytes rather than reusing the decoder under test.
func fuzzCatalogOracle(_ bytes: [UInt8]) -> Bool {
  guard bytes.count >= trainReleaseCatalogHeaderBytes + trainReleaseCatalogTrailerBytes,
    bytes.count <= trainReleaseCatalogMaximumBytes,
    bytes[0] == 0x54, bytes[1] == 0x52, bytes[2] == 0x43, bytes[3] == 0x31,
    fuzzWord(bytes, at: 4, count: 4) == trainReleaseCatalogFormatVersion
  else { return false }
  let count = fuzzWord(bytes, at: 8, count: 8)
  guard count >= 1, count <= UInt64(trainReleaseCatalogMaximumEntries) else { return false }
  let digest = Array(bytes[..<(bytes.count - trainReleaseCatalogTrailerBytes)])
    .withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 where bytes[bytes.count - 32 + index] != digest.byte(index) {
    return false
  }

  let bodyEnd = bytes.count - trainReleaseCatalogTrailerBytes
  var offset = trainReleaseCatalogHeaderBytes
  var entries: [FuzzCatalogOracleEntry] = []
  entries.reserveCapacity(Int(count))
  for _ in 0..<count {
    guard offset + trainReleaseCatalogFixedRecordBytes <= bodyEnd else { return false }
    let year = bytes[offset]
    let month = bytes[offset + 1]
    let week = bytes[offset + 2]
    let architecture = bytes[offset + 3]
    guard fuzzValidTrainFields(year: year, month: month, week: week),
      architecture >= 1, architecture <= 3
    else { return false }
    let prefixBytes = fuzzWord(bytes, at: offset + 124, count: 8)
    guard prefixBytes >= 1, prefixBytes <= UInt64(trainReleaseCatalogMaximumPrefixBytes)
    else { return false }
    let prefixStart = offset + trainReleaseCatalogFixedRecordBytes
    let prefixEnd = prefixStart + Int(prefixBytes)
    guard prefixEnd <= bodyEnd else { return false }
    let prefix = Array(bytes[prefixStart..<prefixEnd])
    guard fuzzValidCatalogPrefixBytes(prefix) else { return false }
    entries.append(
      FuzzCatalogOracleEntry(
        architecture: architecture,
        train: fuzzPackedCatalogTrain(year: year, month: month, week: week),
        securityVersion: fuzzWord(bytes, at: offset + 4, count: 8),
        prefix: prefix))
    offset = prefixEnd
  }
  guard offset == bodyEnd else { return false }

  var trainSecurity: [UInt32: UInt64] = [:]
  var seenReleases = Set<UInt64>()
  var seenPrefixes = Set<[UInt8]>()
  for entry in entries {
    if let security = trainSecurity[entry.train], security != entry.securityVersion {
      return false
    }
    trainSecurity[entry.train] = entry.securityVersion
    let releaseKey = UInt64(entry.architecture) << 32 | UInt64(entry.train)
    guard seenReleases.insert(releaseKey).inserted,
      seenPrefixes.insert(entry.prefix).inserted
    else { return false }
  }

  let orderedPrefixes = entries.map(\.prefix).sorted { lhs, rhs in
    if lhs == rhs { return false }
    return lhs.lexicographicallyPrecedes(rhs)
  }
  for index in 1..<orderedPrefixes.count
  where orderedPrefixes[index].starts(with: orderedPrefixes[index - 1]) {
    return false
  }
  for index in 1..<entries.count {
    guard fuzzCatalogEntryOrdered(entries[index - 1], entries[index]) else { return false }
  }
  var architecture: UInt8?
  var newestSecurity: UInt64?
  for entry in entries {
    if architecture != entry.architecture {
      architecture = entry.architecture
      newestSecurity = entry.securityVersion
      continue
    }
    if let newest = newestSecurity, entry.securityVersion > newest { return false }
    newestSecurity = entry.securityVersion
  }
  return true
}

func fuzzEvaluateCatalogDocument(_ document: [UInt8], outcomeName: String) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let oracle = fuzzCatalogOracle(document)
  var decoded: TrainReleaseCatalog?
  var accepted = false
  do {
    decoded = try decodeTrainReleaseCatalog(document)
    accepted = true
  } catch {}
  evaluation.edge("catalog:oracle:\(oracle)")
  evaluation.edge("catalog:accepted:\(accepted)")
  evaluation.require(accepted || !oracle, "malformed-catalog-accepted")
  evaluation.require(!accepted || oracle, "valid-catalog-refused")
  if accepted, let decoded {
    evaluation.require(
      encodeTrainReleaseCatalog(decoded) == document,
      "catalog-roundtrip-differs")
  }
  return evaluation
}

private func fuzzCatalogEntryRanges(_ document: [UInt8]) -> [Range<Int>] {
  var ranges: [Range<Int>] = []
  var offset = trainReleaseCatalogHeaderBytes
  let count = Int(fuzzWord(document, at: 8, count: 8))
  for _ in 0..<count {
    let prefixBytes = Int(fuzzWord(document, at: offset + 124, count: 8))
    let end = offset + trainReleaseCatalogFixedRecordBytes + prefixBytes
    ranges.append(offset..<end)
    offset = end
  }
  return ranges
}

func fuzzNestedCatalogDocument() -> [UInt8] {
  var entries = fuzzCatalogEntries()
  entries[0].releasePrefix = "/a/"
  entries[1].releasePrefix = "/a/b/"
  return encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: entries))
}

func fuzzDuplicateCatalogDocument() -> [UInt8] {
  var entries = fuzzCatalogEntries()
  entries[1].train = entries[0].train
  entries[1].securityVersion = entries[0].securityVersion
  return encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: entries))
}

func fuzzRootCatalogDocument() -> [UInt8] {
  var entry = fuzzCatalogEntries()[0]
  entry.releasePrefix = "/"
  return encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: [entry]))
}

func fuzzEvaluateCatalogMutation(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 16
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var document = fuzzEncodedCatalog()
  let ranges = fuzzCatalogEntryRanges(document)
  switch variant {
  case 0:
    break
  case 1:
    document[0] ^= 0x40
  case 2:
    fuzzPutWord(&document, at: 4, value: trainReleaseCatalogFormatVersion + 1, count: 4)
  case 3:
    let invalidCount: UInt64 = switch valueA % 3 {
    case 0: 0
    case 1: UInt64(trainReleaseCatalogMaximumEntries + 1)
    default: 4
    }
    fuzzPutWord(&document, at: 8, value: invalidCount, count: 8)
  case 4:
    let first = ranges[0].lowerBound
    switch valueA % 3 {
    case 0: document[first] = 0
    case 1: document[first + 1] = 13
    default: document[first + 2] = 6
    }
  case 5:
    document[ranges[0].lowerBound + 3] = valueA & 1 == 0 ? 0 : 4
  case 6:
    let invalidPrefixBytes: UInt64 = switch valueA % 3 {
    case 0: 0
    case 1: UInt64(trainReleaseCatalogMaximumPrefixBytes + 1)
    default:
      fuzzWord(document, at: ranges[0].lowerBound + 124, count: 8) + 1
    }
    fuzzPutWord(&document, at: ranges[0].lowerBound + 124, value: invalidPrefixBytes, count: 8)
  case 7:
    let prefixStart = ranges[0].lowerBound + trainReleaseCatalogFixedRecordBytes
    let prefixBytes = Int(fuzzWord(document, at: ranges[0].lowerBound + 124, count: 8))
    switch valueA % 4 {
    case 0: document[prefixStart] = 0x41
    case 1: document[prefixStart + prefixBytes - 1] = 0x41
    case 2: document[prefixStart + 1] = 0x2f
    default: document[prefixStart + 1] = 0x80
    }
  case 8:
    let firstPrefixStart = ranges[0].lowerBound + trainReleaseCatalogFixedRecordBytes
    let secondPrefixStart = ranges[1].lowerBound + trainReleaseCatalogFixedRecordBytes
    let prefixBytes = Int(fuzzWord(document, at: ranges[0].lowerBound + 124, count: 8))
    for index in 0..<prefixBytes {
      document[secondPrefixStart + index] = document[firstPrefixStart + index]
    }
  case 9:
    let first = Array(document[ranges[0]])
    let second = Array(document[ranges[1]])
    document.replaceSubrange(ranges[0], with: second)
    document.replaceSubrange(ranges[1], with: first)
  case 10:
    let firstSecurity = fuzzWord(document, at: ranges[0].lowerBound + 4, count: 8)
    fuzzPutWord(
      &document, at: ranges[1].lowerBound + 4,
      value: firstSecurity + 1 + UInt64(valueB % 3), count: 8)
  case 11:
    let firstSecurity = fuzzWord(document, at: ranges[0].lowerBound + 4, count: 8)
    fuzzPutWord(
      &document, at: ranges[2].lowerBound + 4,
      value: firstSecurity ^ (1 + UInt64(valueB % 3)), count: 8)
  case 12:
    document = fuzzNestedCatalogDocument()
  case 13:
    document = fuzzDuplicateCatalogDocument()
  case 14:
    if valueA & 1 == 0 {
      let at = ranges[0].lowerBound + (valueA & 2 == 0 ? 12 : 84)
      var value = fuzzWord(document, at: at, count: 8)
      value ^= UInt64(valueB) + 1
      fuzzPutWord(&document, at: at, value: value, count: 8)
    } else {
      document[ranges[0].lowerBound + 20 + Int(valueB % 32)] ^= valueA == 0 ? 1 : valueA
    }
  default:
    if valueA & 1 == 0 {
      document.removeLast()
    } else {
      document.append(valueA)
    }
  }
  if repair { fuzzRepairTrailer(&document, trailerBytes: trainReleaseCatalogTrailerBytes) }
  let semanticallyValid = variant == 0 || variant == 14
  let expectedValid = semanticallyValid && (variant == 0 || repair)
  var evaluation = fuzzEvaluateCatalogDocument(document, outcomeName: "catalog-mutation")
  evaluation.edge("catalog:variant:\(variant)")
  evaluation.edge("catalog:repair:\(repair)")
  evaluation.edge("catalog:expected-valid:\(expectedValid)")
  evaluation.require(fuzzCatalogOracle(document) == expectedValid, "catalog-oracle-mismatch")
  if variant == 0 {
    do {
      let decoded = try decodeTrainReleaseCatalog(document)
      evaluation.require(
        decoded == TrainReleaseCatalog(entries: fuzzCatalogEntries()), "catalog-fields-differ")
    } catch {
      evaluation.fail("valid-catalog-refused")
    }
  }
  return evaluation
}

func fuzzEvaluateCatalogConstruction(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 9
  let selector = bytes.u8()
  var inputs = fuzzCatalogMetadataInputs()
  var expectedValid = true
  switch variant {
  case 0:
    if selector & 1 != 0 { inputs.reverse() }
    if selector & 2 != 0, inputs.count > 1 {
      let first = inputs.removeFirst()
      inputs.append(first)
    }
  case 1:
    inputs[1].releasePrefix = inputs[0].releasePrefix
    expectedValid = false
  case 2:
    inputs[0].releasePrefix = "/a/"
    inputs[1].releasePrefix = "/a/b/"
    expectedValid = false
  case 3:
    let index = Int(selector) % inputs.count
    inputs[index].encodedMetadata[0] ^= 1
    expectedValid = false
  case 4:
    inputs[1].encodedMetadata = fuzzEncodedMetadata(
      train: fuzzTrain(week: 1), architecture: .aarch64, securityVersion: 10,
      packageBytes: 4000)
    expectedValid = false
  case 5:
    inputs[0].encodedMetadata = fuzzEncodedMetadata(
      train: fuzzTrain(week: 2), architecture: .x64, securityVersion: 8,
      packageBytes: 5100)
    expectedValid = false
  case 6:
    inputs[0].encodedMetadata = fuzzEncodedMetadata(
      train: fuzzTrain(week: 2), architecture: .aarch64, securityVersion: 9,
      packageBytes: 5100)
    expectedValid = false
  case 7:
    inputs = [TrainReleaseCatalogInput(
      releasePrefix: "/", encodedMetadata: inputs[1].encodedMetadata)]
  default:
    inputs = []
    expectedValid = false
  }

  var evaluation = FuzzEvaluation(outcome: "catalog-construction")
  evaluation.edge("catalog-construction:variant:\(variant)")
  evaluation.edge("catalog-construction:expected-valid:\(expectedValid)")
  let catalog: TrainReleaseCatalog
  do {
    catalog = try makeTrainReleaseCatalog(inputs: inputs)
  } catch {
    evaluation.edge("catalog-construction:accepted:false")
    evaluation.require(!expectedValid, "sound-catalog-construction-refused")
    return evaluation
  }
  evaluation.edge("catalog-construction:accepted:true")
  evaluation.require(expectedValid, "invalid-catalog-construction-accepted")

  let encoded = encodeTrainReleaseCatalog(catalog)
  if let decoded = try? decodeTrainReleaseCatalog(encoded) {
    evaluation.require(
      encodeTrainReleaseCatalog(decoded) == encoded,
      "catalog-construction-not-canonical")
  } else {
    evaluation.fail("catalog-construction-not-canonical")
  }
  if variant == 0 {
    if let baseline = try? makeTrainReleaseCatalog(inputs: fuzzCatalogMetadataInputs()) {
      evaluation.require(
        encoded == encodeTrainReleaseCatalog(baseline),
        "catalog-construction-order-differs")
    } else {
      evaluation.fail("sound-catalog-construction-refused")
    }
  }
  for entry in catalog.entries {
    guard let input = inputs.first(where: { $0.releasePrefix == entry.releasePrefix }),
      let metadata = try? decodeTrainReleaseMetadata(input.encodedMetadata)
    else {
      evaluation.fail("catalog-construction-binding-differs")
      continue
    }
    let bound = entry.train == metadata.train
      && entry.securityVersion == metadata.securityVersion
      && entry.kernelArchitecture == metadata.kernelArchitecture
      && entry.systemRoot == metadata.systemRoot
      && entry.packageDigest == metadata.packageDigest
      && entry.packageBytes == metadata.packageBytes
      && entry.metadataBytes == UInt64(input.encodedMetadata.count)
      && entry.metadataDigest == fuzzSha256(input.encodedMetadata)
    evaluation.require(bound, "catalog-construction-binding-differs")
  }
  return evaluation
}
