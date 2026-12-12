import Foundation
import FuzzCore
import TarwinBoot
import TarwinImage
import TarwinPackaging
import TarwinUpdate

/// Malformed-input harness for the train package archive (TPK1) verification
/// boundary (Tarwin sections 29, 33 and 36): the single-file reproducible
/// artifact release automation produces and installation authentication
/// verifies before one byte of it is extracted. An archive is hostile
/// evidence even when its trailer digest reproduces, because canonical
/// layout, ordering and object binding are what make it the output of this
/// packaging rather than an attacker's assembly.
///
/// Byte 0 picks the surface:
///
///   0  raw archive bytes verified as they are
///   1  a bounded mutation of a valid generated archive
public enum PackagingArchiveFuzz: FuzzTarget {
  public static let name = "packaging-archive"
  public static let surface = "train-package-archive-verification"
  public static let maximumInputBytes = 2048
  public static let failureVocabulary = [
    "malformed-archive-accepted", "valid-archive-refused",
    "archive-error-kind-differs", "archive-error-precedence-differs",
    "archive-mismatch-path-differs",
    "archive-entries-differ", "archive-train-facts-differ", "archive-digests-differ",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 2 {
    case 0:
      return fuzzEvaluateArchiveDocument(bytes.rest(), outcomeName: "archive-document")
    default:
      return fuzzEvaluateArchiveMutation(&bytes)
    }
  }

  public static func seeds() -> [[UInt8]] {
    var seeds: [[UInt8]] = []
    seeds.append([0] + fuzzBaseArchive())
    seeds.append([0] + fuzzBaseArchive(formatVersion: 1))
    seeds.append([0])
    seeds.append([0] + Array(fuzzBaseArchive().dropLast()))
    seeds.append([0] + Array(repeating: UInt8(0), count: 96))
    seeds.append([0] + fuzzBaseArchive(emptyObject: true))
    for variant in 0..<UInt8(24) {
      for repair in [UInt8(0), UInt8(1)] {
        seeds.append([1, variant, repair, 3, 1])
      }
    }
    return seeds
  }
}

// MARK: - Fixture generation

/// One archive object a generated archive carries.
struct FuzzArchiveObject {
  var path: String
  var data: [UInt8]
}

func fuzzArchiveObjectBytes(_ marker: UInt8, count: Int) -> [UInt8] {
  (0..<count).map { marker &+ UInt8(truncatingIfNeeded: $0 &* 31) }
}

/// The canonical object population of the generated base archive: two
/// byte-identical objects under different paths (the format-version-2
/// aliasing case) and one distinct object, in canonical path order.
func fuzzBaseObjects(emptyObject: Bool = false) -> [FuzzArchiveObject] {
  let shared = fuzzArchiveObjectBytes(0x41, count: 37)
  var objects = [
    FuzzArchiveObject(path: "objects/a.bin", data: shared),
    FuzzArchiveObject(path: "objects/b.bin", data: shared),
    FuzzArchiveObject(path: "z.bin", data: fuzzArchiveObjectBytes(0x62, count: 19)),
  ]
  if emptyObject {
    objects.append(FuzzArchiveObject(path: "zz-empty.bin", data: []))
  }
  return objects
}

/// Encode an archive from explicit records in the order given, computing
/// canonical format-version data offsets and digests for the objects as
/// passed. The encoder does not itself validate canonical ordering or paths:
/// mutation variants pass non-canonical populations to produce exactly the
/// defect under test. When `repairTrailer` is false the trailer is left as
/// zero bytes.
func fuzzEncodeArchive(
  objects: [FuzzArchiveObject],
  formatVersion: UInt64 = 2,
  year: UInt8 = 26, month: UInt8 = 11, week: UInt8 = 1,
  securityVersion: UInt64 = 9,
  systemRoot: Digest256 = fuzzDigest(70),
  repairTrailer: Bool = true,
  mutateHeader: ((inout [UInt8]) -> Void)? = nil,
  mutateRecord: ((Int, inout [UInt8]) -> Void)? = nil
) -> [UInt8] {
  var header = [UInt8](repeating: 0, count: trainPackageHeaderBytes)
  header[0] = 0x54
  header[1] = 0x50
  header[2] = 0x4B
  header[3] = 0x31
  fuzzPutWord(&header, at: 4, value: formatVersion, count: 4)
  fuzzPutWord(&header, at: 8, value: UInt64(objects.count), count: 8)
  header[16] = year
  header[17] = month
  header[18] = week
  fuzzPutWord(&header, at: 24, value: securityVersion, count: 8)
  for index in 0..<32 { header[32 + index] = systemRoot.byte(index) }
  mutateHeader?(&header)

  var extentOffsets: [[UInt8]: UInt64] = [:]
  var dataOffset: UInt64 = 0
  var records: [[UInt8]] = []
  var extents: [(offset: UInt64, data: [UInt8])] = []
  for object in objects {
    let digest = fuzzSha256(object.data)
    var key = [UInt8](repeating: 0, count: 40)
    fuzzPutWord(&key, at: 0, value: UInt64(object.data.count), count: 8)
    for index in 0..<32 { key[8 + index] = digest.byte(index) }
    let offset: UInt64
    let allocates: Bool
    if formatVersion == 2, let existing = extentOffsets[key] {
      offset = existing
      allocates = false
    } else {
      offset = dataOffset
      extentOffsets[key] = offset
      dataOffset += UInt64(object.data.count)
      allocates = true
    }
    if allocates || formatVersion == 1 {
      extents.append((offset: offset, data: object.data))
    }
    var record = [UInt8](repeating: 0, count: trainPackageRecordBytes)
    fuzzPutWord(&record, at: 0, value: UInt64(object.data.count), count: 8)
    for index in 0..<32 { record[8 + index] = digest.byte(index) }
    fuzzPutWord(&record, at: 40, value: offset, count: 8)
    let pathBytes = Array(object.path.utf8)
    fuzzPutWord(&record, at: 48, value: UInt64(pathBytes.count), count: 2)
    for index in 0..<min(pathBytes.count, 206) { record[50 + index] = pathBytes[index] }
    records.append(record)
  }
  for index in records.indices { mutateRecord?(index, &records[index]) }

  var bytes = header
  for record in records { bytes += record }
  // Extents are contiguous from the data section start in assignment order.
  var written: UInt64 = 0
  for extent in extents {
    while written < extent.offset { bytes.append(0); written += 1 }
    bytes += extent.data
    written += UInt64(extent.data.count)
  }
  var trailer = [UInt8](repeating: 0, count: trainPackageTrailerBytes)
  if repairTrailer {
    let digest = fuzzSha256(bytes)
    for index in 0..<32 { trailer[index] = digest.byte(index) }
  }
  bytes += trailer
  return bytes
}

func fuzzBaseArchive(
  formatVersion: UInt64 = 2, emptyObject: Bool = false
) -> [UInt8] {
  fuzzEncodeArchive(
    objects: fuzzBaseObjects(emptyObject: emptyObject), formatVersion: formatVersion)
}

// MARK: - Independent oracle

/// The facts the independent oracle establishes about one archive byte
/// string, written from the TPK1 format contract rather than the verifier
/// under test.
struct FuzzArchiveOracle {
  /// Canonical structure: magic, version, count, index shape, reserved
  /// bytes, train fields, path validity and padding, canonical ordering,
  /// namespace, data layout and total size all exact.
  var structural = false
  /// Every allocated object extent reproduces its record digest.
  var objectsMatch = false
  /// The first object in first-appearance record order whose extent bytes do
  /// not reproduce its record digest.
  var firstMismatchPath: String?
  /// The trailer reproduces the archive bytes before it.
  var trailerMatches = false
  var accepted: Bool { structural && objectsMatch && trailerMatches }
  var entryPaths: [String] = []
  var entrySizes: [UInt64] = []
  var entryOffsets: [UInt64] = []
  var train: (year: UInt8, month: UInt8, week: UInt8) = (0, 0, 0)
  var securityVersion: UInt64 = 0
  var systemRoot: [UInt8] = []
}

/// The archive object path rule, written from the format contract: nonempty
/// portable relative names of at most the path capacity, no NUL or reverse
/// separator bytes, no empty or dot components.
func fuzzValidArchivePath(_ pathBytes: [UInt8]) -> Bool {
  guard !pathBytes.isEmpty, pathBytes.count <= 206 else { return false }
  if pathBytes.contains(0) || pathBytes.contains(0x5C) { return false }
  guard let path = String(bytes: pathBytes, encoding: .utf8) else { return false }
  for component in path.split(separator: "/", omittingEmptySubsequences: false) {
    if component.isEmpty || component == "." || component == ".." { return false }
  }
  return true
}

func fuzzArchiveOracle(_ bytes: [UInt8]) -> FuzzArchiveOracle {
  var oracle = FuzzArchiveOracle()
  let count = bytes.count
  guard count >= trainPackageHeaderBytes + trainPackageTrailerBytes else { return oracle }
  guard bytes[0] == 0x54, bytes[1] == 0x50, bytes[2] == 0x4B, bytes[3] == 0x31 else {
    return oracle
  }
  let formatVersion = fuzzWord(bytes, at: 4, count: 4)
  guard formatVersion == 1 || formatVersion == 2 else { return oracle }
  let entryCount = fuzzWord(bytes, at: 8, count: 8)
  guard entryCount >= 1, entryCount <= UInt64(trainPackageMaximumEntries) else { return oracle }
  // The format's fixed header layout reserves bytes 19...23 as zero padding
  // between the train fields and the security version.
  for index in 19...23 where bytes[index] != 0 { return oracle }
  let year = bytes[16]
  let month = bytes[17]
  let week = bytes[18]
  guard fuzzValidTrainFields(year: year, month: month, week: week) else { return oracle }
  oracle.train = (year, month, week)
  oracle.securityVersion = fuzzWord(bytes, at: 24, count: 8)
  oracle.systemRoot = Array(bytes[32..<64])

  let records = Int(entryCount)
  let indexBytes = trainPackageHeaderBytes + records * trainPackageRecordBytes
  guard count >= indexBytes + trainPackageTrailerBytes else { return oracle }

  struct Parsed {
    var path: String
    var pathBytes: [UInt8]
    var size: UInt64
    var digest: [UInt8]
    var offset: UInt64
  }
  var entries: [Parsed] = []
  for entryIndex in 0..<records {
    let base = trainPackageHeaderBytes + entryIndex * trainPackageRecordBytes
    let size = fuzzWord(bytes, at: base, count: 8)
    let digest = Array(bytes[(base + 8)..<(base + 40)])
    let offset = fuzzWord(bytes, at: base + 40, count: 8)
    let pathCount = Int(fuzzWord(bytes, at: base + 48, count: 2))
    guard pathCount >= 1, pathCount <= 206 else { return oracle }
    var pathBytes = [UInt8]()
    for index in 0..<206 {
      let byte = bytes[base + 50 + index]
      if index < pathCount {
        pathBytes.append(byte)
      } else if byte != 0 {
        return oracle
      }
    }
    guard fuzzValidArchivePath(pathBytes),
      let path = String(bytes: pathBytes, encoding: .utf8)
    else { return oracle }
    entries.append(Parsed(path: path, pathBytes: pathBytes, size: size, digest: digest, offset: offset))
  }

  // Canonical archives order records strictly by path bytes and never make
  // one file a path component of another.
  var filePaths = Set<String>()
  for index in 0..<entries.count {
    if index != 0,
      !entries[index - 1].pathBytes.lexicographicallyPrecedes(entries[index].pathBytes)
    { return oracle }
    var prefix = ""
    for component in entries[index].path.split(separator: "/", omittingEmptySubsequences: false).dropLast() {
      if !prefix.isEmpty { prefix += "/" }
      prefix += String(component)
      if filePaths.contains(prefix) { return oracle }
    }
    filePaths.insert(entries[index].path)
  }

  // Canonical data layout: version 1 concatenates one extent per record;
  // version 2 assigns one contiguous extent at an identity's first record.
  var extentOffsets: [[UInt8]: UInt64] = [:]
  var expectedOffset: UInt64 = 0
  var allocatedOrder: [Parsed] = []
  for entry in entries {
    var key = [UInt8](repeating: 0, count: 40)
    fuzzPutWord(&key, at: 0, value: entry.size, count: 8)
    for index in 0..<32 { key[8 + index] = entry.digest[index] }
    let allocates: Bool
    if formatVersion == 2, let existing = extentOffsets[key] {
      guard entry.offset == existing else { return oracle }
      allocates = false
    } else {
      guard entry.offset == expectedOffset else { return oracle }
      extentOffsets[key] = entry.offset
      allocates = true
    }
    if allocates {
      let advanced = expectedOffset.addingReportingOverflow(entry.size)
      guard !advanced.overflow else { return oracle }
      expectedOffset = advanced.partialValue
      allocatedOrder.append(entry)
    }
  }
  let dataEnd = UInt64(indexBytes).addingReportingOverflow(expectedOffset)
  let expectedTotal = dataEnd.partialValue.addingReportingOverflow(UInt64(trainPackageTrailerBytes))
  guard !dataEnd.overflow, !expectedTotal.overflow, UInt64(count) == expectedTotal.partialValue
  else { return oracle }

  oracle.structural = true
  oracle.entryPaths = entries.map { $0.path }
  oracle.entrySizes = entries.map { $0.size }
  oracle.entryOffsets = entries.map { $0.offset }

  // Object authentication: each allocated extent must reproduce its record
  // digest. Extents are contiguous in first-appearance order.
  oracle.objectsMatch = true
  var position = indexBytes
  for entry in allocatedOrder {
    let size = Int(entry.size)
    let extent = Array(bytes[position..<(position + size)])
    let digest = fuzzSha256(extent)
    var matches = true
    for index in 0..<32 where digest.byte(index) != entry.digest[index] { matches = false }
    if !matches {
      oracle.objectsMatch = false
      if oracle.firstMismatchPath == nil { oracle.firstMismatchPath = entry.path }
    }
    position += size
  }

  let digest = fuzzSha256(Array(bytes[..<(count - trainPackageTrailerBytes)]))
  oracle.trailerMatches = true
  for index in 0..<32 where bytes[count - 32 + index] != digest.byte(index) {
    oracle.trailerMatches = false
  }
  return oracle
}

// MARK: - Evaluation

/// Write archive bytes to private scratch and run the production verifier.
/// Returns the contents on acceptance or the exact error on refusal.
func fuzzVerifyArchive(_ bytes: [UInt8]) -> (TrainPackageContents?, TrainPackageArchiveError?) {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-fuzz-archive-\(UUID().uuidString)")
  do { try Data(bytes).write(to: url) } catch { return (nil, nil) }
  defer { try? FileManager.default.removeItem(at: url) }
  do {
    return (try verifyTrainPackage(path: url.path), nil)
  } catch let error as TrainPackageArchiveError {
    return (nil, error)
  } catch {
    return (nil, nil)
  }
}

func fuzzEvaluateArchiveDocument(_ document: [UInt8], outcomeName: String) -> FuzzEvaluation {
  var evaluation = FuzzEvaluation(outcome: outcomeName)
  let oracle = fuzzArchiveOracle(document)
  let (contents, error) = fuzzVerifyArchive(document)
  let accepted = contents != nil
  evaluation.edge("archive:oracle:\(oracle.accepted)")
  evaluation.edge("archive:accepted:\(accepted)")
  evaluation.edge("archive:structural:\(oracle.structural)")
  evaluation.edge("archive:trailer:\(oracle.trailerMatches)")
  evaluation.edge("archive:objects:\(oracle.objectsMatch)")
  evaluation.require(accepted || !oracle.accepted, "malformed-archive-accepted")
  evaluation.require(!accepted || oracle.accepted, "valid-archive-refused")

  if accepted, let contents {
    evaluation.require(
      contents.entries.map { $0.path } == oracle.entryPaths
        && contents.entries.map { $0.size } == oracle.entrySizes
        && contents.entries.map { $0.dataOffset } == oracle.entryOffsets,
      "archive-entries-differ")
    evaluation.require(
      contents.train.year == oracle.train.year
        && contents.train.month == oracle.train.month
        && contents.train.week == oracle.train.week
        && contents.securityVersion == oracle.securityVersion
        && (0..<32).allSatisfy { contents.systemRoot.byte($0) == oracle.systemRoot[$0] },
      "archive-train-facts-differ")
    let expectPackage = fuzzSha256(Array(document[..<(document.count - trainPackageTrailerBytes)]))
    let expectWhole = fuzzSha256(document)
    evaluation.require(
      (0..<32).allSatisfy { contents.packageDigest.byte($0) == expectPackage.byte($0) }
        && (0..<32).allSatisfy { contents.wholePackageDigest.byte($0) == expectWhole.byte($0) }
        && contents.packageBytes == UInt64(document.count),
      "archive-digests-differ")
  }

  if !accepted, oracle.structural, let error {
    // A structurally canonical archive is refused only for authentication:
    // the trailer mismatch is the package-digest failure and dominates any
    // object failure, while a sound trailer holds the archive to the first
    // mismatching object in first-appearance order.
    if !oracle.trailerMatches {
      evaluation.edge("archive:error:package-digest")
      if case .packageDigestMismatch = error {
      } else {
        evaluation.fail("archive-error-precedence-differs")
      }
    } else if !oracle.objectsMatch {
      evaluation.edge("archive:error:object-digest")
      if case .objectDigestMismatch(let path) = error {
        evaluation.require(path == oracle.firstMismatchPath, "archive-mismatch-path-differs")
      } else {
        evaluation.fail("archive-error-kind-differs")
      }
    }
  }
  if !accepted, !oracle.structural, let error {
    evaluation.edge("archive:error:malformed")
    if case .malformedArchive = error {
    } else {
      evaluation.fail("archive-error-kind-differs")
    }
  }
  return evaluation
}

// MARK: - Mutations

func fuzzEvaluateArchiveMutation(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
  let variant = bytes.u8() % 24
  let repair = bytes.u8() & 1 != 0
  let valueA = bytes.u8()
  let valueB = bytes.u8()
  var evaluation = FuzzEvaluation(outcome: "archive-mutation")
  evaluation.edge("archive:variant:\(variant)")

  var document: [UInt8]
  switch variant {
  case 0:
    document = fuzzBaseArchive()
  case 1:
    document = fuzzBaseArchive(formatVersion: 1)
  case 2:
    document = fuzzBaseArchive()
    document[0] ^= valueA | 1
  case 3:
    document = fuzzEncodeArchive(objects: fuzzBaseObjects(), mutateHeader: {
      fuzzPutWord(&$0, at: 4, value: UInt64(valueA % 3 == 0 ? 0 : 3), count: 4)
    })
  case 4:
    document = fuzzEncodeArchive(objects: fuzzBaseObjects(), mutateHeader: {
      fuzzPutWord(&$0, at: 8, value: 0, count: 8)
    })
  case 5:
    document = fuzzEncodeArchive(objects: fuzzBaseObjects(), mutateHeader: {
      fuzzPutWord(&$0, at: 8, value: 4, count: 8)
    })
  case 6:
    document = Array(fuzzBaseArchive().dropLast())
  case 7:
    document = fuzzBaseArchive() + [valueA]
  case 8:
    // One damaged object byte with a repaired trailer: the object digest
    // alone must refuse the archive.
    document = fuzzBaseArchive()
    let dataStart = trainPackageHeaderBytes + 3 * trainPackageRecordBytes
    document[dataStart + Int(valueA % 37)] ^= 0xFF
    fuzzRepairTrailer(&document, trailerBytes: trainPackageTrailerBytes)
  case 9:
    // The same damage without trailer repair: the package digest failure
    // must dominate the object failure.
    document = fuzzBaseArchive()
    let dataStart = trainPackageHeaderBytes + 3 * trainPackageRecordBytes
    document[dataStart + Int(valueA % 37)] ^= 0xFF
  case 10:
    document = fuzzBaseArchive()
    document[document.count - 1 - Int(valueA % 32)] ^= 1
  case 11:
    // Reserved header padding must stay zero in a canonical archive even
    // when the trailer reproduces.
    document = fuzzEncodeArchive(objects: fuzzBaseObjects(), mutateHeader: {
      $0[19 + Int(valueA % 5)] = valueB | 1
    })
  case 12:
    // Two records exchanged: the index no longer orders paths canonically.
    document = fuzzBaseArchive()
    let first = trainPackageHeaderBytes
    let second = trainPackageHeaderBytes + trainPackageRecordBytes
    for index in 0..<trainPackageRecordBytes {
      let temporary = document[first + index]
      document[first + index] = document[second + index]
      document[second + index] = temporary
    }
    fuzzRepairTrailer(&document, trailerBytes: trainPackageTrailerBytes)
  case 13:
    // One file as a path component of another is not the canonical packing
    // of any tree even when the byte arithmetic agrees.
    document = fuzzEncodeArchive(objects: [
      FuzzArchiveObject(path: "a", data: fuzzArchiveObjectBytes(0x11, count: 9)),
      FuzzArchiveObject(path: "a/b", data: fuzzArchiveObjectBytes(0x12, count: 9)),
    ])
  case 14:
    // An aliased format-version-2 record naming a different extent is not an
    // output of this packaging.
    document = fuzzEncodeArchive(
      objects: fuzzBaseObjects(),
      mutateRecord: { index, record in
        if index == 1 { fuzzPutWord(&record, at: 40, value: UInt64(valueA) &+ 64, count: 8) }
      })
  case 15:
    document = fuzzEncodeArchive(objects: [
      FuzzArchiveObject(path: "objects/../evil", data: fuzzArchiveObjectBytes(0x13, count: 9)),
    ])
  case 16:
    // Nonzero bytes after the path inside the fixed path field are not
    // canonical padding.
    document = fuzzBaseArchive()
    document[trainPackageHeaderBytes + 50 + 13 + Int(valueA % 100)] = valueB | 1
    fuzzRepairTrailer(&document, trailerBytes: trainPackageTrailerBytes)
  case 17:
    document = fuzzBaseArchive(emptyObject: true)
  case 18:
    document = fuzzEncodeArchive(objects: fuzzBaseObjects(), month: 13)
  case 19:
    document = fuzzBaseArchive()
    document[trainPackageHeaderBytes + 50] = 0xFF
    fuzzRepairTrailer(&document, trailerBytes: trainPackageTrailerBytes)
  case 20:
    document = fuzzBaseArchive()
    document[trainPackageHeaderBytes + 50] = 0
    fuzzRepairTrailer(&document, trailerBytes: trainPackageTrailerBytes)
  case 21:
    document = fuzzEncodeArchive(
      objects: fuzzBaseObjects(), securityVersion: UInt64(valueA) &<< 32,
      systemRoot: fuzzDigest(UInt64(valueB) &+ 200))
  case 22:
    document = fuzzEncodeArchive(objects: [
      FuzzArchiveObject(path: "objects\\evil", data: fuzzArchiveObjectBytes(0x14, count: 9)),
    ])
  default:
    // One path twice is never strictly ordered.
    document = fuzzEncodeArchive(objects: [
      FuzzArchiveObject(path: "same.bin", data: fuzzArchiveObjectBytes(0x15, count: 9)),
      FuzzArchiveObject(path: "same.bin", data: fuzzArchiveObjectBytes(0x15, count: 9)),
    ])
  }
  if !repair, variant != 6, variant != 7, variant != 9 {
    // Damage the trailer reproduction of documents the variant itself did
    // not already leave unrepaired.
    if document.count >= trainPackageTrailerBytes {
      document[document.count - trainPackageTrailerBytes] ^= 0x80
    }
  }
  var result = fuzzEvaluateArchiveDocument(document, outcomeName: "archive-mutation")
  result.edges.formUnion(evaluation.edges)
  return result
}
