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

private final class ArchiveFixtureAuthority: TrainPackageAuthority {
  var targetRoot: Digest256
  var kernelDigest: Digest256
  var securityVersion: UInt64
  var bootSetCalls = 0

  init(targetRoot: Digest256, kernelDigest: Digest256, securityVersion: UInt64) {
    self.targetRoot = targetRoot
    self.kernelDigest = kernelDigest
    self.securityVersion = securityVersion
  }

  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims? {
    bootSetCalls += 1
    let slot: BootSlot = bootSetCalls == 1 ? .a : .b
    return BootSetClaims(
      securityVersion: securityVersion, systemRoot: targetRoot, slot: slot,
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
  kernelDigest: Digest256, systemCallTable: Digest256, baseRoot: Digest256,
  targetRoot: Digest256, deltaSize: UInt64, deltaDigest: Digest256
) throws -> [UInt8] {
  let window = TrainWindow(first: train)
  let manifest = TrainManifest(
    window: window, slot: slot, kernelChanged: true, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
    bootSetDigest: sha256(bootSet), bootSetSignatureSize: UInt64(bootSignature.count),
    bootSetSignatureDigest: sha256(bootSignature), kernelDigest: kernelDigest,
    systemCallTable: systemCallTable, baseRoot: baseRoot, targetRoot: targetRoot,
    deltaSize: deltaSize, deltaDigest: deltaDigest)
  guard let manifest else { throw FixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  let wrote = record.withUnsafeMutableBytes { manifest.encode(into: $0) }
  guard wrote else { throw FixtureFailure.invalid }
  return record
}

private struct PackageFixture {
  var publication: URL
  var archive: String
  var authority: ArchiveFixtureAuthority
  var targetRoot: Digest256
  var wholeImageBytes: UInt64
}

/// A publication that passes full validation, packed into one archive: the
/// end-to-end artifact release automation ships.
private func preparePackage() throws -> PackageFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let second = [UInt8](repeating: 0, count: systemSectorBytes)
  var head = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
  let targetRoot = sha256(head)
  let wholeDelta = try makeDelta(
    baseRoot: .zero, baseTail: 2, targetRoot: targetRoot, targetHead: 3, targetTail: 4,
    sectors: [2: second, 3: head])

  let bootA = try makeBootSet(slot: "A", targetRoot: targetRoot)
  let bootB = try makeBootSet(slot: "B", targetRoot: targetRoot)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = try XCTUnwrap(bootA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let systemCallTable = sha256([9])

  try write(root, "BOOT-A.TIR", bootA)
  try write(root, "BOOT-B.TIR", bootB)
  try write(root, "BOOT-A.SIG", bootSignature)
  try write(root, "BOOT-B.SIG", bootSignature)
  try write(root, "IMAGE-A.TDL", wholeDelta)
  try write(root, "IMAGE-B.TDL", wholeDelta)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let bootSet = slot == .a ? bootA : bootB
    let manifest = try makeManifest(
      train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
      kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: .zero,
      targetRoot: targetRoot, deltaSize: UInt64(wholeDelta.count), deltaDigest: sha256(wholeDelta))
    try write(root, "TRAIN-\(letter).MAN", manifest)
    try write(root, "TRAIN-\(letter).SIG", manifestSignature)
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  return PackageFixture(
    publication: root, archive: archive,
    authority: ArchiveFixtureAuthority(
      targetRoot: targetRoot, kernelDigest: kernelDigest, securityVersion: 7),
    targetRoot: targetRoot, wholeImageBytes: UInt64(wholeDelta.count))
}

private func freshAuthority(_ fixture: PackageFixture) -> ArchiveFixtureAuthority {
  ArchiveFixtureAuthority(
    targetRoot: fixture.targetRoot, kernelDigest: fixture.authority.kernelDigest,
    securityVersion: fixture.authority.securityVersion)
}

private func hex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

private func addDeltaEdition(
  publication root: URL, baseRoot: Digest256, targetRoot: Digest256,
  kernelDigest: Digest256, systemCallTable: Digest256
) throws {
  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let second = [UInt8](repeating: 0, count: systemSectorBytes)
  var head = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
  let delta = try makeDelta(
    baseRoot: baseRoot, baseTail: 3, targetRoot: targetRoot, targetHead: 4, targetTail: 5,
    sectors: [3: second, 4: head])
  let prefix = "FROM-\(hex(baseRoot))/"
  guard
    let bootAData = FileManager.default.contents(
      atPath: root.appendingPathComponent("BOOT-A.TIR").path),
    let bootBData = FileManager.default.contents(
      atPath: root.appendingPathComponent("BOOT-B.TIR").path),
    let bootSignatureData = FileManager.default.contents(
      atPath: root.appendingPathComponent("BOOT-A.SIG").path)
  else { throw FixtureFailure.invalid }
  let bootA = [UInt8](bootAData)
  let bootB = [UInt8](bootBData)
  let bootSignature = [UInt8](bootSignatureData)
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  try write(root, prefix + "IMAGE-A.TDL", delta)
  try write(root, prefix + "IMAGE-B.TDL", delta)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let manifest = try makeManifest(
      train: train, slot: slot, bootSet: slot == .a ? bootA : bootB,
      bootSignature: bootSignature, kernelDigest: kernelDigest,
      systemCallTable: systemCallTable, baseRoot: baseRoot, targetRoot: targetRoot,
      deltaSize: UInt64(delta.count), deltaDigest: sha256(delta))
    try write(root, prefix + "TRAIN-\(letter).MAN", manifest)
    try write(root, prefix + "TRAIN-\(letter).SIG", manifestSignature)
  }
}

private func regularFileBytes(_ root: URL) throws -> UInt64 {
  guard let enumerator = FileManager.default.enumerator(
    at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
  else { throw FixtureFailure.invalid }
  var total: UInt64 = 0
  for case let url as URL in enumerator {
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true else { continue }
    total += UInt64(values.fileSize ?? 0)
  }
  return total
}

private func remove(_ fixture: PackageFixture) {
  try? FileManager.default.removeItem(at: fixture.publication)
  try? FileManager.default.removeItem(atPath: fixture.archive)
}

final class PackageValidationTests: XCTestCase {
  func testAValidPackageAuthenticatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let report = try validateTrainPackage(path: fixture.archive, authority: fixture.authority)
    XCTAssertEqual(report.systemRoot, fixture.targetRoot)
    XCTAssertEqual(report.wholeImageBytes, fixture.wholeImageBytes)
    XCTAssertEqual(report.securityVersion, 7)
    XCTAssertTrue(report.deltaBases.isEmpty)
  }

  func testATamperedArchiveNeverReachesPublicationValidation() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: fixture.archive))
    // Flip one byte late in the data section: past the header and index,
    // inside the image objects.
    let offset = bytes.count - 100
    bytes[offset] ^= 0xFF
    try Data(bytes).write(to: URL(fileURLWithPath: fixture.archive))
    let calls = fixture.authority.bootSetCalls
    XCTAssertThrowsError(
      try validateTrainPackage(path: fixture.archive, authority: fixture.authority)
    ) { error in
      guard error is TrainPackageArchiveError else {
        return XCTFail("expected an archive error, got \(error)")
      }
    }
    XCTAssertEqual(fixture.authority.bootSetCalls, calls)
  }

  func testASecurityFloorAboveTheTrainIsRejectedThroughTheArchive() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    XCTAssertThrowsError(
      try validateTrainPackage(
        path: fixture.archive, authority: fixture.authority, securityFloor: 8)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError,
        .bootSetMismatch("security version is below the floor"))
    }
  }

  func testPublicationValidationEstablishesOneStableExactTreeBinding() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let first = try validateTrainPublication(
      directory: fixture.publication, authority: freshAuthority(fixture))
    let second = try validateTrainPublication(
      directory: fixture.publication, authority: freshAuthority(fixture))
    let firstTree = try XCTUnwrap(first.tree)
    XCTAssertEqual(firstTree, try XCTUnwrap(second.tree))
    XCTAssertEqual(firstTree.bytes, try regularFileBytes(fixture.publication))
    let options = TrainPublicationValidationOptions(
      trustedRoots: [TrustedSigningRoot(der: [1, 2, 3], signerClass: .tesseraRelease)],
      trust: .certified, bootDrivers: ["drivers/nvme"], revocations: nil,
      now: 1_800_000_000, securityFloor: 0)
    let firstEvidence = try makeTrainPublicationValidationEvidence(
      report: first, options: options)
    let secondEvidence = try makeTrainPublicationValidationEvidence(
      report: second, options: options)
    XCTAssertEqual(firstEvidence.operation, .trainPublication)
    XCTAssertEqual(firstEvidence.subject.bytes, firstTree.bytes)
    XCTAssertEqual(firstEvidence.subject.digest, firstTree.digest)
    XCTAssertEqual(secondEvidence, firstEvidence)

    let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: copy) }
    try FileManager.default.copyItem(at: fixture.publication, to: copy)
    let copied = try validateTrainPublication(
      directory: copy, authority: freshAuthority(fixture))
    XCTAssertEqual(try XCTUnwrap(copied.tree), firstTree)
  }

  func testPublicationEvidenceNeverSurvivesAChangedAuthenticatedObject() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let report = try validateTrainPublication(
      directory: fixture.publication, authority: freshAuthority(fixture))
    XCTAssertNotNil(report.tree)

    let signature = fixture.publication.appendingPathComponent("TRAIN-A.SIG")
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: signature.path))
    bytes[0] ^= 0x80
    try Data(bytes).write(to: signature)
    XCTAssertThrowsError(
      try validateTrainPublication(
        directory: fixture.publication, authority: freshAuthority(fixture))
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .manifestSignature("TRAIN-A.SIG"))
    }
  }

  func testPublicationTreeEvidencePopulationReachesTheSignedDeltaBound() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let systemCallTable = sha256([9])
    for index in 0..<trainPublicationMaximumDeltaEditions {
      try addDeltaEdition(
        publication: fixture.publication, baseRoot: sha256([UInt8(index), 77]),
        targetRoot: fixture.targetRoot, kernelDigest: fixture.authority.kernelDigest,
        systemCallTable: systemCallTable)
    }
    let started = ContinuousClock.now
    let report = try validateTrainPublication(
      directory: fixture.publication, authority: freshAuthority(fixture))
    let elapsed = ContinuousClock.now - started
    XCTAssertEqual(report.deltaBases.count, trainPublicationMaximumDeltaEditions)
    let tree = try XCTUnwrap(report.tree)
    XCTAssertEqual(tree.bytes, try regularFileBytes(fixture.publication))
    print("maximum-edition publication validation: \(report.deltaBases.count) delta editions in \(elapsed)")
  }

  func testAnArchiveOfAnIncompletePublicationNeverAuthenticates() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    // The archive format carries objects without authenticating the layout,
    // so a publication missing one slot image still packs. End-to-end
    // validation is the gate that keeps such an artifact from distribution.
    try FileManager.default.removeItem(
      at: fixture.publication.appendingPathComponent("IMAGE-B.TDL"))
    let repacked = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: repacked) }
    try packTrainPublication(directory: fixture.publication.path, output: repacked)
    XCTAssertThrowsError(
      try validateTrainPackage(path: repacked, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .missingObject("IMAGE-B.TDL"))
    }
  }
}
