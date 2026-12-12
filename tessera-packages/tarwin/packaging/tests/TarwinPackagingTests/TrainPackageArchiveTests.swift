import Foundation
import TarwinBoot
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

private enum FixtureFailure: Error {
  case invalid
}

private func sha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func makeManifest(train: TarwinTrainVersion, targetRoot: Digest256, deltaSize: UInt64) throws
  -> [UInt8]
{
  let window = TrainWindow(first: train)
  let bootSet = [UInt8](repeating: 3, count: 200)
  let signature = [UInt8](repeating: 4, count: 64)
  let manifest = TrainManifest(
    window: window, slot: .a, kernelChanged: true, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
    bootSetDigest: sha256(bootSet), bootSetSignatureSize: UInt64(signature.count),
    bootSetSignatureDigest: sha256(signature), kernelDigest: sha256([1, 2, 3]),
    systemCallTable: sha256([9]), baseRoot: .zero, targetRoot: targetRoot,
    deltaSize: deltaSize, deltaDigest: sha256([8]))
  guard let manifest else { throw FixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  let wrote = record.withUnsafeMutableBytes { manifest.encode(into: $0) }
  guard wrote else { throw FixtureFailure.invalid }
  return record
}

private func write(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
  var url = root
  for component in path.split(separator: "/") { url.appendPathComponent(String(component)) }
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(bytes).write(to: url, options: .atomic)
}

/// Canonical format-version-1 archive bytes for small namespace-shape tests.
/// The signed-manifest fields only need to decode as a train; these tests
/// exercise object layout rather than installation authentication.
private func archiveBytes(objects: [(path: String, bytes: [UInt8])]) -> [UInt8] {
  var bytes = [UInt8](
    repeating: 0, count: trainPackageHeaderBytes + objects.count * trainPackageRecordBytes)
  bytes[0] = 0x54
  bytes[1] = 0x50
  bytes[2] = 0x4B
  bytes[3] = 0x31
  bytes[4] = 1
  bytes[8] = UInt8(objects.count)
  bytes[16] = 26
  bytes[17] = 11
  bytes[18] = 1
  var dataOffset: UInt64 = 0
  for objectIndex in objects.indices {
    let object = objects[objectIndex]
    let record = trainPackageHeaderBytes + objectIndex * trainPackageRecordBytes
    for index in 0..<8 {
      bytes[record + index] = UInt8((UInt64(object.bytes.count) >> UInt64(index * 8)) & 0xff)
      bytes[record + 40 + index] = UInt8((dataOffset >> UInt64(index * 8)) & 0xff)
    }
    let digest = sha256(object.bytes)
    for index in 0..<32 { bytes[record + 8 + index] = digest.byte(index) }
    let pathBytes = Array(object.path.utf8)
    bytes[record + 48] = UInt8(pathBytes.count)
    for index in pathBytes.indices { bytes[record + 50 + index] = pathBytes[index] }
    dataOffset += UInt64(object.bytes.count)
  }
  for object in objects { bytes += object.bytes }
  var packageHash = SHA256()
  bytes.withUnsafeBytes { packageHash.update($0) }
  let packageDigest = packageHash.finish()
  for index in 0..<32 { bytes.append(packageDigest.byte(index)) }
  return bytes
}

private func writeArchive(objects: [(path: String, bytes: [UInt8])]) throws -> String {
  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try Data(archiveBytes(objects: objects)).write(
    to: URL(fileURLWithPath: archive), options: .atomic)
  return archive
}

/// A minimal publication-shaped tree: the archive format does not authenticate
/// it, so plain objects stand in for signed ones.
private func makePublication(objectBytes: Int = 700_000) throws -> (URL, Digest256) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let targetRoot = sha256([UInt8]("system root".utf8))
  let manifest = try makeManifest(
    train: XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1)),
    targetRoot: targetRoot, deltaSize: UInt64(objectBytes))
  var image = [UInt8](repeating: 0, count: objectBytes)
  for index in 0..<objectBytes { image[index] = UInt8(truncatingIfNeeded: index &* 13 &+ 5) }
  try write(root, "TRAIN-A.MAN", manifest)
  try write(root, "TRAIN-A.SIG", [21, 22, 23, 24])
  try write(root, "TRAIN-B.MAN", manifest)
  try write(root, "TRAIN-B.SIG", [21, 22, 23, 24])
  try write(root, "BOOT-A.TIR", [UInt8](repeating: 1, count: 4096))
  try write(root, "BOOT-A.SIG", [11, 12, 13, 14])
  try write(root, "BOOT-B.TIR", [UInt8](repeating: 2, count: 4096))
  try write(root, "BOOT-B.SIG", [11, 12, 13, 14])
  try write(root, "IMAGE-A.TDL", image)
  try write(root, "IMAGE-B.TDL", image)
  return (root, targetRoot)
}

private func treeBytes(_ root: URL) throws -> [String: [UInt8]] {
  var result: [String: [UInt8]] = [:]
  guard let enumerator = FileManager.default.enumerator(atPath: root.path)
  else { throw FixtureFailure.invalid }
  while let relative = enumerator.nextObject() as? String {
    let url = root.appendingPathComponent(relative)
    var directory = ObjCBool(false)
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
      !directory.boolValue
    else { continue }
    result[relative] = FileManager.default.contents(atPath: url.path).map { [UInt8]($0) }
  }
  return result
}

final class TrainPackageArchiveTests: XCTestCase {
  func testRoundTripReproducesPublication() throws {
    let (root, targetRoot) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }

    let packed = try packTrainPublication(directory: root.path, output: archive)
    XCTAssertEqual(packed.systemRoot, targetRoot)
    XCTAssertEqual(packed.entries.count, 10)

    let verified = try verifyTrainPackage(path: archive)
    let archiveBytes = try XCTUnwrap(FileManager.default.contents(atPath: archive))
    let wholeDigest = sha256([UInt8](archiveBytes))
    XCTAssertEqual(packed.wholePackageDigest, wholeDigest)
    XCTAssertEqual(verified.wholePackageDigest, wholeDigest)
    XCTAssertNotEqual(packed.wholePackageDigest, packed.packageDigest)
    XCTAssertEqual(verified.packageDigest, packed.packageDigest)
    XCTAssertEqual(verified, packed)

    let extracted = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: extracted) }
    let extractedContents = try extractTrainPackage(path: archive, directory: extracted)
    XCTAssertEqual(try treeBytes(root), try treeBytes(URL(fileURLWithPath: extracted)))
    XCTAssertEqual(verified.extractedTreeDigest, .zero)
    XCTAssertNotEqual(extractedContents.extractedTreeDigest, .zero)

    let extractedAgain = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: extractedAgain) }
    let secondExtraction = try extractTrainPackage(path: archive, directory: extractedAgain)
    XCTAssertEqual(secondExtraction.extractedTreeDigest, extractedContents.extractedTreeDigest)
  }

  func testPackingIsReproducibleAcrossRunsAndDirectories() throws {
    let (first, _) = try makePublication()
    let (second, _) = try makePublication()
    defer {
      try? FileManager.default.removeItem(at: first)
      try? FileManager.default.removeItem(at: second)
    }
    let firstArchive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    let secondArchive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer {
      try? FileManager.default.removeItem(atPath: firstArchive)
      try? FileManager.default.removeItem(atPath: secondArchive)
    }

    let firstContents = try packTrainPublication(directory: first.path, output: firstArchive)
    let secondContents = try packTrainPublication(directory: second.path, output: secondArchive)
    XCTAssertEqual(firstContents.packageDigest, secondContents.packageDigest)
    XCTAssertEqual(
      FileManager.default.contents(atPath: firstArchive),
      FileManager.default.contents(atPath: secondArchive))
  }

  func testEntriesUseCanonicalSharedExtents() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)
    let paths = contents.entries.map { Array($0.path.utf8) }
    for index in 1..<paths.count {
      XCTAssertTrue(paths[index - 1].lexicographicallyPrecedes(paths[index]))
    }
    var offset: UInt64 = 0
    var extentOffsets: [String: UInt64] = [:]
    for entry in contents.entries {
      let key = "\(entry.size):" + (0..<32).map { String(entry.digest.byte($0)) }.joined(separator: ".")
      if let aliased = extentOffsets[key] {
        XCTAssertEqual(entry.dataOffset, aliased)
      } else {
        XCTAssertEqual(entry.dataOffset, offset)
        extentOffsets[key] = offset
        offset += entry.size
      }
    }
  }

  func testIdenticalSlotImagesAreStoredOnce() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)
    let imageA = try XCTUnwrap(contents.entries.first { $0.path == "IMAGE-A.TDL" })
    let imageB = try XCTUnwrap(contents.entries.first { $0.path == "IMAGE-B.TDL" })
    let logicalBytes = contents.entries.reduce(UInt64(0)) { $0 + $1.size }
    XCTAssertTrue(
      imageA.digest == imageB.digest && imageA.dataOffset == imageB.dataOffset
        && contents.packageBytes < logicalBytes)
  }

  func testEmptyObjectsShareAnExtentWithoutConsumingFollowingObjects() throws {
    let (root, _) = try makePublication(objectBytes: 128)
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root, "EMPTY-A", [])
    try write(root, "EMPTY-Z", [])
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    try verifyTrainPackage(path: archive)
    let extraction = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: extraction) }
    try extractTrainPackage(path: archive, directory: extraction)
    XCTAssertEqual(
      try treeBytes(root), try treeBytes(URL(fileURLWithPath: extraction)))
  }

  func testPackingRefusesADanglingSymbolicLinkAtOutput() throws {
    let (root, _) = try makePublication(objectBytes: 128)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try FileManager.default.createSymbolicLink(
      atPath: archive, withDestinationPath: archive + ".missing-target")

    XCTAssertThrowsError(try packTrainPublication(directory: root.path, output: archive)) {
      XCTAssertEqual($0 as? TrainPackageArchiveError, .outputConflict(archive))
    }
  }

  func testArchiveRejectsAFileUsedAsADirectoryComponent() throws {
    let archive = try writeArchive(objects: [("A", [1]), ("A/B", [2])])
    defer { try? FileManager.default.removeItem(atPath: archive) }

    XCTAssertThrowsError(try verifyTrainPackage(path: archive)) {
      XCTAssertEqual($0 as? TrainPackageArchiveError, .malformedArchive("namespace conflict"))
    }
  }

  func testExtractionNeverMergesHostNamespaceCollisions() throws {
    let probeRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: probeRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: probeRoot) }
    try Data([1]).write(to: probeRoot.appendingPathComponent("CASE-PROBE"))
    let hostCollapsesCase = FileManager.default.fileExists(
      atPath: probeRoot.appendingPathComponent("case-probe").path)

    let collisionCases: [(objects: [(path: String, bytes: [UInt8])], collidingPath: String)] = [
      ([(path: "A", bytes: [1]), (path: "a", bytes: [2])], "a"),
      ([(path: "A", bytes: [1]), (path: "a/B", bytes: [2])], "a"),
    ]
    for (objects, collidingPath) in collisionCases {
      let archive = try writeArchive(objects: objects)
      defer { try? FileManager.default.removeItem(atPath: archive) }
      try verifyTrainPackage(path: archive)
      let extraction = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString).path
      defer { try? FileManager.default.removeItem(atPath: extraction) }
      if hostCollapsesCase {
        XCTAssertThrowsError(try extractTrainPackage(path: archive, directory: extraction)) {
          XCTAssertEqual(
            $0 as? TrainPackageArchiveError, .unrepresentableObjectPath(collidingPath))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: extraction))
      } else {
        try extractTrainPackage(path: archive, directory: extraction)
        for object in objects {
          XCTAssertEqual(
            FileManager.default.contents(atPath: extraction + "/" + object.path), Data(object.bytes))
        }
      }
    }
  }

  func testFormatVersionOneArchivesRemainReadable() throws {
    let object = [UInt8]([31, 32, 33, 34])
    var bytes = [UInt8](repeating: 0, count: trainPackageHeaderBytes + trainPackageRecordBytes)
    bytes[0] = 0x54
    bytes[1] = 0x50
    bytes[2] = 0x4B
    bytes[3] = 0x31
    bytes[4] = 1
    bytes[8] = 1
    bytes[16] = 26
    bytes[17] = 11
    bytes[18] = 1
    let record = trainPackageHeaderBytes
    for index in 0..<8 { bytes[record + index] = UInt8((UInt64(object.count) >> UInt64(index * 8)) & 0xff) }
    let digest = sha256(object)
    for index in 0..<32 { bytes[record + 8 + index] = digest.byte(index) }
    bytes[record + 48] = 1
    bytes[record + 50] = 0x41
    bytes += object
    var packageHash = SHA256()
    bytes.withUnsafeBytes { packageHash.update($0) }
    let packageDigest = packageHash.finish()
    for index in 0..<32 { bytes.append(packageDigest.byte(index)) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try Data(bytes).write(to: URL(fileURLWithPath: archive), options: .atomic)

    let extraction = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: extraction) }
    try extractTrainPackage(path: archive, directory: extraction)
    XCTAssertEqual(FileManager.default.contents(atPath: extraction + "/A"), Data(object))
  }

  func testFormatVersionOnePackingStoresDuplicateObjectsIndependently() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(
      directory: root.path, output: archive, formatVersion: 1)
    try verifyTrainPackage(path: archive)
    let imageA = try XCTUnwrap(contents.entries.first { $0.path == "IMAGE-A.TDL" })
    let imageB = try XCTUnwrap(contents.entries.first { $0.path == "IMAGE-B.TDL" })
    XCTAssertTrue(
      trainPackageArchiveFormatVersion(path: archive) == 1
        && imageA.digest == imageB.digest && imageA.dataOffset != imageB.dataOffset)
  }

  func testNoncanonicalSharedExtentOffsetIsRejected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)
    let imageIndex = try XCTUnwrap(contents.entries.firstIndex { $0.path == "IMAGE-B.TDL" })
    let offsetPosition = trainPackageHeaderBytes + imageIndex * trainPackageRecordBytes + 40
    let copy = try corruptedCopy(archive) { bytes in
      bytes[offsetPosition] ^= 1
    }
    defer { try? FileManager.default.removeItem(atPath: copy) }
    XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
      XCTAssertEqual(
        error as? TrainPackageArchiveError,
        .malformedArchive("non-canonical data offsets"))
    }
  }

  func testNestedPublicationObjectUsesCanonicalSlashPath() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let editionObject = "FROM-" + String(repeating: "0", count: 64) + "/IMAGE-A.TDL"
    try write(root, editionObject, [31, 32, 33])

    let contents = try packTrainPublication(directory: root.path, output: archive)

    XCTAssertTrue(contents.entries.contains { $0.path == editionObject })
  }

  private func corruptedCopy(
    _ archive: String, mutate: (inout [UInt8]) -> Void
  ) throws -> String {
    guard var bytes = FileManager.default.contents(atPath: archive).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    mutate(&bytes)
    let copy = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    try Data(bytes).write(to: URL(fileURLWithPath: copy), options: .atomic)
    return copy
  }

  func testObjectTamperingIsDetected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)

    // Flip a byte inside the last object's data, past the index.
    let dataByte = Int(contents.packageBytes) - trainPackageTrailerBytes - 1
    let copy = try corruptedCopy(archive) { $0[dataByte] ^= 0xFF }
    defer { try? FileManager.default.removeItem(atPath: copy) }
    XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
      guard case TrainPackageArchiveError.packageDigestMismatch = error else {
        return XCTFail("expected packageDigestMismatch, got \(error)")
      }
    }
  }

  func testObjectDigestTamperingWithRewrittenTrailerIsDetected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)

    // An attacker who rewrites the object and recomputes the trailer still
    // fails the object's own indexed digest.
    let objectStart = trainPackageHeaderBytes + contents.entries.count * trainPackageRecordBytes
    let copy = try corruptedCopy(archive) { bytes in
      bytes[objectStart] ^= 0xFF
      var hash = SHA256()
      bytes[0..<bytes.count - trainPackageTrailerBytes].withUnsafeBytes { hash.update($0) }
      let digest = hash.finish()
      for index in 0..<32 { bytes[bytes.count - 32 + index] = digest.byte(index) }
    }
    defer { try? FileManager.default.removeItem(atPath: copy) }
    XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
      guard case TrainPackageArchiveError.objectDigestMismatch = error else {
        return XCTFail("expected objectDigestMismatch, got \(error)")
      }
    }
  }

  func testTruncatedArchiveIsRejected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let copy = try corruptedCopy(archive) { $0 = Array($0.dropLast(100)) }
    defer { try? FileManager.default.removeItem(atPath: copy) }
    XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
      guard case TrainPackageArchiveError.malformedArchive = error else {
        return XCTFail("expected malformedArchive, got \(error)")
      }
    }
  }

  func testReservedHeaderPaddingIsRejected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)

    // The fixed header layout reserves bytes 19...23 as zero padding. An
    // attacker who sets one and recomputes the trailer still holds nothing:
    // the archive is not the canonical output of this packaging.
    for offset in 19...23 {
      let copy = try corruptedCopy(archive) { bytes in
        bytes[offset] = 1
        var hash = SHA256()
        bytes[0..<bytes.count - trainPackageTrailerBytes].withUnsafeBytes { hash.update($0) }
        let digest = hash.finish()
        for index in 0..<32 { bytes[bytes.count - 32 + index] = digest.byte(index) }
      }
      defer { try? FileManager.default.removeItem(atPath: copy) }
      XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
        guard case TrainPackageArchiveError.malformedArchive = error else {
          return XCTFail("expected malformedArchive, got \(error)")
        }
      }
    }
  }

  func testOverflowingIndexedObjectSizeIsRejected() throws {
    var bytes = [UInt8](
      repeating: 0,
      count: trainPackageHeaderBytes + trainPackageRecordBytes + trainPackageTrailerBytes)
    bytes[0] = 0x54
    bytes[1] = 0x50
    bytes[2] = 0x4B
    bytes[3] = 0x31
    bytes[4] = 1
    bytes[8] = 1
    bytes[16] = 26
    bytes[17] = 11
    bytes[18] = 1
    let record = trainPackageHeaderBytes
    for index in 0..<8 { bytes[record + index] = 0xFF }
    bytes[record + 48] = 1
    bytes[record + 50] = 0x41
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try Data(bytes).write(to: URL(fileURLWithPath: archive), options: .atomic)
    XCTAssertThrowsError(try verifyTrainPackage(path: archive)) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .malformedArchive("size"))
    }
  }

  func testPartialObjectRefusesPacking() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root, "IMAGE-A.TDL.partial", [1])
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    XCTAssertThrowsError(try packTrainPublication(directory: root.path, output: archive)) { error in
      guard case TrainPackageArchiveError.partialObject = error else {
        return XCTFail("expected partialObject, got \(error)")
      }
    }
  }

  func testNonPublicationRefusesPacking() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root, "random.bin", [1, 2, 3])
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    XCTAssertThrowsError(try packTrainPublication(directory: root.path, output: archive)) { error in
      guard case TrainPackageArchiveError.notPublication = error else {
        return XCTFail("expected notPublication, got \(error)")
      }
    }
  }

  func testTraversalEntryIsRejected() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let contents = try packTrainPublication(directory: root.path, output: archive)

    // Rewrite the first record's path to a traversal sequence and fix the
    // trailer, proving the reader validates paths independently of the digest.
    let copy = try corruptedCopy(archive) { bytes in
      var record = [UInt8](repeating: 0, count: trainPackageRecordBytes)
      let replacement = Array("..//TRAIN-A".utf8)
      let count = replacement.count
      for index in 0..<trainPackageRecordBytes { record[index] = bytes[trainPackageHeaderBytes + index] }
      for index in 0..<2 { record[48 + index] = UInt8((count >> (index * 8)) & 0xFF) }
      for index in 0..<trainPackagePathCapacity { record[50 + index] = 0 }
      for index in 0..<count { record[50 + index] = replacement[index] }
      for index in 0..<trainPackageRecordBytes {
        bytes[trainPackageHeaderBytes + index] = record[index]
      }
      var hash = SHA256()
      bytes[0..<bytes.count - trainPackageTrailerBytes].withUnsafeBytes { hash.update($0) }
      let digest = hash.finish()
      for index in 0..<32 { bytes[bytes.count - 32 + index] = digest.byte(index) }
    }
    defer { try? FileManager.default.removeItem(atPath: copy) }
    XCTAssertThrowsError(try verifyTrainPackage(path: copy)) { error in
      guard case TrainPackageArchiveError.malformedArchive = error else {
        return XCTFail("expected malformedArchive, got \(error)")
      }
    }
  }

  func testPackingRefusesExistingOutputWithoutReplacingIt() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try Data([77, 78, 79]).write(to: URL(fileURLWithPath: archive))
    XCTAssertThrowsError(try packTrainPublication(directory: root.path, output: archive)) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .outputConflict(archive))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: archive), Data([77, 78, 79]))
  }

  func testObjectCopyRejectsBytesDifferentFromIndexedDigest() throws {
    let input = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer {
      try? FileManager.default.removeItem(atPath: input)
      try? FileManager.default.removeItem(atPath: output)
    }
    try Data([1, 2, 3]).write(to: URL(fileURLWithPath: input))
    _ = FileManager.default.createFile(atPath: output, contents: nil)
    let source = try FileHandle(forReadingFrom: URL(fileURLWithPath: input))
    let destination = try FileHandle(forWritingTo: URL(fileURLWithPath: output))
    defer {
      try? source.close()
      try? destination.close()
    }
    var packageHash = SHA256()
    let entry = TrainPackageEntry(
      path: "IMAGE-A.TDL", size: 3, digest: sha256([9, 9, 9]), dataOffset: 0)
    XCTAssertThrowsError(
      try copyPublicationObject(
        source: source, output: destination, entry: entry, packageHash: &packageHash)
    ) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .objectChanged("IMAGE-A.TDL"))
    }
  }

  func testObjectCopyRejectsGrowthPastIndexedSize() throws {
    let input = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer {
      try? FileManager.default.removeItem(atPath: input)
      try? FileManager.default.removeItem(atPath: output)
    }
    try Data([1, 2, 3]).write(to: URL(fileURLWithPath: input))
    _ = FileManager.default.createFile(atPath: output, contents: nil)
    let source = try FileHandle(forReadingFrom: URL(fileURLWithPath: input))
    let destination = try FileHandle(forWritingTo: URL(fileURLWithPath: output))
    defer {
      try? source.close()
      try? destination.close()
    }
    var packageHash = SHA256()
    let entry = TrainPackageEntry(
      path: "IMAGE-A.TDL", size: 2, digest: sha256([1, 2]), dataOffset: 0)
    XCTAssertThrowsError(
      try copyPublicationObject(
        source: source, output: destination, entry: entry, packageHash: &packageHash)
    ) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .objectChanged("IMAGE-A.TDL"))
    }
  }

  func testVerificationRereadsTheHeaderItAuthenticates() throws {
    let (root, _) = try makePublication(objectBytes: 4096)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    XCTAssertThrowsError(
      try verifyTrainPackage(path: archive, beforeVerificationRead: {
        guard let handle = FileHandle(forUpdatingAtPath: archive) else {
          throw FixtureFailure.invalid
        }
        defer { try? handle.close() }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data([0]))
      })
    ) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .archiveChanged("header"))
    }
  }

  func testVerificationRereadsTheIndexItAuthenticates() throws {
    let (root, _) = try makePublication(objectBytes: 4096)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    XCTAssertThrowsError(
      try verifyTrainPackage(path: archive, beforeVerificationRead: {
        guard let handle = FileHandle(forUpdatingAtPath: archive) else {
          throw FixtureFailure.invalid
        }
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(trainPackageHeaderBytes))
        try handle.write(contentsOf: Data([0xFF]))
      })
    ) { error in
      XCTAssertEqual(error as? TrainPackageArchiveError, .archiveChanged("index"))
    }
  }

  func testExtractionRefusesExistingDirectory() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    XCTAssertThrowsError(try extractTrainPackage(path: archive, directory: root.path)) { error in
      guard case TrainPackageArchiveError.extractionConflict = error else {
        return XCTFail("expected extractionConflict, got \(error)")
      }
    }
  }

  func testAtomicTreeSynchronizesChildrenBeforeParents() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let child = root.appendingPathComponent("child", isDirectory: true)
    let object = child.appendingPathComponent("object", isDirectory: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: object)
    var order: [String] = []
    let synchronized = synchronizeAtomicTree(at: root) { url, _ in
      order.append(url.standardizedFileURL.path)
      return true
    }
    let objectIndex = try XCTUnwrap(order.firstIndex(of: object.standardizedFileURL.path))
    let childIndex = try XCTUnwrap(order.firstIndex(of: child.standardizedFileURL.path))
    let rootIndex = try XCTUnwrap(order.firstIndex(of: root.standardizedFileURL.path))
    XCTAssertTrue(synchronized && objectIndex < childIndex && childIndex < rootIndex)
  }

  func testLargePublicationPackingThroughput() throws {
    let (root, _) = try makePublication(objectBytes: 4 * 1024 * 1024)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    let started = Date()
    let contents = try packTrainPublication(directory: root.path, output: archive)
    let packed = Date().timeIntervalSince(started)
    let verifiedStart = Date()
    try verifyTrainPackage(path: archive)
    let verified = Date().timeIntervalSince(verifiedStart)
    let megabytes = Double(contents.packageBytes) / (1024 * 1024)
    print(
      "train package benchmark: packed \(megabytes) MB in \(packed)s, verified in \(verified)s")
    XCTAssertEqual(contents.entries.count, 10)
  }
}
