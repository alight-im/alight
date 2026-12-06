import Foundation
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

private enum MirrorReleaseFixtureFailure: Error {
  case invalid
}

private final class MirrorReleaseFixtureAuthority: TrainPackageAuthority {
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

private final class MirrorReleaseCompositeAuthority: TrainPackageAuthority {
  var fixtures: [MirrorReleaseFixtureAuthority]

  init(fixtures: [MirrorReleaseFixtureAuthority]) {
    self.fixtures = fixtures
  }

  func authenticateBootSet(
    archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> BootSetClaims? {
    guard let kernel = kernelImageDigest(ofBootSet: archive),
      let fixture = fixtures.first(where: { $0.kernelDigest == kernel })
    else { return nil }
    return fixture.authenticateBootSet(archive: archive, signature: signature)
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

private func mirrorReleaseHash(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func mirrorReleaseSector(_ sector: UInt64, head: Bool = false) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes {
    bytes[index] = UInt8(
      truncatingIfNeeded: index * 31 + Int(truncatingIfNeeded: sector) * 17 + (head ? 7 : 0))
  }
  return bytes
}

private func mirrorReleaseDelta(
  targetRoot: Digest256, targetHead: UInt64, targetTail: UInt64,
  sectors: [UInt64: [UInt8]]
) throws -> [UInt8] {
  let extent = SystemDeltaExtent(
    baseRoot: .zero, baseTail: 2, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail)
  var header = [UInt8](repeating: 0, count: systemDeltaHeaderBytes)
  guard header.withUnsafeMutableBytes({ extent.writeHeader(into: $0) }) else {
    throw MirrorReleaseFixtureFailure.invalid
  }
  var output = header
  for sector in 2..<targetTail {
    guard let bytes = sectors[sector], bytes.count == systemSectorBytes else {
      throw MirrorReleaseFixtureFailure.invalid
    }
    output += bytes
  }
  return output
}

private func mirrorReleaseWholeImage(sectorCount: UInt64) throws -> (bytes: [UInt8], root: Digest256) {
  let targetTail = 2 + sectorCount
  let targetHead = targetTail - 1
  let head = mirrorReleaseSector(targetHead, head: true)
  let root = mirrorReleaseHash(head)
  var sectors: [UInt64: [UInt8]] = [:]
  for sector in 2..<targetTail {
    sectors[sector] = sector == targetHead ? head : mirrorReleaseSector(sector)
  }
  return (
    try mirrorReleaseDelta(
      targetRoot: root, targetHead: targetHead, targetTail: targetTail, sectors: sectors),
    root
  )
}

private func mirrorReleaseBootSet(
  slot: String, targetRoot: Digest256, architecture: KernelImageArchitecture
) throws -> [UInt8] {
  try packagingCompleteBootSet(slot: slot, targetRoot: targetRoot, architecture: architecture)
}

private func writeMirrorReleaseObject(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
  let url = root.appendingPathComponent(path)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(bytes).write(to: url)
}

private func mirrorReleaseManifest(
  train: TarwinTrainVersion, slot: BootSlot, bootSet: [UInt8], bootSignature: [UInt8],
  kernelDigest: Digest256, systemCallTable: Digest256, targetRoot: Digest256,
  deltaSize: UInt64, deltaDigest: Digest256
) throws -> [UInt8] {
  let manifest = TrainManifest(
    window: TrainWindow(first: train), slot: slot, kernelChanged: true,
    firmwareChanged: false, tarbootChanged: false, securityVersion: 7,
    bootSetSize: UInt64(bootSet.count), bootSetDigest: mirrorReleaseHash(bootSet),
    bootSetSignatureSize: UInt64(bootSignature.count),
    bootSetSignatureDigest: mirrorReleaseHash(bootSignature),
    kernelDigest: kernelDigest, systemCallTable: systemCallTable,
    baseRoot: .zero, targetRoot: targetRoot,
    deltaSize: deltaSize, deltaDigest: deltaDigest)
  guard let manifest else { throw MirrorReleaseFixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  guard record.withUnsafeMutableBytes({ manifest.encode(into: $0) }) else {
    throw MirrorReleaseFixtureFailure.invalid
  }
  return record
}

private struct MirrorReleasePackageFixture {
  var publication: URL
  var archive: String
  var authority: MirrorReleaseFixtureAuthority
  var targetRoot: Digest256
}

private func prepareMirrorReleasePackage(
  imageSectors: UInt64 = 2, architecture: KernelImageArchitecture = .aarch64
) throws -> MirrorReleasePackageFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let image = try mirrorReleaseWholeImage(sectorCount: imageSectors)
  let bootA = try mirrorReleaseBootSet(
    slot: "A", targetRoot: image.root, architecture: architecture)
  let bootB = try mirrorReleaseBootSet(
    slot: "B", targetRoot: image.root, architecture: architecture)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = try XCTUnwrap(bootA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let systemCallTable = mirrorReleaseHash([9])

  try writeMirrorReleaseObject(root, "BOOT-A.TIR", bootA)
  try writeMirrorReleaseObject(root, "BOOT-B.TIR", bootB)
  try writeMirrorReleaseObject(root, "BOOT-A.SIG", bootSignature)
  try writeMirrorReleaseObject(root, "BOOT-B.SIG", bootSignature)
  try writeMirrorReleaseObject(root, "IMAGE-A.TDL", image.bytes)
  try writeMirrorReleaseObject(root, "IMAGE-B.TDL", image.bytes)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let manifest = try mirrorReleaseManifest(
      train: train, slot: slot, bootSet: slot == .a ? bootA : bootB,
      bootSignature: bootSignature, kernelDigest: kernelDigest,
      systemCallTable: systemCallTable, targetRoot: image.root,
      deltaSize: UInt64(image.bytes.count), deltaDigest: mirrorReleaseHash(image.bytes))
    try writeMirrorReleaseObject(root, "TRAIN-\(letter).MAN", manifest)
    try writeMirrorReleaseObject(root, "TRAIN-\(letter).SIG", manifestSignature)
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  return MirrorReleasePackageFixture(
    publication: root, archive: archive,
    authority: MirrorReleaseFixtureAuthority(
      targetRoot: image.root, kernelDigest: kernelDigest, securityVersion: 7),
    targetRoot: image.root)
}

private func removeMirrorReleaseFixture(_ fixture: MirrorReleasePackageFixture) {
  try? FileManager.default.removeItem(at: fixture.publication)
  try? FileManager.default.removeItem(atPath: fixture.archive)
}

private func mirrorReleaseOutput() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
    .appendingPathComponent("mirror", isDirectory: true)
}

private func mirrorReleaseSources(
  _ fixture: MirrorReleasePackageFixture, prefix: String = "/trains/aarch64/"
) -> [TrainMirrorReleaseSource] {
  [TrainMirrorReleaseSource(releasePrefix: prefix, packagePath: fixture.archive)]
}

private func mirrorReleaseEvidenceOptions() -> TrainPublicationValidationOptions {
  TrainPublicationValidationOptions(
    trustedRoots: [
      TrustedSigningRoot(der: [1, 2, 3, 4], signerClass: .tesseraRelease)
    ],
    trust: .certified, bootDrivers: ["drivers/test"], revocations: nil,
    now: 1_800_000_000, securityFloor: 0)
}

private func mutateMirrorReleaseFile(_ url: URL, offset: UInt64 = 0) throws {
  let handle = try XCTUnwrap(FileHandle(forUpdatingAtPath: url.path))
  defer { try? handle.close() }
  try handle.seek(toOffset: offset)
  let byte = try XCTUnwrap(try handle.read(upToCount: 1))
  try handle.seek(toOffset: offset)
  try handle.write(contentsOf: Data([byte[0] ^ 0xff]))
  try handle.synchronize()
}

final class MirrorReleaseTests: XCTestCase {
  func testMirrorReleaseStagesAndValidatesEndToEnd() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)

    let staged = try stageTrainMirrorRelease(
      sources: sources, output: output.path, authority: fixture.authority)
    let validated = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: fixture.authority)

    XCTAssertEqual(validated.catalog, staged.catalog)
    XCTAssertEqual(validated.trains, staged.trains)
    XCTAssertEqual(validated.publicationBytes, staged.publicationBytes)
    XCTAssertEqual(validated.metadataBytes, staged.metadataBytes)
    XCTAssertEqual(validated.treeBytes, staged.treeBytes)
    XCTAssertEqual(validated.treeDigest, staged.treeDigest)
    XCTAssertNotEqual(staged.treeDigest, .zero)
    XCTAssertEqual(
      staged.treeBytes,
      staged.publicationBytes + staged.metadataBytes + staged.catalogBytes)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: output.appendingPathComponent(trainReleaseCatalogObjectName).path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: output.appendingPathComponent("trains/aarch64/train.trm").path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: output.appendingPathComponent("trains/aarch64/objects/IMAGE-A.TDL").path))
  }

  func testMirrorReleaseTreeDigestBindsNamespaceAndObjectBytes() throws {
    let fixture = try prepareMirrorReleasePackage()
    let largerFixture = try prepareMirrorReleasePackage(imageSectors: 3)
    defer {
      removeMirrorReleaseFixture(fixture)
      removeMirrorReleaseFixture(largerFixture)
    }
    let baseOutput = mirrorReleaseOutput()
    let renamedOutput = mirrorReleaseOutput()
    let largerOutput = mirrorReleaseOutput()
    defer {
      try? FileManager.default.removeItem(at: baseOutput.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: renamedOutput.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: largerOutput.deletingLastPathComponent())
    }

    let base = try stageTrainMirrorRelease(
      sources: mirrorReleaseSources(fixture), output: baseOutput.path,
      authority: fixture.authority)
    let renamed = try stageTrainMirrorRelease(
      sources: mirrorReleaseSources(fixture, prefix: "/mirror/aarch64/"),
      output: renamedOutput.path, authority: fixture.authority)
    let larger = try stageTrainMirrorRelease(
      sources: mirrorReleaseSources(largerFixture), output: largerOutput.path,
      authority: largerFixture.authority)

    XCTAssertNotEqual(renamed.treeDigest, base.treeDigest)
    XCTAssertNotEqual(larger.treeDigest, base.treeDigest)
    XCTAssertGreaterThan(larger.treeBytes, base.treeBytes)
  }

  func testMirrorReleaseValidationEvidenceReproducesFromRepeatValidation() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    let options = mirrorReleaseEvidenceOptions()

    let first = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: fixture.authority)
    let second = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: fixture.authority)
    let firstEvidence = try makeTrainMirrorReleaseValidationEvidence(
      report: first, options: options)
    let secondEvidence = try makeTrainMirrorReleaseValidationEvidence(
      report: second, options: options)
    XCTAssertEqual(secondEvidence, firstEvidence)
    XCTAssertEqual(firstEvidence.trainPopulation?.count, 1)

    let evidencePath = output.deletingLastPathComponent()
      .appendingPathComponent("validation.tvv").path
    try emitTrainValidationEvidence(firstEvidence, output: evidencePath)
    XCTAssertEqual(
      try checkTrainValidationEvidence(path: evidencePath, expected: secondEvidence),
      firstEvidence)
    XCTAssertEqual(
      FileManager.default.contents(atPath: evidencePath)?.count,
      trainValidationEvidenceV2Bytes)
  }

  func testMirrorReleaseStagesMultipleArchitecturesInCanonicalCatalogOrder() throws {
    let armFixture = try prepareMirrorReleasePackage(architecture: .aarch64)
    let x64Fixture = try prepareMirrorReleasePackage(architecture: .x64)
    defer {
      removeMirrorReleaseFixture(armFixture)
      removeMirrorReleaseFixture(x64Fixture)
    }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = [
      TrainMirrorReleaseSource(releasePrefix: "/trains/x64/", packagePath: x64Fixture.archive),
      TrainMirrorReleaseSource(releasePrefix: "/trains/aarch64/", packagePath: armFixture.archive),
    ]

    let authority = MirrorReleaseCompositeAuthority(fixtures: [
      armFixture.authority, x64Fixture.authority,
    ])
    let staged = try stageTrainMirrorRelease(
      sources: sources, output: output.path, authority: authority)
    let validated = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: authority)

    XCTAssertEqual(
      staged.catalog.entries.map(\.releasePrefix),
      ["/trains/aarch64/", "/trains/x64/"])
    XCTAssertEqual(
      staged.catalog.entries.map(\.kernelArchitecture), [.aarch64, .x64])
    XCTAssertEqual(validated.catalog, staged.catalog)
    XCTAssertEqual(validated.treeDigest, staged.treeDigest)
    let evidence = try makeTrainMirrorReleaseValidationEvidence(
      report: validated, options: mirrorReleaseEvidenceOptions())
    XCTAssertEqual(evidence.trainPopulation?.count, 2)
    XCTAssertNotEqual(try XCTUnwrap(evidence.trainPopulation).digest, .zero)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: output.appendingPathComponent("trains/x64/objects/IMAGE-A.TDL").path))
  }

  func testMirrorReleaseRejectsAForeignRootObject() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    try Data([0]).write(to: output.appendingPathComponent("spurious"))

    XCTAssertThrowsError(
      try validateTrainMirrorRelease(
        sources: sources, mirror: output.path, authority: fixture.authority)
    ) { error in
      guard case TrainMirrorLayoutError.unexpectedObject = error else {
        return XCTFail("expected a foreign-object failure, got \(error)")
      }
    }
  }

  func testMirrorReleaseRejectsTamperedMetadata() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    try mutateMirrorReleaseFile(output.appendingPathComponent("trains/aarch64/train.trm"))

    XCTAssertThrowsError(
      try validateTrainMirrorRelease(
        sources: sources, mirror: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(
        error as? TrainMirrorReleaseError,
        .metadataMismatch("/trains/aarch64/"))
    }
  }

  func testMirrorReleaseRejectsTamperedCatalog() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    try mutateMirrorReleaseFile(output.appendingPathComponent(trainReleaseCatalogObjectName))

    XCTAssertThrowsError(
      try validateTrainMirrorRelease(
        sources: sources, mirror: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorReleaseError, .catalogMismatch)
    }
  }

  func testMirrorReleaseRejectsAMissingPublicationObject() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    try FileManager.default.removeItem(
      at: output.appendingPathComponent("trains/aarch64/objects/IMAGE-A.TDL"))

    XCTAssertThrowsError(
      try validateTrainMirrorRelease(
        sources: sources, mirror: output.path, authority: fixture.authority)
    ) { error in
      guard case TrainMirrorLayoutError.missingObject = error else {
        return XCTFail("expected a missing-object failure, got \(error)")
      }
    }
  }

  func testMirrorReleaseRejectsNestedPrefixesBeforeWriting() throws {
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = [
      TrainMirrorReleaseSource(releasePrefix: "/trains/", packagePath: "missing-a"),
      TrainMirrorReleaseSource(releasePrefix: "/trains/aarch64/", packagePath: "missing-b"),
    ]

    XCTAssertThrowsError(
      try stageTrainMirrorRelease(
        sources: sources, output: output.path,
        authority: MirrorReleaseFixtureAuthority(
          targetRoot: .zero, kernelDigest: .zero, securityVersion: 0))
    ) { error in
      guard case TrainMirrorReleaseError.invalidArguments = error else {
        return XCTFail("expected invalid arguments, got \(error)")
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
  }

  func testMirrorReleaseStagingRefusesExistingOutputWithoutReplacingIt() throws {
    let fixture = try prepareMirrorReleasePackage()
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)
    _ = try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)

    XCTAssertThrowsError(
      try stageTrainMirrorRelease(sources: sources, output: output.path, authority: fixture.authority)
    ) { error in
      XCTAssertEqual(error as? TrainMirrorReleaseError, .outputConflict(output.path))
    }
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: output.appendingPathComponent(trainReleaseCatalogObjectName).path))
  }

  func testMirrorReleaseStagingAndValidationBenchmark() throws {
    let fixture = try prepareMirrorReleasePackage(imageSectors: 513)
    defer { removeMirrorReleaseFixture(fixture) }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let sources = mirrorReleaseSources(fixture)

    var start = Date()
    let staged = try stageTrainMirrorRelease(
      sources: sources, output: output.path, authority: fixture.authority)
    let stagedSeconds = Date().timeIntervalSince(start)
    start = Date()
    let validated = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: fixture.authority)
    let validatedSeconds = Date().timeIntervalSince(start)
    let megabytes = Double(staged.publicationBytes) / (1024 * 1024)
    print(
      "mirror release benchmark: staged \(megabytes) MB in \(stagedSeconds)s, "
        + "validated in \(validatedSeconds)s")
    XCTAssertEqual(validated.publicationBytes, staged.publicationBytes)
  }

  /// The operation-level signal of parallel per-release authentication: one
  /// mirror tree of several trains stages and validates in one pass whose
  /// durations release CI reads against the sum of the trains' bytes, while
  /// the resulting tree and report stay exactly the canonical contract.
  func testMirrorReleaseParallelMultiTrainBenchmark() throws {
    let armFixture = try prepareMirrorReleasePackage(imageSectors: 257, architecture: .aarch64)
    let x64Fixture = try prepareMirrorReleasePackage(imageSectors: 257, architecture: .x64)
    defer {
      removeMirrorReleaseFixture(armFixture)
      removeMirrorReleaseFixture(x64Fixture)
    }
    let output = mirrorReleaseOutput()
    defer { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
    let authority = MirrorReleaseCompositeAuthority(fixtures: [
      armFixture.authority, x64Fixture.authority,
    ])
    let sources = [
      TrainMirrorReleaseSource(releasePrefix: "/trains/x64/", packagePath: x64Fixture.archive),
      TrainMirrorReleaseSource(releasePrefix: "/trains/aarch64/", packagePath: armFixture.archive),
    ]

    var start = Date()
    let staged = try stageTrainMirrorRelease(
      sources: sources, output: output.path, authority: authority)
    let stagedSeconds = Date().timeIntervalSince(start)
    start = Date()
    let validated = try validateTrainMirrorRelease(
      sources: sources, mirror: output.path, authority: authority)
    let validatedSeconds = Date().timeIntervalSince(start)
    let megabytes = Double(staged.publicationBytes) / (1024 * 1024)
    print(
      "mirror release parallel benchmark: staged \(megabytes) MB across "
        + "\(sources.count) trains in \(stagedSeconds)s, validated in \(validatedSeconds)s")
    XCTAssertEqual(validated.catalog, staged.catalog)
    XCTAssertEqual(validated.publicationBytes, staged.publicationBytes)
  }
}
