import Foundation
import TarbootSet
import TarwinBoot
import TarwinFAT
import TarwinImage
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

private func fileSHA256(_ url: URL) throws -> Digest256 {
  let handle = try XCTUnwrap(FileHandle(forReadingAtPath: url.path))
  defer { try? handle.close() }
  var hash = SHA256()
  while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
    bytes.withUnsafeBytes { hash.update($0) }
  }
  return hash.finish()
}

private let testUDIFTrailerBytes = 512
private let testUDIFChecksumFieldBytes = 136

private let testUDIFCRC32Table: [UInt32] = (0..<256).map { seed in
  var crc = UInt32(seed)
  for _ in 0..<8 {
    crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
  }
  return crc
}

private func testCRC32(_ bytes: UnsafeRawBufferPointer, state initial: UInt32 = 0xffff_ffff) -> UInt32 {
  var state = initial
  for byte in bytes {
    state = testUDIFCRC32Table[Int((state ^ UInt32(byte)) & 0xff)] ^ (state >> 8)
  }
  return state
}

private func testCRC32Finish(_ state: UInt32) -> UInt32 { ~state }

private func testCRC32(_ bytes: [UInt8]) -> UInt32 {
  testCRC32Finish(bytes.withUnsafeBytes { testCRC32($0) })
}

private func putTestBigWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count {
    bytes[offset + index] = UInt8((value >> UInt64((count - index - 1) * 8)) & 0xff)
  }
}

private func testBigWord(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value = (value << 8) | UInt64(bytes[offset + index]) }
  return value
}

private func testUDIFChecksumBytes(_ crc: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: testUDIFChecksumFieldBytes)
  putTestBigWord(&bytes, at: 0, value: 2, count: 4)
  putTestBigWord(&bytes, at: 4, value: 32, count: 4)
  putTestBigWord(&bytes, at: 8, value: UInt64(crc), count: 4)
  return bytes
}

private func testUDIFBlockTable(sectorCount: UInt64, mediaBytes: UInt64, crc: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 284)
  bytes[0] = 0x6d
  bytes[1] = 0x69
  bytes[2] = 0x73
  bytes[3] = 0x68
  putTestBigWord(&bytes, at: 4, value: 1, count: 4)
  putTestBigWord(&bytes, at: 16, value: sectorCount, count: 8)
  bytes.replaceSubrange(64..<200, with: testUDIFChecksumBytes(crc))
  putTestBigWord(&bytes, at: 200, value: 2, count: 4)
  putTestBigWord(&bytes, at: 204, value: 1, count: 4)
  putTestBigWord(&bytes, at: 208, value: 13, count: 4)
  putTestBigWord(&bytes, at: 220, value: sectorCount, count: 8)
  putTestBigWord(&bytes, at: 236, value: mediaBytes, count: 8)
  putTestBigWord(&bytes, at: 244, value: 0xffff_ffff, count: 4)
  putTestBigWord(&bytes, at: 252, value: sectorCount, count: 8)
  putTestBigWord(&bytes, at: 268, value: mediaBytes, count: 8)
  return bytes
}

private func testUDIFXML(sectorCount: UInt64, mediaBytes: UInt64, crc: UInt32) -> [UInt8] {
  let table = testUDIFBlockTable(sectorCount: sectorCount, mediaBytes: mediaBytes, crc: crc)
  let unwrapped = Data(table).base64EncodedString()
  var encodedLines: [String] = []
  var encodedPosition = unwrapped.startIndex
  while encodedPosition < unwrapped.endIndex {
    let end = unwrapped.index(encodedPosition, offsetBy: 68, limitedBy: unwrapped.endIndex)
      ?? unwrapped.endIndex
    encodedLines.append(String(unwrapped[encodedPosition..<end]))
    encodedPosition = end
  }
  let encoded = encodedLines.joined(separator: "\n\t\t\t\t")
  let name = "Master Boot Record (MBR : 0)"
  let text = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>resource-fork</key>
    \t<dict>
    \t\t<key>blkx</key>
    \t\t<array>
    \t\t\t<dict>
    \t\t\t\t<key>Attributes</key>
    \t\t\t\t<string>0x0050</string>
    \t\t\t\t<key>CFName</key>
    \t\t\t\t<string>\(name)</string>
    \t\t\t\t<key>Data</key>
    \t\t\t\t<data>
    \t\t\t\t\(encoded)
    \t\t\t\t</data>
    \t\t\t\t<key>ID</key>
    \t\t\t\t<string>-1</string>
    \t\t\t\t<key>Name</key>
    \t\t\t\t<string>\(name)</string>
    \t\t\t</dict>
    \t\t</array>
    \t\t<key>plst</key>
    \t\t<array/>
    \t</dict>
    </dict>
    </plist>
    """
  return Array(text.utf8)
}

private func testUDIFTrailer(
  mediaBytes: UInt64, sectorCount: UInt64, xmlLength: UInt64,
  dataCRC: UInt32, masterCRC: UInt32
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: testUDIFTrailerBytes)
  bytes[0] = 0x6b
  bytes[1] = 0x6f
  bytes[2] = 0x6c
  bytes[3] = 0x79
  putTestBigWord(&bytes, at: 4, value: 4, count: 4)
  putTestBigWord(&bytes, at: 8, value: UInt64(testUDIFTrailerBytes), count: 4)
  putTestBigWord(&bytes, at: 12, value: 1, count: 4)
  putTestBigWord(&bytes, at: 32, value: mediaBytes, count: 8)
  bytes.replaceSubrange(80..<216, with: testUDIFChecksumBytes(dataCRC))
  putTestBigWord(&bytes, at: 216, value: mediaBytes, count: 8)
  putTestBigWord(&bytes, at: 224, value: xmlLength, count: 8)
  bytes.replaceSubrange(352..<488, with: testUDIFChecksumBytes(masterCRC))
  putTestBigWord(&bytes, at: 488, value: 1, count: 4)
  putTestBigWord(&bytes, at: 492, value: sectorCount, count: 8)
  return bytes
}

/// Put one foreign byte into parser-invisible FAT boot-sector slack, then
/// reseal the UDIF container around it. Semantic validation can still extract
/// the same authenticated release from the result, so rejection is evidence
/// that validation enforces exact artifact reproduction rather than accepting
/// a merely equivalent filesystem spelling.
private func writeForeignBootSlackByteWithValidUDIFChecksums(image: URL) throws {
  let partitionOffset = UInt64(2048 * 512)
  let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: image.path))
  defer { try? handle.close() }
  try handle.seek(toOffset: 0)
  let mbr = try XCTUnwrap(try handle.read(upToCount: 512))
  XCTAssertEqual(mbr.count, 512)
  let countBytes = [UInt8](mbr[458..<462])
  let partitionSectors = UInt64(countBytes[0]) | UInt64(countBytes[1]) << 8
    | UInt64(countBytes[2]) << 16 | UInt64(countBytes[3]) << 24
  let sectorCount = 2048 + partitionSectors
  let mediaBytes = sectorCount * 512
  let slackOffset = partitionOffset + 100

  try handle.seek(toOffset: slackOffset)
  let byte = try XCTUnwrap(try handle.read(upToCount: 1))
  try handle.seek(toOffset: slackOffset)
  try handle.write(contentsOf: Data([byte[0] ^ 1]))

  var crcState: UInt32 = 0xffff_ffff
  var position: UInt64 = 0
  while position < mediaBytes {
    let amount = min(UInt64(1024 * 1024), mediaBytes - position)
    try handle.seek(toOffset: position)
    let piece = try XCTUnwrap(try handle.read(upToCount: Int(amount)))
    XCTAssertEqual(UInt64(piece.count), amount)
    crcState = piece.withUnsafeBytes { testCRC32($0, state: crcState) }
    position += amount
  }
  let mediaCRC = testCRC32Finish(crcState)
  let xml = testUDIFXML(sectorCount: sectorCount, mediaBytes: mediaBytes, crc: mediaCRC)
  var masterInput = [UInt8](repeating: 0, count: 4)
  putTestBigWord(&masterInput, at: 0, value: UInt64(mediaCRC), count: 4)
  let trailer = testUDIFTrailer(
    mediaBytes: mediaBytes, sectorCount: sectorCount, xmlLength: UInt64(xml.count),
    dataCRC: mediaCRC, masterCRC: testCRC32(masterInput))
  try handle.seek(toOffset: mediaBytes)
  try handle.write(contentsOf: Data(xml))
  try handle.write(contentsOf: Data(trailer))
  try handle.synchronize()
}

private func validationEvidencePolicy() -> TrainPublicationValidationOptions {
  TrainPublicationValidationOptions(
    trustedRoots: [
      TrustedSigningRoot(der: [1, 2, 3, 4], signerClass: .tesseraRelease)
    ],
    trust: .certified, bootDrivers: ["drivers/nvme"], revocations: nil,
    now: 1_800_000_000, securityFloor: 0)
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
    BootSetMember(path: "kernel", bytes: try packagingBootSetImage(.kernel)),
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

private func preparePackage(
  imageSectors: UInt64 = 2, trainWeek: UInt8 = 1
) throws -> RecoveryPackageFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

  let train = try XCTUnwrap(
    TarwinTrainVersion(year: 26, month: 11, week: trainWeek))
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
  func testRecoveryObjectEvidenceFramesArchiveAndSignatureBoundaries() {
    let first = makeRecoveryBootSetObjectEvidence(archive: [1], signature: [2, 3])
    let shifted = makeRecoveryBootSetObjectEvidence(archive: [1, 2], signature: [3])
    XCTAssertEqual(first.bytes, shifted.bytes)
    XCTAssertNotEqual(first.digest, shifted.digest)

    let changedSignature = makeRecoveryBootSetObjectEvidence(archive: [1], signature: [2, 4])
    XCTAssertNotEqual(changedSignature.digest, first.digest)
  }

  private func writeRecoveryInputs(
    targetRoot: Digest256
  ) throws -> (directory: URL, archive: String, signature: String, kernel: Digest256) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let archive = try makeBootSet(slot: "recovery", targetRoot: targetRoot)
    let signature = [UInt8]([31, 32, 33, 34])
    try write(directory, "BOOT-RECOVERY.TIR", archive)
    try write(directory, "BOOT-RECOVERY.SIG", signature)
    let kernel = try XCTUnwrap(archive.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
    return (
      directory, directory.appendingPathComponent("BOOT-RECOVERY.TIR").path,
      directory.appendingPathComponent("BOOT-RECOVERY.SIG").path, kernel
    )
  }

  private func recoveryAuthentication(
    targetRoot: Digest256, kernel: Digest256, admitted: Bool = true
  ) -> RecoveryBootSetAuthentication {
    { archive, signature, _ in
      guard admitted, archive.count > 4, signature.count == 4 else {
        throw TrainRecoveryMediaError.invalidRecoveryBootSet("fixture")
      }
      return RecoveryBootSetReport(
        securityVersion: 7, systemRoot: targetRoot, kernelDigest: kernel,
        kernelOptions: 0, debugImage: false, kernelArchitecture: .aarch64)
    }
  }

  // The recorded pair is a complete aarch64 recovery boot set whose kernel,
  // early executables, LibTessera and boot driver are hybrid-signed native
  // images. Its QEMU-only development root is enrolled by the test options;
  // no private key material is part of the fixture.
  private func signedRecoveryFixture() throws -> (
    archive: [UInt8], signature: [UInt8], root: [UInt8]
  ) {
    let resources = try XCTUnwrap(Bundle.module.resourceURL)
    let fixture = resources.appendingPathComponent("Fixtures/RecoveryBootSet")
    return (
      [UInt8](try Data(contentsOf: fixture.appendingPathComponent("BOOT-RECOVERY.TIR"))),
      [UInt8](try Data(contentsOf: fixture.appendingPathComponent("BOOT-RECOVERY.SIG"))),
      [UInt8](try Data(contentsOf: fixture.appendingPathComponent("root.der")))
    )
  }

  private func productionRecoveryOptions(
    root: [UInt8], securityFloor: UInt64 = 7
  ) -> TrainPublicationValidationOptions {
    TrainPublicationValidationOptions(
      trustedRoots: [TrustedSigningRoot(der: root, signerClass: .tesseraRelease)],
      trust: .certified, bootDrivers: ["drivers/nvme"], revocations: nil,
      // Inside the recorded test-only chain's validity window: 2026-12-05T12:00Z.
      now: 1_796_472_000, securityFloor: securityFloor)
  }

  func testProductionAuthenticationAdmitsARealSignedRecoveryBootSet() throws {
    let fixture = try signedRecoveryFixture()
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let report = try authenticateRecoveryBootSet(
      archive: fixture.archive, signature: fixture.signature,
      options: productionRecoveryOptions(root: fixture.root), train: train)
    XCTAssertEqual(report.securityVersion, 7)
    XCTAssertEqual(report.systemRoot, sha256(Array("recovery-system".utf8)))
    XCTAssertEqual(report.kernelOptions, 0)
    XCTAssertFalse(report.debugImage)
    XCTAssertEqual(report.kernelArchitecture, .aarch64)
  }

  func testRecoveryKernelArchitectureMustMatchTheTrain() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let root = sha256([1])
    let kernel = sha256([2])
    let publication = TrainPublicationReport(
      train: train, systemRoot: root, securityVersion: 7, kernelDigest: kernel,
      wholeImageBytes: 1, kernelChanged: true, firmwareChanged: false,
      tarbootChanged: false, trainWindow: TrainWindow(first: train), deltaBases: [],
      kernelArchitecture: .aarch64)
    let matching = RecoveryBootSetReport(
      securityVersion: 7, systemRoot: root, kernelDigest: kernel,
      kernelOptions: 0, debugImage: false, kernelArchitecture: .aarch64)
    try requireMatchingRecoveryArchitecture(train: publication, bootSet: matching)
    let mismatched = RecoveryBootSetReport(
      securityVersion: 7, systemRoot: root, kernelDigest: kernel,
      kernelOptions: 0, debugImage: false, kernelArchitecture: .x64)
    XCTAssertThrowsError(
      try requireMatchingRecoveryArchitecture(train: publication, bootSet: mismatched))
  }

  func testProductionAuthenticationRejectsTamperingAndTheSecurityFloor() throws {
    let fixture = try signedRecoveryFixture()
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    var badSignature = fixture.signature
    badSignature[badSignature.count - 1] ^= 1
    XCTAssertThrowsError(
      try authenticateRecoveryBootSet(
        archive: fixture.archive, signature: badSignature,
        options: productionRecoveryOptions(root: fixture.root), train: train)
    )
    XCTAssertThrowsError(
      try authenticateRecoveryBootSet(
        archive: fixture.archive, signature: fixture.signature,
        options: productionRecoveryOptions(root: fixture.root, securityFloor: 8), train: train)
    )
  }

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

  func testBootableMediaStagesTheRecoveryBootSetBesideTheTrain() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    let report = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
    XCTAssertEqual(report.bootSet.systemRoot, fixture.targetRoot)
    XCTAssertEqual(report.bootSet.kernelDigest, input.kernel)

    let tarwin = output.appendingPathComponent("EFI/TARWIN", isDirectory: true)
    let names = try FileManager.default.contentsOfDirectory(atPath: tarwin.path)
    XCTAssertEqual(Set(names), ["TRAIN", "BOOT-RECOVERY.TIR", "BOOT-RECOVERY.SIG"])
    XCTAssertEqual(
      FileManager.default.contents(atPath: input.archive),
      FileManager.default.contents(
        atPath: tarwin.appendingPathComponent("BOOT-RECOVERY.TIR").path))
    XCTAssertEqual(
      FileManager.default.contents(atPath: input.signature),
      FileManager.default.contents(
        atPath: tarwin.appendingPathComponent("BOOT-RECOVERY.SIG").path))
  }

  func testStagedBootableMediaValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let report = try validateBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, media: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(report.train.systemRoot, fixture.targetRoot)
    XCTAssertEqual(report.bootSet.kernelDigest, input.kernel)
  }

  func testCarriedMediaArtifactEvidenceBindsTheExactComparedTree() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageTrainRecoveryMedia(
      package: fixture.archive, output: output.path, authority: fixture.authority)

    let report = try validateTrainRecoveryMediaArtifact(
      package: fixture.archive, media: output.path, authority: fixture.authority)
    XCTAssertEqual(report.train.systemRoot, fixture.targetRoot)
    XCTAssertGreaterThan(report.mediaBytes, 0)

    let evidence = try makeTrainRecoveryMediaValidationEvidence(
      report: report, options: validationEvidencePolicy())
    XCTAssertEqual(evidence.operation, .carriedRecoveryMedia)
    XCTAssertEqual(evidence.subject.bytes, report.mediaBytes)
    XCTAssertEqual(evidence.subject.digest, report.mediaDigest)

    let train = output.appendingPathComponent("EFI/TARWIN/TRAIN", isDirectory: true)
    try Data([1, 2, 3]).write(to: train.appendingPathComponent(".DS_Store"))
    let withMetadata = try validateTrainRecoveryMediaArtifact(
      package: fixture.archive, media: output.path, authority: fixture.authority)
    XCTAssertEqual(withMetadata.mediaBytes, report.mediaBytes)
    XCTAssertEqual(withMetadata.mediaDigest, report.mediaDigest)
  }

  func testBootableMediaArtifactEvidenceBindsRecoveryAndTrainObjects() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let report = try validateBootableRecoveryMediaArtifact(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, media: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(report.media.bootSet.kernelDigest, input.kernel)
    XCTAssertGreaterThan(report.mediaBytes, 0)

    let evidence = try makeBootableRecoveryMediaValidationEvidence(
      report: report, options: validationEvidencePolicy())
    XCTAssertEqual(evidence.operation, .bootableRecoveryMedia)
    XCTAssertEqual(evidence.subject.bytes, report.mediaBytes)
    XCTAssertEqual(evidence.subject.digest, report.mediaDigest)

    let carried = try validateTrainRecoveryMediaArtifact(
      package: fixture.archive, media: output.path, authority: fixture.authority)
    let carriedEvidence = try makeTrainRecoveryMediaValidationEvidence(
      report: carried, options: validationEvidencePolicy())
    XCTAssertNotEqual(carriedEvidence.outcomeDigest, evidence.outcomeDigest)
    XCTAssertNotEqual(carriedEvidence.subject.digest, evidence.subject.digest)
  }

  func testATamperedRecoveryBootSetObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let object = output.appendingPathComponent("EFI/TARWIN/BOOT-RECOVERY.TIR")
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: object.path))
    bytes[0] ^= 0xFF
    try Data(bytes).write(to: object)
    XCTAssertThrowsError(
      try validateBootableRecoveryMedia(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, media: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .objectMismatch("EFI/TARWIN/BOOT-RECOVERY.TIR"))
    }
  }

  func testAForeignObjectInTheTarwinDirectoryIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    try Data([9]).write(to: output.appendingPathComponent("EFI/TARWIN/EXTRA.BIN"))

    XCTAssertThrowsError(
      try validateBootableRecoveryMedia(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, media: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .unexpectedObject("EFI/TARWIN/EXTRA.BIN"))
    }
  }

  func testAnUnauthenticatedRecoveryBootSetStagesNoMediaOutput() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    let parent = output.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: parent) }

    XCTAssertThrowsError(
      try stageBootableRecoveryMedia(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, output: output.path,
        authority: fixture.authority,
        authenticateRecovery: recoveryAuthentication(
          targetRoot: fixture.targetRoot, kernel: input.kernel, admitted: false))
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    if let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) {
      XCTAssertEqual(names.filter { $0.hasPrefix("media.partial-") }, [])
    }
  }

  func testStagingWritesAuthenticatedRecoveryBytesRatherThanRereadingInputs() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let original = try XCTUnwrap(FileManager.default.contents(atPath: input.archive))
    let authentication: RecoveryBootSetAuthentication = { archive, _, _ in
      var mutated = archive
      mutated[0] ^= 0xFF
      try? Data(mutated).write(to: URL(fileURLWithPath: input.archive))
      return RecoveryBootSetReport(
        securityVersion: 7, systemRoot: fixture.targetRoot, kernelDigest: input.kernel,
        kernelOptions: 0, debugImage: false)
    }

    _ = try stageBootableRecoveryMedia(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(
      original,
      FileManager.default.contents(
        atPath: output.appendingPathComponent("EFI/TARWIN/BOOT-RECOVERY.TIR").path))
  }

  func testBootableVolumeImageStagesAndValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)

    let staged = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(staged.bootSet.kernelDigest, input.kernel)
    XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))

    let report = try validateBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, image: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(report.train.systemRoot, fixture.targetRoot)
    XCTAssertEqual(report.bootSet.kernelDigest, input.kernel)
  }

  func testVolumeImageArtifactValidationBindsTheComparedBytes() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let report = try validateBootableRecoveryVolumeImageArtifact(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, image: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    let size = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)
    XCTAssertEqual(report.imageBytes, size.uint64Value)
    XCTAssertEqual(report.imageDigest, try fileSHA256(output))
  }

  func testBootableVolumeImageBytesAreReproducible() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let first = temporaryMediaRoot().appendingPathComponent("first.img")
    let second = temporaryMediaRoot().appendingPathComponent("second.img")
    defer {
      try? FileManager.default.removeItem(
        at: first.deletingLastPathComponent().deletingLastPathComponent())
      try? FileManager.default.removeItem(
        at: second.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    for output in [first, second] {
      _ = try stageBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, output: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    }

    XCTAssertEqual(
      FileManager.default.contents(atPath: first.path),
      FileManager.default.contents(atPath: second.path))
  }

  func testNoncanonicalVolumeImageSlackBytesAreRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let recoveryBootSet = (
      archive: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.archive))),
      signature: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.signature)))
    )
    let sizes = try recoveryVolumeObjectSizes(
      publication: fixture.publication, recoveryBootSet: recoveryBootSet)
    let geometry = try XCTUnwrap(recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes))
    let slack = UInt64(geometry.dataStartSector * 512)
      + UInt64((geometry.clusters - 1) * geometry.clusterBytes)
    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    XCTAssertTrue(medium.write(at: slack, bytes: [1]))
    XCTAssertTrue(medium.flush())
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    )
  }

  func testATamperedVolumeImageObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    let volume = try FatFileSystem(medium)
    let efi = try volume.lookup(parent: volume.root, name: Array("EFI".utf8))
    let tarwin = try volume.lookup(parent: efi, name: Array("TARWIN".utf8))
    let file = try volume.lookup(parent: tarwin, name: Array("BOOT-RECOVERY.TIR".utf8))
    var byte = try volume.read(file, offset: 0, count: 1)
    byte[0] ^= 0xff
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: byte), 1)
    try volume.sync()
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .objectMismatch("EFI/TARWIN/BOOT-RECOVERY.TIR"))
    }
  }

  func testAForeignObjectInTheVolumeNamespaceIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    let volume = try FatFileSystem(medium)
    let efi = try volume.lookup(parent: volume.root, name: Array("EFI".utf8))
    let tarwin = try volume.lookup(parent: efi, name: Array("TARWIN".utf8))
    let extra = try volume.create(parent: tarwin, name: Array("EXTRA.BIN".utf8), directory: false)
    XCTAssertEqual(try volume.write(extra, offset: 0, bytes: [9]), 1)
    try volume.sync()
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .unexpectedObject("EFI/TARWIN/EXTRA.BIN"))
    }
  }

  func testVolumeGeometrySelectsTheFormatItsPayloadRequires() throws {
    let small = try XCTUnwrap(recoveryVolumeImageGeometry(fileSizes: [1024, 2048]))
    XCTAssertEqual(small.format, .fat16)
    let large = try XCTUnwrap(
      recoveryVolumeImageGeometry(fileSizes: [
        trainRecoveryMediaMaximumFileBytes, trainRecoveryMediaMaximumFileBytes,
      ]))
    XCTAssertEqual(large.format, .fat32)
  }

  func testADirtyVolumeImageIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryVolumeImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    let boot = try XCTUnwrap(medium.read(at: 0, count: 512))
    let reserved = Int(boot[14]) | Int(boot[15]) << 8
    let fatSectors = Int(boot[22]) | Int(boot[23]) << 8
    for copy in 0..<2 {
      let entry = UInt64((reserved + copy * fatSectors) * 512 + 2)
      XCTAssertTrue(medium.write(at: entry, bytes: [0xff, 0x3f]))
    }
    XCTAssertTrue(medium.flush())
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      guard case .invalidVolumeImage = error as? TrainRecoveryMediaError else {
        XCTFail("unexpected error: \(error)")
        return
      }
    }
  }

  func testBootableVolumeImageStagingRefusesToOverwriteAnExistingImage() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery.img")
    try FileManager.default.createDirectory(
      at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: output)
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }

    XCTAssertThrowsError(
      try stageBootableRecoveryVolumeImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, output: output.path,
        authority: fixture.authority,
        authenticateRecovery: recoveryAuthentication(
          targetRoot: fixture.targetRoot, kernel: input.kernel))
    ) { error in
      XCTAssertEqual(error as? TrainRecoveryMediaError, .outputConflict(output.path))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: output.path), Data([1]))
  }

  func testBootableDiskImageStagesAndValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)

    let staged = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(staged.bootSet.kernelDigest, input.kernel)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    let mbr = try XCTUnwrap(medium.read(at: 0, count: 512))
    XCTAssertEqual(mbr[450], 0xee)
    XCTAssertEqual(Array(mbr[510..<512]), [0x55, 0xaa])
    let header = try XCTUnwrap(medium.read(at: 512, count: 92))
    XCTAssertEqual(Array(header[0..<8]), Array("EFI PART".utf8))
    let entries = try XCTUnwrap(medium.read(at: 1024, count: 128))
    XCTAssertEqual(Array(entries[0..<16]), [
      0x28, 0x73, 0x2a, 0xc1, 0x1f, 0xf8, 0xd2, 0x11,
      0xba, 0x4b, 0x00, 0xa0, 0xc9, 0x3e, 0xc9, 0x3b,
    ])
    try medium.close()

    let report = try validateBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, image: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(report.train.systemRoot, fixture.targetRoot)
    XCTAssertEqual(report.bootSet.kernelDigest, input.kernel)
  }

  func testDiskImageArtifactValidationBindsTheComparedBytes() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let report = try validateBootableRecoveryDiskImageArtifact(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, image: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    let size = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)
    XCTAssertEqual(report.imageBytes, size.uint64Value)
    XCTAssertEqual(report.imageDigest, try fileSHA256(output))
  }

  func testBootableDiskImageBytesAreReproducible() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let first = temporaryMediaRoot().appendingPathComponent("first-disk.img")
    let second = temporaryMediaRoot().appendingPathComponent("second-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: first.deletingLastPathComponent().deletingLastPathComponent())
      try? FileManager.default.removeItem(
        at: second.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    for output in [first, second] {
      _ = try stageBootableRecoveryDiskImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, output: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    }

    XCTAssertEqual(
      FileManager.default.contents(atPath: first.path),
      FileManager.default.contents(atPath: second.path))
  }

  func testNoncanonicalDiskVolumeSlackBytesAreRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let recoveryBootSet = (
      archive: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.archive))),
      signature: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.signature)))
    )
    let sizes = try recoveryVolumeObjectSizes(
      publication: fixture.publication, recoveryBootSet: recoveryBootSet)
    let geometry = try XCTUnwrap(recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes))
    let layout = try XCTUnwrap(RecoveryDiskImageLayout(volumeGeometry: geometry))
    let slack = layout.partitionByteOffset + UInt64(geometry.dataStartSector * 512)
      + UInt64((geometry.clusters - 1) * geometry.clusterBytes)
    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    XCTAssertTrue(medium.write(at: slack, bytes: [1]))
    XCTAssertTrue(medium.flush())
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryDiskImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    )
  }

  func testATamperedDiskGPTIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    XCTAssertTrue(medium.write(at: 512 + 8, bytes: [0xff]))
    XCTAssertTrue(medium.flush())
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryDiskImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .invalidDiskImage("primary GPT header"))
    }
  }

  func testForeignBytesBeforeTheDiskPartitionAreRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    XCTAssertTrue(medium.write(at: 34 * 512, bytes: [1]))
    XCTAssertTrue(medium.flush())
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryDiskImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .invalidDiskImage("nonzero bytes before the recovery partition"))
    }
  }

  func testATamperedDiskPartitionObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)
    _ = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)

    let sizes = try recoveryVolumeObjectSizes(
      publication: fixture.publication,
      recoveryBootSet: (
        archive: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.archive))),
        signature: [UInt8](try Data(contentsOf: URL(fileURLWithPath: input.signature)))
      ))
    let geometry = try XCTUnwrap(recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes))
    let layout = try XCTUnwrap(RecoveryDiskImageLayout(volumeGeometry: geometry))
    let medium = try XCTUnwrap(RecoveryVolumeImageFile(updatingAt: output.path))
    let partition = RecoveryDiskPartitionMedia(
      medium: medium, base: layout.partitionByteOffset, byteCount: layout.partitionBytes)
    let volume = try FatFileSystem(partition)
    let efi = try volume.lookup(parent: volume.root, name: Array("EFI".utf8))
    let tarwin = try volume.lookup(parent: efi, name: Array("TARWIN".utf8))
    let file = try volume.lookup(parent: tarwin, name: Array("BOOT-RECOVERY.TIR".utf8))
    var byte = try volume.read(file, offset: 0, count: 1)
    byte[0] ^= 0xff
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: byte), 1)
    try volume.sync()
    try medium.close()

    XCTAssertThrowsError(
      try validateBootableRecoveryDiskImage(
        package: fixture.archive, recoveryBootSet: input.archive,
        recoverySignature: input.signature, image: output.path,
        authority: fixture.authority, authenticateRecovery: authentication)
    ) { error in
      XCTAssertEqual(
        error as? TrainRecoveryMediaError,
        .objectMismatch("EFI/TARWIN/BOOT-RECOVERY.TIR"))
    }
  }

  func testBootableDiskImageBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 1024)
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot().appendingPathComponent("recovery-disk.img")
    defer {
      try? FileManager.default.removeItem(
        at: output.deletingLastPathComponent().deletingLastPathComponent())
    }
    let authentication = recoveryAuthentication(targetRoot: fixture.targetRoot, kernel: input.kernel)

    let start = Date()
    let staged = try stageBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    let validated = try validateBootableRecoveryDiskImage(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, image: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    let elapsed = Date().timeIntervalSince(start)
    let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
    let bytes = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
    let megabytes = Double(bytes) / (1024 * 1024)
    print(
      "recovery disk image benchmark: staged and validated \(megabytes) MB in \(elapsed)s "
        + "(\(megabytes / elapsed) MB/s)")
    XCTAssertEqual(staged.train.systemRoot, validated.train.systemRoot)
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

  private func mutateReleaseObject(_ root: URL, _ name: String, offset: UInt64 = 0) throws {
    let url = root.appendingPathComponent(name)
    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: url.path))
    defer { try? handle.close() }
    try handle.seek(toOffset: offset)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1))
    try handle.seek(toOffset: offset)
    try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
    try handle.synchronize()
  }

  private func stageReleaseFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    output: URL
  ) throws -> TrainReleaseLayoutReport {
    try stageTrainReleaseLayout(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func validateReleaseFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    output: URL
  ) throws -> TrainReleaseLayoutReport {
    try validateTrainReleaseLayout(
      release: output.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func stageMacOSArchiveFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    release: URL, output: URL
  ) throws -> MacOSReleaseArchiveReport {
    try stageMacOSTrainReleaseArchive(
      release: release.path, output: output.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func validateMacOSArchiveFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    archive: URL
  ) throws -> MacOSReleaseArchiveValidationReport {
    try validateMacOSTrainReleaseArchive(
      path: archive.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func stageMacOSDiskImageFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    release: URL, output: URL
  ) throws -> MacOSReleaseDiskImageReport {
    try stageMacOSTrainReleaseDiskImage(
      release: release.path, output: output.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func validateMacOSDiskImageFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    image: URL
  ) throws -> MacOSReleaseDiskImageValidationReport {
    try validateMacOSTrainReleaseDiskImage(
      path: image.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func materializeMacOSArchiveFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    archive: URL, output: URL
  ) throws -> TrainReleaseLayoutReport {
    try materializeMacOSTrainReleaseArchive(
      path: archive.path, output: output.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func materializeMacOSDiskImageFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    image: URL, output: URL
  ) throws -> TrainReleaseLayoutReport {
    try materializeMacOSTrainReleaseDiskImage(
      path: image.path, output: output.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func assertMaterializedReleaseMatches(
    _ materialized: URL, release: URL, report: TrainReleaseLayoutReport,
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256)
  ) throws {
    for name in trainReleaseLayoutObjectNames + [trainReleaseInventoryObjectName] {
      XCTAssertEqual(
        FileManager.default.contents(atPath: materialized.appendingPathComponent(name).path),
        FileManager.default.contents(atPath: release.appendingPathComponent(name).path),
        name)
    }
    let validated = try validateReleaseFixture(fixture: fixture, input: input, output: materialized)
    XCTAssertEqual(validated, report)
  }

  private func stageReleaseBundleFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    output: URL
  ) throws -> TrainReleaseBundleReport {
    try stageTrainReleaseBundle(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  private func validateReleaseBundleFixture(
    fixture: RecoveryPackageFixture,
    input: (directory: URL, archive: String, signature: String, kernel: Digest256),
    bundle: URL
  ) throws -> TrainReleaseBundleReport {
    try validateTrainReleaseBundle(
      bundle: bundle.path, authority: fixture.authority,
      authenticateRecovery: recoveryAuthentication(
        targetRoot: fixture.targetRoot, kernel: input.kernel))
  }

  func testTrainReleaseLayoutStagesAndValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    let staged = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    XCTAssertEqual(staged.train.systemRoot, fixture.targetRoot)
    XCTAssertEqual(staged.bootSet.kernelDigest, input.kernel)
    let names = try FileManager.default.contentsOfDirectory(atPath: output.path)
    XCTAssertEqual(
      Set(names), Set(trainReleaseLayoutObjectNames + [trainReleaseInventoryObjectName]))
    let inventoryBytes = try XCTUnwrap(
      FileManager.default.contents(
        atPath: output.appendingPathComponent(trainReleaseInventoryObjectName).path))
    XCTAssertEqual(
      try decodeTrainReleaseInventory([UInt8](inventoryBytes)), staged.inventory)
    XCTAssertEqual(
      FileManager.default.contents(atPath: fixture.archive),
      FileManager.default.contents(
        atPath: output.appendingPathComponent(trainReleasePackageObjectName).path))

    let validated = try validateReleaseFixture(fixture: fixture, input: input, output: output)
    XCTAssertEqual(validated.inventory, staged.inventory)
    XCTAssertEqual(validated.train.systemRoot, fixture.targetRoot)
  }

  func testTrainReleaseLayoutBytesAreReproducible() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let first = temporaryMediaRoot()
    let second = temporaryMediaRoot()
    defer {
      try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
    }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: first)
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: second)

    for name in trainReleaseLayoutObjectNames + [trainReleaseInventoryObjectName] {
      XCTAssertEqual(
        FileManager.default.contents(atPath: first.appendingPathComponent(name).path),
        FileManager.default.contents(atPath: second.appendingPathComponent(name).path),
        name)
    }
  }

  func testTrainReleaseLayoutRecoveryImagesMatchStandaloneArtifacts() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    let standaloneRoot = temporaryMediaRoot().deletingLastPathComponent()
    defer {
      try? FileManager.default.removeItem(at: output.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: standaloneRoot)
    }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: output)

    let archive = try XCTUnwrap(FileManager.default.contents(atPath: input.archive))
    let signature = try XCTUnwrap(FileManager.default.contents(atPath: input.signature))
    let recoveryBootSet = (archive: [UInt8](archive), signature: [UInt8](signature))
    let volume = standaloneRoot.appendingPathComponent("volume.img")
    let disk = standaloneRoot.appendingPathComponent("disk.img")
    try stageRecoveryVolumeImage(
      from: fixture.publication, output: volume.path, recoveryBootSet: recoveryBootSet)
    try stageRecoveryDiskImage(
      from: fixture.publication, output: disk.path, recoveryBootSet: recoveryBootSet,
      systemRoot: fixture.targetRoot)

    XCTAssertEqual(
      FileManager.default.contents(atPath: volume.path),
      FileManager.default.contents(
        atPath: output.appendingPathComponent(trainReleaseRecoveryImageObjectName).path))
    XCTAssertEqual(
      FileManager.default.contents(atPath: disk.path),
      FileManager.default.contents(
        atPath: output.appendingPathComponent(trainReleaseRecoveryDiskImageObjectName).path))
  }

  func testATamperedReleaseArtifactIsRejectedByItsInventory() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    try mutateReleaseObject(output, trainReleaseMetadataObjectName)

    XCTAssertThrowsError(try validateReleaseFixture(fixture: fixture, input: input, output: output)) {
      error in
      XCTAssertEqual(
        error as? TrainReleaseLayoutError,
        .objectDigestMismatch(trainReleaseMetadataObjectName))
    }
  }

  func testANonreproducedReleaseImageIsRejectedEvenWhenItsInventoryMatches() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let staged = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    let imageURL = output.appendingPathComponent(trainReleaseRecoveryImageObjectName)
    let imageSize = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: imageURL.path)[.size] as? NSNumber)
    try mutateReleaseObject(
      output, trainReleaseRecoveryImageObjectName, offset: imageSize.uint64Value - 1)
    let imageBytes = try XCTUnwrap(FileManager.default.contents(atPath: imageURL.path))
    var inventory = staged.inventory
    inventory.recoveryImage = TrainReleaseObjectInventory(
      size: UInt64(imageBytes.count), digest: sha256([UInt8](imageBytes)))
    try Data(encodeTrainReleaseInventory(inventory)).write(
      to: output.appendingPathComponent(trainReleaseInventoryObjectName))

    XCTAssertThrowsError(try validateReleaseFixture(fixture: fixture, input: input, output: output)) {
      error in
      XCTAssertEqual(
        error as? TrainReleaseLayoutError,
        .artifactMismatch(trainReleaseRecoveryImageObjectName))
    }
  }

  func testANonreproducedReleaseDiskImageIsRejectedEvenWhenItsInventoryMatches() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let staged = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    let volumeURL = output.appendingPathComponent(trainReleaseRecoveryImageObjectName)
    let volumeSize = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: volumeURL.path)[.size] as? NSNumber)
    let diskURL = output.appendingPathComponent(trainReleaseRecoveryDiskImageObjectName)
    // The GPT recovery partition begins at 1 MiB. Mutating the same otherwise
    // unallocated tail byte the bare-volume reproduction check uses proves the
    // disk artifact is byte-exact rather than merely a valid GPT and FAT shape.
    try mutateReleaseObject(
      output, trainReleaseRecoveryDiskImageObjectName,
      offset: UInt64(1024 * 1024) + volumeSize.uint64Value - 1)
    let diskBytes = try XCTUnwrap(FileManager.default.contents(atPath: diskURL.path))
    var inventory = staged.inventory
    inventory.recoveryDiskImage = TrainReleaseObjectInventory(
      size: UInt64(diskBytes.count), digest: sha256([UInt8](diskBytes)))
    try Data(encodeTrainReleaseInventory(inventory)).write(
      to: output.appendingPathComponent(trainReleaseInventoryObjectName))

    XCTAssertThrowsError(try validateReleaseFixture(fixture: fixture, input: input, output: output)) {
      error in
      XCTAssertEqual(
        error as? TrainReleaseLayoutError,
        .artifactMismatch(trainReleaseRecoveryDiskImageObjectName))
    }
  }

  func testAReleaseInventoryWithAnUnknownFormatVersionIsRejected() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let empty = TrainReleaseObjectInventory(size: 0, digest: .zero)
    var bytes = encodeTrainReleaseInventory(
      TrainReleaseInventory(
        train: train, securityVersion: 7, package: empty, metadata: empty,
        recoveryImage: empty, recoveryDiskImage: empty, recoveryArchive: empty,
        recoverySignature: empty))
    bytes[4] = 0
    let trailer = digestBytes(sha256(Array(bytes.dropLast(trainReleaseInventoryTrailerBytes))))
    bytes.replaceSubrange(
      (bytes.count - trainReleaseInventoryTrailerBytes)..<bytes.count, with: trailer)

    XCTAssertThrowsError(try decodeTrainReleaseInventory(bytes)) { error in
      guard case TrainReleaseLayoutError.malformedInventory = error else {
        return XCTFail("expected malformedInventory, got \(error)")
      }
    }
  }

  func testATamperedReleaseInventoryIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    try mutateReleaseObject(output, trainReleaseInventoryObjectName, offset: 40)

    XCTAssertThrowsError(try validateReleaseFixture(fixture: fixture, input: input, output: output)) {
      error in
      XCTAssertEqual(error as? TrainReleaseLayoutError, .inventoryDigestMismatch)
    }
  }

  func testAForeignReleaseObjectIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    try Data([1]).write(to: output.appendingPathComponent("foreign.bin"))

    XCTAssertThrowsError(try validateReleaseFixture(fixture: fixture, input: input, output: output)) {
      error in
      XCTAssertEqual(error as? TrainReleaseLayoutError, .unexpectedObject("foreign.bin"))
    }
  }

  func testReleaseStagingWritesAuthenticatedRecoveryBytesRatherThanRereadingInputs() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let original = try XCTUnwrap(FileManager.default.contents(atPath: input.archive))
    let authentication: RecoveryBootSetAuthentication = { archive, _, _ in
      var mutated = archive
      mutated[0] ^= 0xff
      try? Data(mutated).write(to: URL(fileURLWithPath: input.archive))
      return RecoveryBootSetReport(
        securityVersion: 7, systemRoot: fixture.targetRoot, kernelDigest: input.kernel,
        kernelOptions: 0, debugImage: false)
    }

    _ = try stageTrainReleaseLayout(
      package: fixture.archive, recoveryBootSet: input.archive,
      recoverySignature: input.signature, output: output.path,
      authority: fixture.authority, authenticateRecovery: authentication)
    XCTAssertEqual(
      original,
      FileManager.default.contents(
        atPath: output.appendingPathComponent(trainReleaseRecoveryArchiveObjectName).path))
  }

  func testMacOSArchiveStagesAndValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let archive = release.deletingLastPathComponent().appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)

    let staged = try stageMacOSArchiveFixture(
      fixture: fixture, input: input, release: release, output: archive)
    let size = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)
    XCTAssertEqual(staged.archiveBytes, size.uint64Value)

    let validated = try validateMacOSArchiveFixture(fixture: fixture, input: input, archive: archive)
    XCTAssertEqual(validated.release.inventory, staged.release.inventory)
    XCTAssertEqual(validated.release.train.systemRoot, fixture.targetRoot)
  }

  func testMacOSArchiveExtractsWithHostDitto() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let archive = parent.appendingPathComponent("release.zip")
    let extraction = parent.appendingPathComponent("ditto-extract", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)

    let ditto = "/usr/bin/ditto"
    guard FileManager.default.fileExists(atPath: ditto) else {
      throw XCTSkip("ditto is unavailable on this host")
    }
    try FileManager.default.createDirectory(at: extraction, withIntermediateDirectories: false)
    try runHostTool(ditto, arguments: ["-x", "-k", archive.path, extraction.path])

    for name in trainReleaseLayoutObjectNames + [trainReleaseInventoryObjectName] {
      XCTAssertEqual(
        FileManager.default.contents(atPath: extraction.appendingPathComponent(name).path),
        FileManager.default.contents(atPath: release.appendingPathComponent(name).path),
        "host extraction differs for \(name)")
    }
  }

  func testMacOSArchiveEvidenceKeepsTheDigestValidationProved() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let archive = parent.appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)
    let originalDigest = try fileSHA256(archive)
    let validated = try validateMacOSArchiveFixture(fixture: fixture, input: input, archive: archive)

    try mutateReleaseObject(parent, "release.zip")
    let evidence = try makeMacOSArchiveValidationEvidence(
      report: validated, options: validationEvidencePolicy())
    XCTAssertEqual(evidence.subject.digest, originalDigest)
  }

  func testMacOSArchiveMaterializesItsAuthenticatedReleaseLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let archive = parent.appendingPathComponent("release.zip")
    let materialized = parent.appendingPathComponent("materialized", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let releaseReport = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)

    let report = try materializeMacOSArchiveFixture(
      fixture: fixture, input: input, archive: archive, output: materialized)
    XCTAssertEqual(report, releaseReport)
    try assertMaterializedReleaseMatches(
      materialized, release: release, report: report, fixture: fixture, input: input)
  }

  func testATamperedMacOSArchiveMaterializesNoReleaseLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let archive = parent.appendingPathComponent("release.zip")
    let materialized = parent.appendingPathComponent("materialized", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)

    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: archive.path))
    try handle.seek(toOffset: 59)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1))
    try handle.seek(toOffset: 59)
    try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
    try handle.synchronize()
    try handle.close()

    XCTAssertThrowsError(
      try materializeMacOSArchiveFixture(
        fixture: fixture, input: input, archive: archive, output: materialized)
    ) { error in
      XCTAssertEqual(
        error as? MacOSReleaseArchiveError,
        .entryChecksumMismatch(trainReleasePackageObjectName))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: materialized.path))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: parent.path).filter {
        $0.hasPrefix(".tarwin-output-")
      }, [])
  }

  func testMacOSArchiveMaterializationRefusesAnExistingReleaseLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let archive = parent.appendingPathComponent("release.zip")
    let materialized = parent.appendingPathComponent("materialized", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)
    try FileManager.default.createDirectory(at: materialized, withIntermediateDirectories: false)

    XCTAssertThrowsError(
      try materializeMacOSArchiveFixture(
        fixture: fixture, input: input, archive: archive, output: materialized)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseLayoutError, .outputConflict(materialized.path))
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: materialized.path), [])
  }

  func testMacOSArchiveBytesAreReproducible() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let first = parent.appendingPathComponent("first.zip")
    let second = parent.appendingPathComponent("second.zip")
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)

    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: first)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: second)
    XCTAssertEqual(
      FileManager.default.contents(atPath: first.path),
      FileManager.default.contents(atPath: second.path))
  }

  func testMacOSArchiveOutputConflictDoesNotReplaceExistingBytes() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let archive = release.deletingLastPathComponent().appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    try Data([55, 66]).write(to: archive)

    XCTAssertThrowsError(
      try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)
    ) { error in
      XCTAssertEqual(error as? MacOSReleaseArchiveError, .outputConflict(archive.path))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: archive.path), Data([55, 66]))
  }

  func testATamperedMacOSArchiveMemberFailsTransportIntegrity() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let archive = release.deletingLastPathComponent().appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)

    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: archive.path))
    defer { try? handle.close() }
    // `train.tpk` is the first entry. Its canonical local record is 59 bytes,
    // so this is the first byte of member data rather than a header field.
    try handle.seek(toOffset: 59)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1))
    try handle.seek(toOffset: 59)
    try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
    try handle.synchronize()

    XCTAssertThrowsError(
      try validateMacOSArchiveFixture(fixture: fixture, input: input, archive: archive)
    ) { error in
      XCTAssertEqual(
        error as? MacOSReleaseArchiveError,
        .entryChecksumMismatch(trainReleasePackageObjectName))
    }
  }

  func testANoncanonicalMacOSArchiveTrailingByteIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let archive = release.deletingLastPathComponent().appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)
    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: archive.path))
    defer { try? handle.close() }
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data([0]))
    try handle.synchronize()

    XCTAssertThrowsError(
      try validateMacOSArchiveFixture(fixture: fixture, input: input, archive: archive)
    ) { error in
      guard case MacOSReleaseArchiveError.malformedArchive = error else {
        return XCTFail("expected malformedArchive, got \(error)")
      }
    }
  }

  func testMacOSDiskImageStagesAndValidatesEndToEnd() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)

    let staged = try stageMacOSDiskImageFixture(
      fixture: fixture, input: input, release: release, output: image)
    let size = try XCTUnwrap(
      FileManager.default.attributesOfItem(atPath: image.path)[.size] as? NSNumber)
    XCTAssertEqual(staged.imageBytes, size.uint64Value)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: image.path)

    let validated = try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)
    XCTAssertEqual(validated.release.inventory, staged.release.inventory)
    XCTAssertEqual(validated.imageBytes, staged.imageBytes)
    XCTAssertEqual(validated.release.train.systemRoot, fixture.targetRoot)
  }

  func testMacOSDiskImageEvidenceKeepsTheDigestValidationProved() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let image = parent.appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)
    let originalDigest = try fileSHA256(image)
    let validated = try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)

    try mutateReleaseObject(parent, "release.dmg")
    let evidence = try makeMacOSDiskImageValidationEvidence(
      report: validated, options: validationEvidencePolicy())
    XCTAssertEqual(evidence.subject.digest, originalDigest)
  }

  func testMacOSDiskImageMaterializesItsAuthenticatedReleaseLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let image = parent.appendingPathComponent("release.dmg")
    let materialized = parent.appendingPathComponent("materialized", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let releaseReport = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)

    let report = try materializeMacOSDiskImageFixture(
      fixture: fixture, input: input, image: image, output: materialized)
    XCTAssertEqual(report, releaseReport)
    try assertMaterializedReleaseMatches(
      materialized, release: release, report: report, fixture: fixture, input: input)
  }

  func testATamperedMacOSDiskImageMaterializesNoReleaseLayout() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let image = parent.appendingPathComponent("release.dmg")
    let materialized = parent.appendingPathComponent("materialized", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)

    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: image.path))
    try handle.seek(toOffset: 0)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1))
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
    try handle.synchronize()
    try handle.close()

    XCTAssertThrowsError(
      try materializeMacOSDiskImageFixture(
        fixture: fixture, input: input, image: image, output: materialized)
    ) { error in
      guard case MacOSReleaseDiskImageError.malformedImage = error else {
        return XCTFail("expected malformedImage, got \(error)")
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: materialized.path))
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: parent.path).filter {
        $0.hasPrefix(".tarwin-output-")
      }, [])
  }

  func testMacOSDiskImageBytesAreReproducible() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let first = parent.appendingPathComponent("first.dmg")
    let second = parent.appendingPathComponent("second.dmg")
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)

    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: first)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: second)
    XCTAssertEqual(
      FileManager.default.contents(atPath: first.path),
      FileManager.default.contents(atPath: second.path))
  }

  func testAMerelyEquivalentMacOSDiskImageFATSpellingIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)

    try writeForeignBootSlackByteWithValidUDIFChecksums(image: image)
    XCTAssertThrowsError(
      try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)
    ) { error in
      guard case MacOSReleaseDiskImageError.malformedImage = error else {
        return XCTFail("expected malformedImage, got \(error)")
      }
    }
  }

  func testMacOSDiskImageOutputConflictDoesNotReplaceExistingBytes() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    try Data([55, 66]).write(to: image)

    XCTAssertThrowsError(
      try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)
    ) { error in
      XCTAssertEqual(error as? MacOSReleaseDiskImageError, .outputConflict(image.path))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: image.path), Data([55, 66]))
  }

  func testATamperedMacOSDiskImageByteFailsTransportIntegrity() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)

    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: image.path))
    defer { try? handle.close() }
    try handle.seek(toOffset: 0)
    let byte = try XCTUnwrap(try handle.read(upToCount: 1))
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
    try handle.synchronize()

    XCTAssertThrowsError(
      try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)
    ) { error in
      guard case MacOSReleaseDiskImageError.malformedImage = error else {
        return XCTFail("expected malformedImage, got \(error)")
      }
    }
  }

  func testANoncanonicalMacOSDiskImageTrailingByteIsRejected() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)
    let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: image.path))
    defer { try? handle.close() }
    _ = try handle.seekToEnd()
    try handle.write(contentsOf: Data([0]))
    try handle.synchronize()

    XCTAssertThrowsError(
      try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)
    ) { error in
      guard case MacOSReleaseDiskImageError.malformedImage = error else {
        return XCTFail("expected malformedImage, got \(error)")
      }
    }
  }

  func testReleaseBundleStagesAndValidatesOneArtifactFamily() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bundle = parent.appendingPathComponent("bundle", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }

    let staged = try stageReleaseBundleFixture(fixture: fixture, input: input, output: bundle)
    let names = try FileManager.default.contentsOfDirectory(atPath: bundle.path)
    XCTAssertEqual(Set(names), Set(trainReleaseBundleObjectNames))
    let inventoryBytes = try XCTUnwrap(
      FileManager.default.contents(
        atPath: bundle.appendingPathComponent(trainReleaseBundleInventoryObjectName).path))
    XCTAssertEqual(Data(encodeTrainReleaseBundleInventory(staged.inventory)), inventoryBytes)
    XCTAssertEqual(try decodeTrainReleaseBundleInventory([UInt8](inventoryBytes)), staged.inventory)
    let validated = try validateReleaseBundleFixture(fixture: fixture, input: input, bundle: bundle)
    XCTAssertEqual(validated, staged)
  }

  func testReleaseBundleValidationRejectsASubstitutedFamilyInventory() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bundle = parent.appendingPathComponent("bundle", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let staged = try stageReleaseBundleFixture(fixture: fixture, input: input, output: bundle)
    let inventoryURL = bundle.appendingPathComponent(trainReleaseBundleInventoryObjectName)

    var forged = staged.inventory
    var digestBytes = (0..<32).map { forged.archive.digest.byte($0) }
    digestBytes[0] ^= 1
    forged.archive.digest = digestBytes.withUnsafeBytes { Digest256($0, at: 0) }
    try Data(encodeTrainReleaseBundleInventory(forged)).write(to: inventoryURL)
    XCTAssertThrowsError(
      try validateReleaseBundleFixture(fixture: fixture, input: input, bundle: bundle)
    ) { error in
      XCTAssertEqual(
        error as? TrainReleaseBundleError,
        .objectDigestMismatch(trainReleaseBundleArchiveObjectName))
    }

    var damaged = Data(encodeTrainReleaseBundleInventory(forged))
    damaged[20] ^= 1
    try damaged.write(to: inventoryURL)
    XCTAssertThrowsError(
      try validateReleaseBundleFixture(fixture: fixture, input: input, bundle: bundle)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseBundleError, .inventoryDigestMismatch)
    }
  }

  func testReleaseBundleValidationRejectsAMixedTransportFamily() throws {
    let firstFixture = try preparePackage(imageSectors: 2)
    defer { remove(firstFixture) }
    let secondFixture = try preparePackage(trainWeek: 2)
    defer { remove(secondFixture) }
    let firstInput = try writeRecoveryInputs(targetRoot: firstFixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: firstInput.directory) }
    let secondInput = try writeRecoveryInputs(targetRoot: secondFixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: secondInput.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let firstBundle = parent.appendingPathComponent("first", isDirectory: true)
    let secondBundle = parent.appendingPathComponent("second", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseBundleFixture(fixture: firstFixture, input: firstInput, output: firstBundle)
    _ = try stageReleaseBundleFixture(fixture: secondFixture, input: secondInput, output: secondBundle)

    let foreignArchive = secondBundle.appendingPathComponent(trainReleaseBundleArchiveObjectName)
    let mixedArchive = firstBundle.appendingPathComponent(trainReleaseBundleArchiveObjectName)
    try FileManager.default.removeItem(at: mixedArchive)
    try FileManager.default.copyItem(at: foreignArchive, to: mixedArchive)
    XCTAssertThrowsError(
      try validateReleaseBundleFixture(fixture: firstFixture, input: firstInput, bundle: firstBundle)
    ) { error in
      XCTAssertEqual(
        error as? TrainReleaseBundleError,
        .artifactMismatch(trainReleaseBundleArchiveObjectName))
    }
  }

  func testReleaseBundleValidationRejectsAForeignRootObject() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bundle = parent.appendingPathComponent("bundle", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseBundleFixture(fixture: fixture, input: input, output: bundle)
    try Data([1]).write(to: bundle.appendingPathComponent("foreign.bin"))

    XCTAssertThrowsError(
      try validateReleaseBundleFixture(fixture: fixture, input: input, bundle: bundle)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseBundleError, .unexpectedObject("foreign.bin"))
    }
  }

  func testReleaseBundleStagingRefusesAnExistingOutput() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bundle = parent.appendingPathComponent("bundle", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)

    XCTAssertThrowsError(
      try stageReleaseBundleFixture(fixture: fixture, input: input, output: bundle)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseBundleError, .outputConflict(bundle.path))
    }
  }

  func testMacOSDiskImageAttachesOnTheHost() throws {
    let fixture = try preparePackage()
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let parent = release.deletingLastPathComponent()
    let image = parent.appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: parent) }
    _ = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    let staged = try stageMacOSDiskImageFixture(
      fixture: fixture, input: input, release: release, output: image)

    let hdiutil = "/usr/bin/hdiutil"
    guard FileManager.default.fileExists(atPath: hdiutil) else {
      throw XCTSkip("hdiutil is unavailable on this host")
    }
    // The host is the consumer this artifact exists for: `verify` makes macOS
    // check every UDIF checksum over the image bytes, and attaching mounts the
    // MBR-partitioned FAT volume exactly as an operator's Mac would.
    try runHostTool(hdiutil, arguments: ["verify", image.path])
    let mount = parent.appendingPathComponent("mount")
    try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
    try runHostTool(
      hdiutil,
      arguments: ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, image.path])
    defer {
      let detach = Process()
      detach.executableURL = URL(fileURLWithPath: hdiutil)
      detach.arguments = ["detach", mount.path, "-quiet"]
      try? detach.run()
      detach.waitUntilExit()
    }

    let entries = try FileManager.default.contentsOfDirectory(atPath: mount.path)
    var sizes: [String: UInt64] = [:]
    for entry in entries {
      let attributes = try FileManager.default.attributesOfItem(
        atPath: mount.appendingPathComponent(entry).path)
      sizes[entry.lowercased()] = (attributes[.size] as? NSNumber)?.uint64Value
    }
    let expected = zip(
      trainReleaseLayoutObjectNames, staged.release.inventory.objectsInCanonicalOrder)
    for (name, object) in expected {
      XCTAssertEqual(sizes[name], object.size, "mounted \(name) size")
    }
    XCTAssertEqual(sizes.count, staged.release.inventory.objectsInCanonicalOrder.count + 1)
  }

  private func runHostTool(_ tool: String, arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    // Drain the pipe while the child runs so a verbose failure cannot
    // deadlock against a full pipe buffer; EOF arrives when the child exits.
    let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let output = String(decoding: outputData, as: UTF8.self)
      XCTFail("\(tool) \(arguments) failed with \(process.terminationStatus): \(output)")
      throw FixtureFailure.invalid
    }
  }

  func testMacOSDiskImageStagingAndValidationBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 128)
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let image = release.deletingLastPathComponent().appendingPathComponent("release.dmg")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    let stagedRelease = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    let bytes = stagedRelease.inventory.objectsInCanonicalOrder.reduce(UInt64(0)) { $0 + $1.size }
    let megabytes = Double(bytes) / (1024 * 1024)

    var start = Date()
    _ = try stageMacOSDiskImageFixture(fixture: fixture, input: input, release: release, output: image)
    let stagedElapsed = Date().timeIntervalSince(start)
    print(
      "macOS disk image staging benchmark: wrote \(megabytes) MB in \(stagedElapsed)s "
        + "(\(megabytes / stagedElapsed) MB/s)")
    start = Date()
    _ = try validateMacOSDiskImageFixture(fixture: fixture, input: input, image: image)
    let validationElapsed = Date().timeIntervalSince(start)
    print(
      "macOS disk image validation benchmark: checked \(megabytes) MB in \(validationElapsed)s "
        + "(\(megabytes / validationElapsed) MB/s)")
  }

  func testMacOSArchiveStagingAndValidationBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 128)
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let release = temporaryMediaRoot()
    let archive = release.deletingLastPathComponent().appendingPathComponent("release.zip")
    defer { try? FileManager.default.removeItem(at: release.deletingLastPathComponent()) }
    let stagedRelease = try stageReleaseFixture(fixture: fixture, input: input, output: release)
    let bytes = stagedRelease.inventory.objectsInCanonicalOrder.reduce(UInt64(0)) { $0 + $1.size }
    let megabytes = Double(bytes) / (1024 * 1024)

    var start = Date()
    _ = try stageMacOSArchiveFixture(fixture: fixture, input: input, release: release, output: archive)
    let stagedElapsed = Date().timeIntervalSince(start)
    print(
      "macOS archive staging benchmark: wrote \(megabytes) MB in \(stagedElapsed)s "
        + "(\(megabytes / stagedElapsed) MB/s)")
    start = Date()
    _ = try validateMacOSArchiveFixture(fixture: fixture, input: input, archive: archive)
    let validationElapsed = Date().timeIntervalSince(start)
    print(
      "macOS archive validation benchmark: checked \(megabytes) MB in \(validationElapsed)s "
        + "(\(megabytes / validationElapsed) MB/s)")
  }

  func testTrainReleaseLayoutStagingAndValidationBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 128)
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let output = temporaryMediaRoot()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }

    var start = Date()
    let staged = try stageReleaseFixture(fixture: fixture, input: input, output: output)
    let stagedElapsed = Date().timeIntervalSince(start)
    let bytes = staged.inventory.objectsInCanonicalOrder.reduce(UInt64(0)) { $0 + $1.size }
    let megabytes = Double(bytes) / (1024 * 1024)
    print(
      "release layout staging benchmark: wrote \(megabytes) MB in \(stagedElapsed)s "
        + "(\(megabytes / stagedElapsed) MB/s)")
    start = Date()
    _ = try validateReleaseFixture(fixture: fixture, input: input, output: output)
    let validationElapsed = Date().timeIntervalSince(start)
    print(
      "release layout validation benchmark: checked \(megabytes) MB in \(validationElapsed)s "
        + "(\(megabytes / validationElapsed) MB/s)")
    XCTAssertEqual(staged.train.systemRoot, fixture.targetRoot)
  }

  func testReleaseBundleStagingAndValidationBenchmark() throws {
    let fixture = try preparePackage(imageSectors: 128)
    defer { remove(fixture) }
    let input = try writeRecoveryInputs(targetRoot: fixture.targetRoot)
    defer { try? FileManager.default.removeItem(at: input.directory) }
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let bundle = parent.appendingPathComponent("bundle", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: parent) }

    var start = Date()
    let staged = try stageReleaseBundleFixture(fixture: fixture, input: input, output: bundle)
    let stagedElapsed = Date().timeIntervalSince(start)
    let bytes = staged.release.inventory.objectsInCanonicalOrder.reduce(UInt64(0)) { $0 + $1.size }
    let megabytes = Double(bytes) / (1024 * 1024)
    print(
      "release bundle staging benchmark: wrote \(megabytes) MB of release bytes in "
        + "\(stagedElapsed)s (\(megabytes / stagedElapsed) MB/s)")
    start = Date()
    _ = try validateReleaseBundleFixture(fixture: fixture, input: input, bundle: bundle)
    let validationElapsed = Date().timeIntervalSince(start)
    print(
      "release bundle validation benchmark: checked \(megabytes) MB of release bytes in "
        + "\(validationElapsed)s (\(megabytes / validationElapsed) MB/s)")
    XCTAssertEqual(staged.release.train.systemRoot, fixture.targetRoot)
  }
}
