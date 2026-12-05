import Foundation
import TarbootSet
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

private enum FixtureFailure: Error {
  case invalid
}

private final class RecoveryFixtureAuthority: TrainPackageAuthority {
  var targetRoot: Digest256
  var kernelDigest: Digest256
  var securityVersion: UInt64

  init(targetRoot: Digest256, kernelDigest: Digest256, securityVersion: UInt64) {
    self.targetRoot = targetRoot
    self.kernelDigest = kernelDigest
    self.securityVersion = securityVersion
  }

  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims? {
    let text = String(decoding: archive, as: UTF8.self)
    return BootSetClaims(
      securityVersion: securityVersion, systemRoot: targetRoot,
      slot: text.contains("\"slot\":\"B\"") ? .b : .a,
      kernel: kernelDigest, kernelOptions: 0, debugImage: false)
  }

  func manifestAuthentic(
    manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    signature.count != 0 && signature[0] != 0
  }

  func kernelImageSigned(
    kernel: UnsafeRawBufferPointer, archive: UnsafeRawBufferPointer,
    signature: UnsafeRawBufferPointer
  ) -> Bool {
    kernel.count != 0 && kernel[0] != 0
  }
}

private func sha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func digestBytes(_ digest: Digest256) -> [UInt8] {
  (0..<32).map { digest.byte($0) }
}

private func patternedSector(_ sector: UInt64, head: Bool = false) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes {
    bytes[index] = UInt8(
      truncatingIfNeeded: index * 31 + Int(truncatingIfNeeded: sector) * 17 + (head ? 7 : 0))
  }
  return bytes
}

private func makeDelta(
  baseRoot: Digest256, baseTail: UInt64, targetRoot: Digest256, targetHead: UInt64,
  targetTail: UInt64, sectors: [UInt64: [UInt8]]
) throws -> [UInt8] {
  let extent = SystemDeltaExtent(
    baseRoot: baseRoot, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail)
  var header = [UInt8](repeating: 0, count: systemDeltaHeaderBytes)
  let wrote = header.withUnsafeMutableBytes { extent.writeHeader(into: $0) }
  guard wrote else { throw FixtureFailure.invalid }
  var output = header
  var sector = baseTail
  while sector < targetTail {
    guard let bytes = sectors[sector], bytes.count == systemSectorBytes else {
      throw FixtureFailure.invalid
    }
    output += bytes
    sector += 1
  }
  return output
}

private func makeWholeImage(sectorCount: UInt64) throws -> (bytes: [UInt8], root: Digest256) {
  let baseTail: UInt64 = 2
  let targetTail = baseTail + sectorCount
  let targetHead = targetTail - 1
  let head = patternedSector(targetHead, head: true)
  let targetRoot = sha256(head)
  var sectors: [UInt64: [UInt8]] = [:]
  var sector = baseTail
  while sector < targetTail {
    sectors[sector] = sector == targetHead ? head : patternedSector(sector)
    sector += 1
  }
  let bytes = try makeDelta(
    baseRoot: .zero, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail, sectors: sectors)
  return (bytes, targetRoot)
}

private func makeBootSet(slot: String, targetRoot: Digest256) throws -> [UInt8] {
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":7,\"slot\":\"\(slot)\"}".utf8)
  return try packBootSetArchive([
    BootSetMember(path: "kernel", bytes: [1, 2, 3, 4]),
    BootSetMember(path: "boot.json", bytes: configuration),
    BootSetMember(path: "tessera.init", bytes: [2]),
    BootSetMember(path: "devicekit.manager", bytes: [3]),
    BootSetMember(path: "LibTessera", bytes: [4]),
    BootSetMember(path: "system.trfs.root", bytes: digestBytes(targetRoot)),
    BootSetMember(path: "drivers/nvme", bytes: [5]),
  ])
}

private func write(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
  let url = root.appendingPathComponent(path)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(bytes).write(to: url, options: .atomic)
}

private func makeManifest(
  train: TarwinTrainVersion, slot: BootSlot, bootSet: [UInt8], bootSignature: [UInt8],
  kernelDigest: Digest256, systemCallTable: Digest256, targetRoot: Digest256,
  deltaSize: UInt64, deltaDigest: Digest256
) throws -> [UInt8] {
  let window = TrainWindow(first: train)
  let manifest = TrainManifest(
    window: window, slot: slot, kernelChanged: true, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
    bootSetDigest: sha256(bootSet), bootSetSignatureSize: UInt64(bootSignature.count),
    bootSetSignatureDigest: sha256(bootSignature), kernelDigest: kernelDigest,
    systemCallTable: systemCallTable, baseRoot: .zero, targetRoot: targetRoot,
    deltaSize: deltaSize, deltaDigest: deltaDigest)
  guard let manifest else { throw FixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  let wrote = record.withUnsafeMutableBytes { manifest.encode(into: $0) }
  guard wrote else { throw FixtureFailure.invalid }
  return record
}

private struct RecoveryPackageFixture {
  var publication: URL
  var archive: String
  var authority: RecoveryFixtureAuthority
  var targetRoot: Digest256
  var wholeImageBytes: UInt64
}

private func preparePackage(imageSectors: UInt64 = 2) throws -> RecoveryPackageFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let wholeDelta = try makeWholeImage(sectorCount: imageSectors)
  let bootA = try makeBootSet(slot: "A", targetRoot: wholeDelta.root)
  let bootB = try makeBootSet(slot: "B", targetRoot: wholeDelta.root)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = try XCTUnwrap(bootA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let systemCallTable = sha256([9])

  try write(root, "BOOT-A.TIR", bootA)
  try write(root, "BOOT-B.TIR", bootB)
  try write(root, "BOOT-A.SIG", bootSignature)
  try write(root, "BOOT-B.SIG", bootSignature)
  try write(root, "IMAGE-A.TDL", wholeDelta.bytes)
  try write(root, "IMAGE-B.TDL", wholeDelta.bytes)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let bootSet = slot == .a ? bootA : bootB
    let manifest = try makeManifest(
      train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
      kernelDigest: kernelDigest, systemCallTable: systemCallTable,
      targetRoot: wholeDelta.root, deltaSize: UInt64(wholeDelta.bytes.count),
      deltaDigest: sha256(wholeDelta.bytes))
    try write(root, "TRAIN-\(letter).MAN", manifest)
    try write(root, "TRAIN-\(letter).SIG", manifestSignature)
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  return RecoveryPackageFixture(
    publication: root, archive: archive,
    authority: RecoveryFixtureAuthority(
      targetRoot: wholeDelta.root, kernelDigest: kernelDigest, securityVersion: 7),
    targetRoot: wholeDelta.root, wholeImageBytes: UInt64(wholeDelta.bytes.count))
}

private func remove(_ fixture: RecoveryPackageFixture) {
  try? FileManager.default.removeItem(at: fixture.publication)
  try? FileManager.default.removeItem(atPath: fixture.archive)
}

private func temporaryMediaRoot() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
    .appendingPathComponent("media", isDirectory: true)
}

private func trainDirectory(_ media: URL) -> URL {
  media.appendingPathComponent("EFI/TARWIN/TRAIN", isDirectory: true)
}

final class RecoveryMediaTests: XCTestCase {
  func testStagingWritesTheExactAuthenticatedCarriedMediaLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    let report = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)
    XCTAssertEqual(report.systemRoot, fixture.targetRoot)

    let train = trainDirectory(output)
    let names = try FileManager.default.contentsOfDirectory(atPath: train.path)
    XCTAssertEqual(Set(names), Set(trainRecoveryMediaObjectNames))
    XCTAssertEqual(names.count, trainRecoveryMediaObjectNames.count)
    for name in trainRecoveryMediaObjectNames {
      XCTAssertEqual(
        FileManager.default.contents(atPath: fixture.publication.appendingPathComponent(name).path),
        FileManager.default.contents(atPath: train.appendingPathComponent(name).path),
        name)
    }
  }

  func testStagedMediaValidatesAndMacOSMetadataIsTolerated() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)

    let train = trainDirectory(output)
    try Data([1, 2, 3]).write(to: train.appendingPathComponent(".DS_Store"))
    try Data([4, 5]).write(to: train.appendingPathComponent("._TRAIN-A.MAN"))
    let report = try validateTrainRecoveryMedia(
      package: fixture.archive, media: output.path, authority: fixture.authority)
    XCTAssertEqual(report.wholeImageBytes, fixture.wholeImageBytes)
  }

  func testAForeignObjectInTheTrainDirectoryIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)
    try Data([9]).write(to: trainDirectory(output).appendingPathComponent("EXTRA.BIN"))

    XCTAssertThrowsError(
      try validateTrainRecoveryMedia(
        package: fixture.archive, media: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .unexpectedObject("EFI/TARWIN/TRAIN/EXTRA.BIN"))
    }
  }

  func testATamperedMediaObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)

    let object = trainDirectory(output).appendingPathComponent("BOOT-A.TIR")
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: object.path))
    bytes[0] ^= 0xFF
    try Data(bytes).write(to: object)
    XCTAssertThrowsError(
      try validateTrainRecoveryMedia(
        package: fixture.archive, media: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .objectMismatch("EFI/TARWIN/TRAIN/BOOT-A.TIR"))
    }
  }

  func testAMissingMediaObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)
    try FileManager.default.removeItem(
      at: trainDirectory(output).appendingPathComponent("IMAGE-B.TDL"))

    XCTAssertThrowsError(
      try validateTrainRecoveryMedia(
        package: fixture.archive, media: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .missingObject("EFI/TARWIN/TRAIN/IMAGE-B.TDL"))
    }
  }

  func testAnObjectPastTheFATFileSizeLimitIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)

    let object = trainDirectory(output).appendingPathComponent("IMAGE-A.TDL")
    try FileManager.default.removeItem(at: object)
    XCTAssertTrue(FileManager.default.createFile(atPath: object.path, contents: nil))
    let handle = try FileHandle(forWritingTo: object)
    try handle.seek(toOffset: trainRecoveryMediaMaximumFileBytes)
    try handle.write(contentsOf: Data([0]))
    try handle.close()

    XCTAssertThrowsError(
      try validateTrainRecoveryMedia(
        package: fixture.archive, media: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .objectTooLarge("EFI/TARWIN/TRAIN/IMAGE-A.TDL"))
    }
  }

  func testStagingRefusesToOverwriteAnExistingMediaRoot() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    XCTAssertThrowsError(
      try stageTrainRecoveryMedia(
        package: fixture.archive, output: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainRecoveryMediaError, .outputConflict(output.path))
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
  }

  func testAnUnauthenticatedArchiveStagesNoMediaOutput() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: fixture.archive))
    bytes[bytes.count - 100] ^= 0xFF
    try Data(bytes).write(to: URL(fileURLWithPath: fixture.archive))
    let output = temporaryMediaRoot()
    let parent = output.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: parent) }

    XCTAssertThrowsError(
      try stageTrainRecoveryMedia(
        package: fixture.archive, output: output.path, authority: fixture.authority)
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    if let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) {
      XCTAssertEqual(names.filter { $0.hasPrefix("media.partial-") }, [])
    }
  }

  func testRecoveryMediaStagingBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 1024)
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    let start = Date()
    let report = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)
    let elapsed = Date().timeIntervalSince(start)
    let megabytes = Double(report.wholeImageBytes * 2) / (1024 * 1024)
    print(
      "recovery media staging benchmark: staged \(megabytes) MB of slot objects "
        + "from a \(report.wholeImageBytes)-byte whole image in \(elapsed)s "
        + "(\(megabytes / elapsed) MB/s)")
    let names = try FileManager.default.contentsOfDirectory(atPath: trainDirectory(output).path)
    XCTAssertEqual(Set(names), Set(trainRecoveryMediaObjectNames))
  }
}
