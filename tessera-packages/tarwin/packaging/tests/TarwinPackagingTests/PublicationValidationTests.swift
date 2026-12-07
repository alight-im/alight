import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

private enum FixtureFailure: Error {
  case invalid
}

private final class FixtureAuthority: TrainPackageAuthority {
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

private func digestHex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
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
  try packagingCompleteBootSet(slot: slot, targetRoot: targetRoot)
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
  targetRoot: Digest256, deltaSize: UInt64, deltaDigest: Digest256,
  window: TrainWindow? = nil
) throws -> [UInt8] {
  let window = window ?? TrainWindow(first: train)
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

private struct PublicationFixture {
  var root: URL
  var authority: FixtureAuthority
  var reportLine: String
}

private func preparePublication(
  includeDeltaEdition: Bool = true, slotBArchitecture: KernelImageArchitecture = .aarch64,
  window: TrainWindow? = nil
) throws -> PublicationFixture {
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
  let baseRoot = sha256([UInt8]("earlier base".utf8))
  let delta = try makeDelta(
    baseRoot: baseRoot, baseTail: 3, targetRoot: targetRoot, targetHead: 3, targetTail: 4,
    sectors: [3: head])

  let bootA = try makeBootSet(slot: "A", targetRoot: targetRoot)
  let bootB = try packagingCompleteBootSet(
    slot: "B", targetRoot: targetRoot, architecture: slotBArchitecture)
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
      targetRoot: targetRoot, deltaSize: UInt64(wholeDelta.count), deltaDigest: sha256(wholeDelta),
      window: window)
    try write(root, "TRAIN-\(letter).MAN", manifest)
    try write(root, "TRAIN-\(letter).SIG", manifestSignature)
  }

  if includeDeltaEdition {
    let edition = "FROM-" + digestHex(baseRoot)
    try write(root, edition + "/IMAGE-A.TDL", delta)
    try write(root, edition + "/IMAGE-B.TDL", delta)
    for slot in [BootSlot.a, BootSlot.b] {
      let letter = slot == .a ? "A" : "B"
      let bootSet = slot == .a ? bootA : bootB
      let manifest = try makeManifest(
        train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
        kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: baseRoot,
        targetRoot: targetRoot, deltaSize: UInt64(delta.count), deltaDigest: sha256(delta),
        window: window)
      try write(root, edition + "/TRAIN-\(letter).MAN", manifest)
      try write(root, edition + "/TRAIN-\(letter).SIG", manifestSignature)
    }
  }

  let authority = FixtureAuthority(
    targetRoot: targetRoot, kernelDigest: kernelDigest, securityVersion: 7)
  return PublicationFixture(
    root: root, authority: authority,
    reportLine: "26.11.1 \(digestHex(targetRoot)) 7 \(wholeDelta.count) \(includeDeltaEdition ? 1 : 0)")
}

private func writeLargeDelta(
  to url: URL, targetRoot: Digest256, head: [UInt8], sectorCount: Int
) throws -> (size: UInt64, digest: Digest256) {
  guard sectorCount > 0 else { throw FixtureFailure.invalid }
  let baseTail: UInt64 = 2
  let targetHead = baseTail + UInt64(sectorCount) - 1
  let targetTail = baseTail + UInt64(sectorCount)
  let extent = SystemDeltaExtent(
    baseRoot: .zero, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail)
  var header = [UInt8](repeating: 0, count: systemDeltaHeaderBytes)
  guard header.withUnsafeMutableBytes({ extent.writeHeader(into: $0) }) else {
    throw FixtureFailure.invalid
  }
  try? FileManager.default.removeItem(at: url)
  guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
    throw FixtureFailure.invalid
  }
  let handle = try FileHandle(forWritingTo: url)
  defer { try? handle.close() }
  var hash = SHA256()
  func writePiece(_ bytes: [UInt8]) throws {
    bytes.withUnsafeBytes { hash.update($0) }
    try handle.write(contentsOf: bytes)
  }
  try writePiece(header)
  var sectorBytes = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<sectorCount {
    if baseTail + UInt64(index) == targetHead {
      sectorBytes = head
    } else {
      let value = UInt64(index).littleEndian
      for byte in 0..<8 { sectorBytes[byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8)) }
    }
    try writePiece(sectorBytes)
  }
  return (UInt64(systemDeltaHeaderBytes + sectorCount * systemSectorBytes), hash.finish())
}

private func remove(_ root: URL) {
  try? FileManager.default.removeItem(at: root)
}

final class PublicationValidationTests: XCTestCase {
  func testACompletePublicationValidates() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let report = try validateTrainPublication(
      directory: fixture.root, authority: fixture.authority,
      artifactDrivers: [packagingBootDriverPath])
    let line = "\(report.train.year).\(report.train.month).\(report.train.week) "
      + "\(digestHex(report.systemRoot)) \(report.securityVersion) \(report.wholeImageBytes) "
      + "\(report.deltaBases.count)"
    XCTAssertEqual(line, fixture.reportLine)
    XCTAssertEqual(report.kernelArchitecture, .aarch64)
    XCTAssertTrue(report.kernelChanged)
    XCTAssertFalse(report.firmwareChanged)
    XCTAssertFalse(report.tarbootChanged)
    XCTAssertEqual(report.trainWindow.current, report.train)
  }

  func testAAndBKernelArchitecturesMustMatch() throws {
    let fixture = try preparePublication(includeDeltaEdition: false, slotBArchitecture: .x64)
    defer { remove(fixture.root) }
    XCTAssertThrowsError(
      try validateTrainPublication(
        directory: fixture.root, authority: fixture.authority,
        artifactDrivers: [packagingBootDriverPath])
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError,
        .bootSetMismatch("A and B kernel architectures differ"))
    }
  }

  func testAWrongDriverImageRoleIsRejected() throws {
    let root = [UInt8](repeating: 1, count: 32).withUnsafeBytes { Digest256($0, at: 0) }
    let archive = try packagingCompleteBootSet(
      slot: "A", targetRoot: root, driver: packagingBootSetImage(.systemExecutable))
    switch checkBootSetArtifact(
      archive, driverNames: [packagingBootDriverPath], label: "test")
    {
    case .success:
      XCTFail("a system executable must not verify as the boot driver")
    case .failure:
      break
    }
  }

  func testASecurityFloorAboveTheTrainIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    XCTAssertThrowsError(
      try validateTrainPublication(
        directory: fixture.root, authority: fixture.authority, securityFloor: 8)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError,
        .bootSetMismatch("security version is below the floor"))
    }
  }

  func testAnOversizedManifestSignatureIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    try write(fixture.root, "TRAIN-A.SIG", [UInt8](repeating: 1, count: trainSignatureCapacity + 1))
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .manifestSignature("TRAIN-A.SIG"))
    }
  }

  func testADifferingSlotImageIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    var damaged = try Data(contentsOf: fixture.root.appendingPathComponent("IMAGE-B.TDL"))
    damaged[damaged.count - 1] ^= 1
    try damaged.write(to: fixture.root.appendingPathComponent("IMAGE-B.TDL"), options: .atomic)
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError,
        .imageMismatch("IMAGE-A.TDL/IMAGE-B.TDL"))
    }
  }

  func testAnIncompletePublicationObjectIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    try write(fixture.root, "TRAIN-A.MAN.partial", [1])
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .incompleteObject("TRAIN-A.MAN.partial"))
    }
  }

  func testAForeignPublicationObjectIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    try write(fixture.root, "release-notes.txt", [1])
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .foreignObject("release-notes.txt"))
    }
  }

  func testAForeignEditionObjectIsRejected() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    let edition = try XCTUnwrap(entries.first { $0.hasPrefix("FROM-") })
    try write(fixture.root, edition + "/notes.txt", [1])
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .foreignObject(edition + "/notes.txt"))
    }
  }

  func testAPublicationObjectMayNotBeADirectory() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let object = fixture.root.appendingPathComponent("BOOT-A.TIR")
    try FileManager.default.removeItem(at: object)
    try FileManager.default.createDirectory(at: object, withIntermediateDirectories: false)
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .nonRegularObject("BOOT-A.TIR"))
    }
  }

  func testMoreThanFiftyTwoDeltaEditionsAreRejectedBeforeTheirObjectsAreRead() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    // The fixture already carries one valid edition. Empty well-formed
    // directory names are enough for the rest because the window bound is a
    // namespace failure: validation must stop before opening their objects.
    for index in 1...52 {
      let name = "FROM-" + String(format: "%064x", index)
      try FileManager.default.createDirectory(
        at: fixture.root.appendingPathComponent(name), withIntermediateDirectories: false)
    }
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainPublicationValidationError, .tooManyDeltaEditions(53))
    }
  }

  func testADeltaEditionMustNameItsBaseRoot() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    let edition = try XCTUnwrap(entries.first { $0.hasPrefix("FROM-") })
    let renamed = "FROM-" + String(repeating: "1", count: 64)
    try FileManager.default.moveItem(
      at: fixture.root.appendingPathComponent(edition),
      to: fixture.root.appendingPathComponent(renamed))
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      guard case .manifestMismatch(let detail)? = error as? TrainPublicationValidationError,
        detail.hasSuffix("base root")
      else {
        return XCTFail("expected a base-root manifest mismatch, got \(error)")
      }
    }
  }

  func testTheWholeImageBaseIsNotADeltaEditionDirectory() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    let edition = try XCTUnwrap(entries.first { $0.hasPrefix("FROM-") })
    let renamed = "FROM-" + String(repeating: "0", count: 64)
    try FileManager.default.moveItem(
      at: fixture.root.appendingPathComponent(edition),
      to: fixture.root.appendingPathComponent(renamed))
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      guard case .malformedEditionDirectory = error as? TrainPublicationValidationError else {
        return XCTFail("expected malformed-edition refusal, got \(error)")
      }
    }
  }

  func testADeltaEditionsUpdateFactsMustBeTheRootTrains() throws {
    let fixture = try preparePublication()
    defer { remove(fixture.root) }
    let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    let edition = try XCTUnwrap(entries.first { $0.hasPrefix("FROM-") })
    let manifestPath = fixture.root.appendingPathComponent(edition + "/TRAIN-A.MAN")
    var manifest = try Data(contentsOf: manifestPath)
    manifest[5] ^= 2
    try manifest.write(to: manifestPath, options: .atomic)
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      guard case .manifestMismatch = error as? TrainPublicationValidationError else {
        return XCTFail("expected train mismatch refusal, got \(error)")
      }
    }
  }

  func testExplicitRevocationsMustBelongToTheTrainBeingValidated() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let other = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 2))
    var options = TrainPublicationValidationOptions(
      trustedRoots: [TrustedSigningRoot(der: [1, 2, 3, 4], signerClass: .tesseraRelease)],
      trust: .certified, bootDrivers: ["drivers/nvme"], revocations: nil, now: 1_800_000_000)
    options.revocations = emptyRevocations(train: other)

    var authorityBodyEntered = false
    XCTAssertThrowsError(
      try withPlatformAuthority(options: options, train: train, signatureBytes: 64) { _ in
        authorityBodyEntered = true
        return true
      }
    ) { error in
      guard case .invalidOptions = error as? TrainPublicationValidationError else {
        return XCTFail("expected revocation train refusal, got \(error)")
      }
    }
    XCTAssertFalse(authorityBodyEntered)
  }

  func testADeltaEditionsSignedWindowMustBeTheRootTrains() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let earliest = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 3))
    let window = try XCTUnwrap(
      [earliest, previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let fixture = try preparePublication(window: window)
    defer { remove(fixture.root) }
    let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    let edition = try XCTUnwrap(entries.first { $0.hasPrefix("FROM-") })
    let manifestPath = fixture.root.appendingPathComponent(edition + "/TRAIN-A.MAN")
    var manifest = try Data(contentsOf: manifestPath)
    // Byte 234 is the first window train's week in the signed manifest
    // contract. This remains a valid strictly ascending window, just not the
    // root train's.
    manifest[234] = 2
    try manifest.write(to: manifestPath, options: .atomic)
    XCTAssertThrowsError(
      try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    ) { error in
      guard case .manifestMismatch = error as? TrainPublicationValidationError else {
        return XCTFail("expected train mismatch refusal, got \(error)")
      }
    }
  }
}

final class LargePublicationBenchmarkTests: XCTestCase {
  func testValidationThroughput() throws {
    let fixture = try preparePublication(includeDeltaEdition: false)
    defer { remove(fixture.root) }
    var head = [UInt8](repeating: 0, count: systemSectorBytes)
    for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
    let targetRoot = sha256(head)
    let imageA = fixture.root.appendingPathComponent("IMAGE-A.TDL")
    let imageB = fixture.root.appendingPathComponent("IMAGE-B.TDL")
    let sectorCount = 8192
    let large = try writeLargeDelta(to: imageA, targetRoot: targetRoot, head: head, sectorCount: sectorCount)
    try FileManager.default.removeItem(at: imageB)
    try FileManager.default.copyItem(at: imageA, to: imageB)

    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let bootA = try Data(contentsOf: fixture.root.appendingPathComponent("BOOT-A.TIR"))
    let bootB = try Data(contentsOf: fixture.root.appendingPathComponent("BOOT-B.TIR"))
    let bootSignature = [UInt8]([11, 12, 13, 14])
    let manifestSignature = [UInt8]([21, 22, 23, 24])
    let systemCallTable = sha256([9])
    for slot in [BootSlot.a, BootSlot.b] {
      let letter = slot == .a ? "A" : "B"
      let bootSet = [UInt8](slot == .a ? bootA : bootB)
      let manifest = try makeManifest(
        train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
        kernelDigest: fixture.authority.kernelDigest, systemCallTable: systemCallTable,
        baseRoot: .zero, targetRoot: targetRoot, deltaSize: large.size, deltaDigest: large.digest)
      try write(fixture.root, "TRAIN-\(letter).MAN", manifest)
      try write(fixture.root, "TRAIN-\(letter).SIG", manifestSignature)
    }

    let start = Date()
    let report = try validateTrainPublication(directory: fixture.root, authority: fixture.authority)
    let elapsed = Date().timeIntervalSince(start)
    let megabytes = Double(large.size * 2) / (1024 * 1024)
    print(
      "TarwinPackaging validation benchmark: \(megabytes) MiB in \(elapsed) s "
        + "(\(megabytes / elapsed) MiB/s)"
    )
    XCTAssertEqual(report.wholeImageBytes, large.size)
    XCTAssertTrue(report.deltaBases.isEmpty)
  }
}
