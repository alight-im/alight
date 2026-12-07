import Foundation
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

// Served-mirror discovery validation tests. The loopback mirror serves the
// two discovery documents - `catalog.trc` at the document root and the
// canonical metadata at `<prefix>train.trm` - exactly or with one
// deliberate violation, and validation runs against it through the real
// socket transport. The fixture metadata and catalog are derived with the
// package's own emission logic because derivation is proven in
// `TrainReleaseMetadataTests` and `TrainReleaseCatalogTests`; what these
// tests prove is the served-document chain of comparisons.

private enum DiscoveryFixtureFailure: Error {
  case invalid
}

struct DiscoveryPackage {
  var publication: URL
  var archive: String
  var authority: MirrorFixtureAuthority
}

func removeDiscoveryPackage(_ package: DiscoveryPackage) {
  try? FileManager.default.removeItem(at: package.publication)
  try? FileManager.default.removeItem(atPath: package.archive)
}

// One authenticated whole-image train package whose boot sets carry real
// linked kernel images: metadata derivation reads the kernel architecture
// from the kernel members, so the discovery chain cannot be exercised with
// placeholder bytes.
func prepareDiscoveryPackage(
  architecture: KernelImageArchitecture = .aarch64, week: UInt8 = 1
) throws -> DiscoveryPackage {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: week))
  let zeroSector = [UInt8](repeating: 0, count: systemSectorBytes)
  var head = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
  let targetRoot = mirrorSha256(head)
  let baseTail: UInt64 = 2
  let targetTail = baseTail + 2
  let targetHead = targetTail - 1
  let wholeDelta = try mirrorMakeDelta(
    baseRoot: .zero, baseTail: baseTail, targetRoot: targetRoot,
    targetHead: targetHead, targetTail: targetTail,
    sectors: [targetHead: head, baseTail: zeroSector])
  let bootA = try packagingCompleteBootSet(
    slot: "A", targetRoot: targetRoot, architecture: architecture)
  let bootB = try packagingCompleteBootSet(
    slot: "B", targetRoot: targetRoot, architecture: architecture)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = try XCTUnwrap(bootA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let systemCallTable = mirrorSha256([9])

  try mirrorWrite(root, "BOOT-A.TIR", bootA)
  try mirrorWrite(root, "BOOT-B.TIR", bootB)
  try mirrorWrite(root, "BOOT-A.SIG", bootSignature)
  try mirrorWrite(root, "BOOT-B.SIG", bootSignature)
  try mirrorWrite(root, "IMAGE-A.TDL", wholeDelta)
  try mirrorWrite(root, "IMAGE-B.TDL", wholeDelta)
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let bootSet = slot == .a ? bootA : bootB
    let manifest = try mirrorMakeManifest(
      train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
      kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: .zero,
      targetRoot: targetRoot, deltaSize: UInt64(wholeDelta.count),
      deltaDigest: mirrorSha256(wholeDelta))
    try mirrorWrite(root, "TRAIN-\(letter).MAN", manifest)
    try mirrorWrite(root, "TRAIN-\(letter).SIG", manifestSignature)
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  return DiscoveryPackage(
    publication: root, archive: archive,
    authority: MirrorFixtureAuthority(
      targetRoot: targetRoot, kernelDigest: kernelDigest, securityVersion: 7))
}

private struct DiscoveryFixture {
  var package: DiscoveryPackage
  var metadata: TrainReleaseMetadata
  var encodedMetadata: [UInt8]
  var catalog: TrainReleaseCatalog
  var encodedCatalog: [UInt8]
  var releasePrefix: String
}

private func prepareDiscoveryFixture(releasePrefix: String = "/release/") throws
  -> DiscoveryFixture
{
  let package = try prepareDiscoveryPackage()
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let contents = try extractTrainPackage(path: package.archive, directory: extraction.path)
  let metadata = try deriveTrainReleaseMetadata(contents: contents) { entry in
    var url = extraction
    for component in entry.path.split(separator: "/") {
      url.appendPathComponent(String(component))
    }
    guard let data = FileManager.default.contents(atPath: url.path)
    else { throw DiscoveryFixtureFailure.invalid }
    return [UInt8](data)
  }
  let encodedMetadata = encodeTrainReleaseMetadata(metadata)
  let catalog = try makeTrainReleaseCatalog(inputs: [
    TrainReleaseCatalogInput(releasePrefix: releasePrefix, encodedMetadata: encodedMetadata)
  ])
  return DiscoveryFixture(
    package: package, metadata: metadata, encodedMetadata: encodedMetadata,
    catalog: catalog, encodedCatalog: encodeTrainReleaseCatalog(catalog),
    releasePrefix: releasePrefix)
}

private func serveDiscovery(
  _ fixture: DiscoveryFixture,
  metadataBehavior: MirrorBehavior = .exact,
  catalogBytes: [UInt8]? = nil,
  catalogBehavior: MirrorBehavior = .exact
) throws -> MirrorServer {
  let server = MirrorServer(prefix: "/")
  server.publish(
    "release/train.trm", bytes: fixture.encodedMetadata, behavior: metadataBehavior)
  server.publish(
    "catalog.trc", bytes: catalogBytes ?? fixture.encodedCatalog, behavior: catalogBehavior)
  try server.start()
  return server
}

private func validateDiscovery(
  _ fixture: DiscoveryFixture, server: MirrorServer, root: String = "/"
) throws -> TrainMirrorDiscoveryReport {
  try validateTrainMirrorDiscovery(
    package: fixture.package.archive, host: "127.0.0.1", port: server.port,
    root: root, releasePrefix: fixture.releasePrefix,
    authority: fixture.package.authority)
}

final class MirrorDiscoveryTests: XCTestCase {
  func testServedDiscoveryChainValidates() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(fixture)
    defer { server.stop() }
    let report = try validateDiscovery(fixture, server: server)
    XCTAssertEqual(report.catalogEntries, 1)
    XCTAssertEqual(report.catalogEntry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.metadataBytes, UInt64(fixture.encodedMetadata.count))
    XCTAssertEqual(report.catalogBytes, UInt64(fixture.encodedCatalog.count))
    XCTAssertEqual(report.metadata, fixture.metadata)
    XCTAssertNotEqual(report.documentDigest, .zero)
    let archiveURL = URL(fileURLWithPath: fixture.package.archive)
    let artifact = try XCTUnwrap(exactPackagingFileBytesAndDigest(archiveURL, archiveURL))
    let packageEvidence = TrainValidationSubjectEvidence(
      bytes: artifact.bytes, digest: artifact.digest)
    XCTAssertEqual(report.train.package, packageEvidence)
    let evidence = try makeTrainMirrorDiscoveryValidationEvidence(
      report: report,
      options: TrainPublicationValidationOptions(
        trustedRoots: [TrustedSigningRoot(der: [1, 2, 3], signerClass: .tesseraRelease)],
        trust: .certified, bootDrivers: ["drivers/nvme"], revocations: nil,
        now: 1_800_000_000, securityFloor: 0))
    XCTAssertEqual(evidence.trainPackageObject, packageEvidence)
  }

  func testCatalogWithUnrelatedReleasesStillValidates() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    // A mirror normally carries several trains: entries validation does
    // not consult must not disturb the chain of this release. The other
    // entry is structurally valid for a newer train the fixture does not
    // carry.
    let entry = fixture.catalog.entries[0]
    let newer = try XCTUnwrap(
      TarwinTrainVersion(year: entry.train.year, month: entry.train.month, week: 2))
    let unrelated = TrainReleaseCatalogEntry(
      releasePrefix: "/newer/", train: newer,
      securityVersion: entry.securityVersion, kernelArchitecture: entry.kernelArchitecture,
      systemRoot: entry.systemRoot, packageDigest: entry.packageDigest,
      packageBytes: entry.packageBytes, metadataBytes: entry.metadataBytes,
      metadataDigest: entry.metadataDigest)
    // Canonical order is newer trains first within one architecture.
    let catalog = TrainReleaseCatalog(entries: [unrelated, entry])
    let server = try serveDiscovery(
      fixture, catalogBytes: encodeTrainReleaseCatalog(catalog))
    defer { server.stop() }
    let report = try validateDiscovery(fixture, server: server)
    XCTAssertEqual(report.catalogEntries, 2)
    XCTAssertEqual(report.catalogEntry.releasePrefix, fixture.releasePrefix)
  }

  func testTamperedMetadataDocumentFails() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(fixture, metadataBehavior: .tamper)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.metadataMismatch = error else {
        return XCTFail("expected metadataMismatch, got \(error)")
      }
    }
  }

  func testConflictingMetadataContentLengthsFailFraming() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(
      fixture, metadataBehavior: .conflictingDocumentLengths)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.documentFraming = error else {
        return XCTFail("expected documentFraming, got \(error)")
      }
    }
  }

  func testSignedMetadataContentLengthFailsFraming() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(fixture, metadataBehavior: .signedDocumentLength)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.documentFraming = error else {
        return XCTFail("expected documentFraming, got \(error)")
      }
    }
  }

  func testMissingCatalogDocumentFails() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(fixture, catalogBehavior: .missing)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.documentStatus(_, 404) = error else {
        return XCTFail("expected documentStatus 404, got \(error)")
      }
    }
  }

  func testMalformedCatalogDocumentFails() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(
      fixture, catalogBytes: [UInt8]("not a catalog at all".utf8))
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.catalogMalformed = error else {
        return XCTFail("expected catalogMalformed, got \(error)")
      }
    }
  }

  func testCatalogWithoutTheReleasePrefixFails() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    // A structurally valid catalog of one other release carries no entry
    // for this prefix.
    let other = try makeTrainReleaseCatalog(inputs: [
      TrainReleaseCatalogInput(releasePrefix: "/other/", encodedMetadata: fixture.encodedMetadata)
    ])
    let server = try serveDiscovery(
      fixture, catalogBytes: encodeTrainReleaseCatalog(other))
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.catalogEntryMissing = error else {
        return XCTFail("expected catalogEntryMissing, got \(error)")
      }
    }
  }

  func testCatalogEntryMetadataBindingIsChecked() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    // A catalog entry for the right prefix whose metadata digest is not
    // the served document's digest decodes fine but must fail validation.
    let entry = fixture.catalog.entries[0]
    var wrongDigest = [UInt8](repeating: 0, count: 32)
    wrongDigest[0] = 0xff
    let rebound = TrainReleaseCatalogEntry(
      releasePrefix: entry.releasePrefix, train: entry.train,
      securityVersion: entry.securityVersion, kernelArchitecture: entry.kernelArchitecture,
      systemRoot: entry.systemRoot, packageDigest: entry.packageDigest,
      packageBytes: entry.packageBytes, metadataBytes: entry.metadataBytes,
      metadataDigest: wrongDigest.withUnsafeBytes { Digest256($0, at: 0) })
    let catalog = TrainReleaseCatalog(entries: [rebound])
    let server = try serveDiscovery(
      fixture, catalogBytes: encodeTrainReleaseCatalog(catalog))
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.catalogMetadataBinding = error else {
        return XCTFail("expected catalogMetadataBinding, got \(error)")
      }
    }
  }

  func testCatalogEntryTrainFactsAreChecked() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let entry = fixture.catalog.entries[0]
    let other = try XCTUnwrap(
      TarwinTrainVersion(year: entry.train.year, month: entry.train.month, week: 2))
    guard other != entry.train else {
      throw DiscoveryFixtureFailure.invalid
    }
    let wrong = TrainReleaseCatalogEntry(
      releasePrefix: entry.releasePrefix, train: other,
      securityVersion: entry.securityVersion, kernelArchitecture: entry.kernelArchitecture,
      systemRoot: entry.systemRoot, packageDigest: entry.packageDigest,
      packageBytes: entry.packageBytes, metadataBytes: entry.metadataBytes,
      metadataDigest: entry.metadataDigest)
    let catalog = TrainReleaseCatalog(entries: [wrong])
    let server = try serveDiscovery(
      fixture, catalogBytes: encodeTrainReleaseCatalog(catalog))
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.catalogEntryMismatch = error else {
        return XCTFail("expected catalogEntryMismatch, got \(error)")
      }
    }
  }

  func testDocumentRootIsCheckedAsUrlPath() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeDiscoveryPackage(fixture.package) }
    let server = try serveDiscovery(fixture)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server, root: "mirror")) {
      error in
      guard case TrainMirrorDiscoveryError.invalidArguments = error else {
        return XCTFail("expected invalidArguments, got \(error)")
      }
    }
  }
}
