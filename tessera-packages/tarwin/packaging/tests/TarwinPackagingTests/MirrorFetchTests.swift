import Foundation
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

// Mirror package reconstruction tests. A loopback mirror serves the object
// tree under `<prefix>objects/` and the canonical metadata at
// `<prefix>train.trm`, exactly or with one deliberate violation, and the
// reconstruction runs against it through the real socket transport and the
// device's own `HttpTrainSource` fetch logic. Fixtures carry real linked
// kernel images because metadata derivation reads the kernel architecture
// from the kernel members.

private enum MirrorFetchFixtureFailure: Error {
  case invalid
}

private struct MirrorFetchFixture {
  var package: DiscoveryPackage
  var metadata: TrainReleaseMetadata
  var encodedMetadata: [UInt8]
  var objects: [String: [UInt8]]
  var objectBytes: UInt64
  var releasePrefix: String
}

// Build one authenticated train publication with real kernel images and the
// requested delta-edition population, pack it, and derive the canonical
// metadata a conforming mirror serves. Returns the objects keyed as the
// mirror serves them under the release prefix.
private func prepareMirrorFetchFixture(
  releasePrefix: String = "/release/", formatVersion: UInt64 = 2, deltaEditions: Int = 1
) throws -> MirrorFetchFixture {
  guard deltaEditions >= 1, deltaEditions <= 52 else { throw MirrorFetchFixtureFailure.invalid }
  let package = try prepareDiscoveryPackage()
  // Add one delta edition to the publication and repack so the fetch must
  // cover edition directories, not merely the whole-image objects.
  try FileManager.default.removeItem(atPath: package.archive)
  let root = package.publication
  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  // The manifests name the boot-set archives by digest, so they are read
  // back from the publication itself rather than reproduced: even a
  // nondeterministic packer cannot make the edition disagree with the root
  // edition's objects.
  guard let bootA = FileManager.default.contents(atPath: root.appendingPathComponent("BOOT-A.TIR").path),
    let bootB = FileManager.default.contents(atPath: root.appendingPathComponent("BOOT-B.TIR").path)
  else { throw MirrorFetchFixtureFailure.invalid }
  let bootABytes = [UInt8](bootA)
  let bootBBytes = [UInt8](bootB)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  let kernelDigest = package.authority.kernelDigest
  let systemCallTable = mirrorSha256([9])
  let targetRoot = package.authority.targetRoot
  var head = [UInt8](repeating: 0, count: systemSectorBytes)
  for index in 0..<systemSectorBytes { head[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }
  let targetHead: UInt64 = 3
  for deltaIndex in 0..<deltaEditions {
    let baseRoot = mirrorSha256([UInt8]("earlier base \(deltaIndex)".utf8))
    let delta = try mirrorMakeDelta(
      baseRoot: baseRoot, baseTail: targetHead, targetRoot: targetRoot,
      targetHead: targetHead, targetTail: targetHead + 1, sectors: [targetHead: head])
    let edition = "FROM-" + mirrorDigestHex(baseRoot)
    try mirrorWrite(root, edition + "/IMAGE-A.TDL", delta)
    try mirrorWrite(root, edition + "/IMAGE-B.TDL", delta)
    for slot in [BootSlot.a, BootSlot.b] {
      let letter = slot == .a ? "A" : "B"
      let bootSet = slot == .a ? bootABytes : bootBBytes
      let manifest = try mirrorMakeManifest(
        train: train, slot: slot, bootSet: bootSet, bootSignature: bootSignature,
        kernelDigest: kernelDigest, systemCallTable: systemCallTable, baseRoot: baseRoot,
        targetRoot: targetRoot, deltaSize: UInt64(delta.count), deltaDigest: mirrorSha256(delta))
      try mirrorWrite(root, edition + "/TRAIN-\(letter).MAN", manifest)
      try mirrorWrite(root, edition + "/TRAIN-\(letter).SIG", manifestSignature)
    }
  }

  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive, formatVersion: formatVersion)

  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let contents = try extractTrainPackage(path: archive, directory: extraction.path)
  let metadata = try deriveTrainReleaseMetadata(contents: contents) { entry in
    var url = extraction
    for component in entry.path.split(separator: "/") {
      url.appendPathComponent(String(component))
    }
    guard let data = FileManager.default.contents(atPath: url.path)
    else { throw MirrorFetchFixtureFailure.invalid }
    return [UInt8](data)
  }

  var objects: [String: [UInt8]] = [:]
  var bytes: UInt64 = 0
  guard let enumerator = FileManager.default.enumerator(atPath: root.path)
  else { throw MirrorFetchFixtureFailure.invalid }
  while let relative = enumerator.nextObject() as? String {
    let url = root.appendingPathComponent(relative)
    guard let data = FileManager.default.contents(atPath: url.path),
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
      values.isRegularFile == true
    else { continue }
    let name = relative.replacingOccurrences(of: "\\", with: "/")
    objects["objects/" + name] = [UInt8](data)
    bytes += UInt64(data.count)
  }
  let repacked = DiscoveryPackage(
    publication: root, archive: archive, authority: package.authority)
  return MirrorFetchFixture(
    package: repacked, metadata: metadata,
    encodedMetadata: encodeTrainReleaseMetadata(metadata),
    objects: objects, objectBytes: bytes, releasePrefix: releasePrefix)
}

private func removeMirrorFetchFixture(_ fixture: MirrorFetchFixture) {
  removeDiscoveryPackage(fixture.package)
}

private func mirrorFetchCatalogBytes(
  releasePrefix: String, encodedMetadata: [UInt8]
) throws -> [UInt8] {
  let catalog = try makeTrainReleaseCatalog(inputs: [
    TrainReleaseCatalogInput(
      releasePrefix: releasePrefix, encodedMetadata: encodedMetadata),
  ])
  return encodeTrainReleaseCatalog(catalog)
}

private func publishMirrorFetchDiscovery(
  _ server: MirrorServer, documentRoot: String, releasePrefix: String,
  encodedMetadata: [UInt8]
) throws {
  let inside = String(releasePrefix.dropFirst())
  let publishedPrefix = String((documentRoot + inside).dropFirst())
  server.publish(publishedPrefix + "train.trm", bytes: encodedMetadata)
  let catalog = try mirrorFetchCatalogBytes(
    releasePrefix: releasePrefix, encodedMetadata: encodedMetadata)
  server.publish(
    String((documentRoot + trainReleaseCatalogObjectName).dropFirst()),
    bytes: catalog)
}

private func serveMirrorFetch(
  _ fixture: MirrorFetchFixture, documentRoot: String = "/",
  mutate: (MirrorServer) -> Void = { _ in }
) throws -> MirrorServer {
  let server = MirrorServer(prefix: "/")
  let inside = String(fixture.releasePrefix.dropFirst())
  let publishedPrefix = String((documentRoot + inside).dropFirst())
  for (name, bytes) in fixture.objects {
    server.publish(publishedPrefix + name, bytes: bytes)
  }
  try publishMirrorFetchDiscovery(
    server, documentRoot: documentRoot, releasePrefix: fixture.releasePrefix,
    encodedMetadata: fixture.encodedMetadata)
  mutate(server)
  try server.start()
  return server
}

final class MirrorFetchTests: XCTestCase {
  private func fetch(
    _ fixture: MirrorFetchFixture, server: MirrorServer, output: String,
    documentRoot: String = "/"
  ) throws -> TrainMirrorFetchReport {
    try fetchTrainMirrorPackage(
      host: "127.0.0.1", port: server.port, root: documentRoot,
      releasePrefix: fixture.releasePrefix,
      output: output, authority: fixture.package.authority)
  }

  private func fetchOutputPath() -> String {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
  }

  func testFetchReconstructsTheExactPackageBytes() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let report = try fetch(fixture, server: server, output: output)

    // Per slot: two boot-set objects plus manifest, signature and image for
    // the whole-image edition and the one delta edition.
    XCTAssertEqual(report.objects, 16)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    XCTAssertEqual(report.formatVersion, 2)
    XCTAssertEqual(report.packageDigest, fixture.metadata.packageDigest)
    XCTAssertEqual(report.packageBytes, fixture.metadata.packageBytes)
    let original = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    let reproduced = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual(reproduced, original)

    let evidence = try makeTrainMirrorFetchValidationEvidence(
      report: report,
      options: TrainPublicationValidationOptions(
        trustedRoots: [
          TrustedSigningRoot(der: [9, 8, 7, 6], signerClass: .tesseraRelease)
        ],
        trust: .certified, bootDrivers: ["drivers/test"], revocations: nil,
        now: 1_800_000_000, securityFloor: 0))
    XCTAssertEqual(evidence.operation, .servedMirrorFetch)
    XCTAssertEqual(evidence.subject.bytes, report.packageBytes)
    XCTAssertEqual(evidence.subject.digest, report.wholePackageDigest)
    XCTAssertNotEqual(evidence.subject.digest, report.packageDigest)
    XCTAssertEqual(evidence.trainPackageObject, evidence.subject)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)
  }

  func testMirrorFetchTransfersIndependentObjectsInParallel() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel object transfer needs more than one host processor")
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      for object in ["IMAGE-A.TDL", "IMAGE-B.TDL"] {
        if let bytes = fixture.objects["objects/" + object] {
          server.publish(inside + "objects/" + object, bytes: bytes, behavior: .delayed)
        }
      }
    }
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let report = try fetch(fixture, server: server, output: output)

    XCTAssertEqual(report.objects, 16)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    XCTAssertGreaterThan(server.maximumActiveRequests(), 1)
  }

  func testConcurrentMirrorFetchFailuresReportTheCanonicalFirstObject() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel failure ordering needs more than one host processor")
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      for object in ["IMAGE-A.TDL", "IMAGE-B.TDL"] {
        if let bytes = fixture.objects["objects/" + object] {
          server.publish(inside + "objects/" + object, bytes: bytes, behavior: .extend)
        }
      }
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.objectOverlong(let object) = error else {
        XCTFail("expected objectOverlong, got \(error)")
        return
      }
      XCTAssertEqual(object, "IMAGE-A.TDL")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testMaximumEditionMirrorFetchScale() throws {
    let fixture = try prepareMirrorFetchFixture(deltaEditions: 52)
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let started = ContinuousClock.now
    let report = try fetch(fixture, server: server, output: output)
    let elapsed = ContinuousClock.now - started

    XCTAssertEqual(report.objects, 322)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    // Two small discovery documents use their own whole-document fetches;
    // object transfer connections stay bounded by the workers and their one
    // slot transition rather than growing with the 322-object payload.
    let connectionBound = 2 * ProcessInfo.processInfo.activeProcessorCount + 2
    XCTAssertLessThanOrEqual(server.acceptedConnectionCount(), connectionBound)
    if report.objects + 2 > connectionBound {
      XCTAssertLessThan(server.acceptedConnectionCount(), report.objects + 2)
    }
    let original = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    let reproduced = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual(reproduced, original)
    print("maximum-edition mirror fetch: \(report.objects) objects, \(report.bytes) bytes in \(elapsed)")
  }

  func testFetchReconstructsFromANonRootDocumentTree() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture, documentRoot: "/mirror/")
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let report = try fetch(fixture, server: server, output: output, documentRoot: "/mirror/")

    XCTAssertEqual(report.packageDigest, fixture.metadata.packageDigest)
    let original = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    let reproduced = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual(reproduced, original)
  }

  func testFetchRejectsADocumentRootOutsideTheCatalogUrlContract() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture, documentRoot: "/mirror/")
    defer { server.stop() }

    XCTAssertThrowsError(
      try fetch(
        fixture, server: server, output: fetchOutputPath(), documentRoot: "/../")
    ) { error in
      guard case TrainMirrorFetchError.invalidArguments = error else {
        XCTFail("expected invalidArguments, got \(error)")
        return
      }
    }
  }

  func testFetchReproducesAFormatVersionOneArchive() throws {
    let fixture = try prepareMirrorFetchFixture(formatVersion: 1)
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let report = try fetch(fixture, server: server, output: output)

    XCTAssertEqual(report.formatVersion, 1)
    let original = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    let reproduced = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual(reproduced, original)
  }

  func testAnImageLongerThanItsDiscoveryRecordIsRefusedBeforeReconstruction() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      if let bytes = fixture.objects["objects/IMAGE-A.TDL"] {
        server.publish(inside + "objects/IMAGE-A.TDL", bytes: bytes, behavior: .extend)
      }
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.objectOverlong(let object) = error else {
        XCTFail("expected objectOverlong, got \(error)")
        return
      }
      XCTAssertEqual(object, "IMAGE-A.TDL")
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testTamperedObjectFailsAuthenticationAndProducesNoOutput() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      if let bytes = fixture.objects["objects/IMAGE-A.TDL"] {
        server.publish(inside + "objects/IMAGE-A.TDL", bytes: bytes, behavior: .tamper)
      }
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output))
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testMissingObjectFailsTheFetch() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      if let bytes = fixture.objects["objects/TRAIN-B.MAN"] {
        server.publish(inside + "objects/TRAIN-B.MAN", bytes: bytes, behavior: .missing)
      }
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    // A missing object ends at offset zero, so the assembled publication is
    // incomplete and fails authentication; no output ever appears.
    XCTAssertThrowsError(try fetch(fixture, server: server, output: output))
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testMissingMetadataDocumentFailsBeforeAnyObjectFetch() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = MirrorServer(prefix: "/")
    try server.start()
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output))
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testMetadataBindingAnotherPackageFailsTheReproduction() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    // The mirror serves the train's exact objects but metadata whose bound
    // package digest is not what the canonical reconstruction produces.
    var foreign = fixture.metadata
    foreign.packageBytes &+= 1
    let foreignMetadata = encodeTrainReleaseMetadata(foreign)
    let foreignCatalog = try mirrorFetchCatalogBytes(
      releasePrefix: fixture.releasePrefix, encodedMetadata: foreignMetadata)
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      server.publish(inside + "train.trm", bytes: foreignMetadata)
      server.publish(trainReleaseCatalogObjectName, bytes: foreignCatalog)
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.packageMismatch = error else {
        XCTFail("expected packageMismatch, got \(error)")
        return
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testForeignTrainMetadataFailsTheCrossCheck() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    var foreign = fixture.metadata
    foreign.securityVersion += 1
    let foreignMetadata = encodeTrainReleaseMetadata(foreign)
    let foreignCatalog = try mirrorFetchCatalogBytes(
      releasePrefix: fixture.releasePrefix, encodedMetadata: foreignMetadata)
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      server.publish(inside + "train.trm", bytes: foreignMetadata)
      server.publish(trainReleaseCatalogObjectName, bytes: foreignCatalog)
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.metadataMismatch = error else {
        XCTFail("expected metadataMismatch, got \(error)")
        return
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testMetadataEditionInventoryMismatchFailsTheCrossCheck() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    // The package binding stays exact while one edition's device-facing size
    // evidence lies; reconstruction must refuse that discovery record rather
    // than letting the archive digest excuse it.
    var foreign = fixture.metadata
    foreign.editions[0].imageSize += 1
    let foreignMetadata = encodeTrainReleaseMetadata(foreign)
    let foreignCatalog = try mirrorFetchCatalogBytes(
      releasePrefix: fixture.releasePrefix, encodedMetadata: foreignMetadata)
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      server.publish(inside + "train.trm", bytes: foreignMetadata)
      server.publish(trainReleaseCatalogObjectName, bytes: foreignCatalog)
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.metadataMismatch = error else {
        XCTFail("expected metadataMismatch, got \(error)")
        return
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testExistingOutputIsNeverReplaced() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let output = fetchOutputPath()
    try Data([7, 7, 7]).write(to: URL(fileURLWithPath: output))
    defer { try? FileManager.default.removeItem(atPath: output) }

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.outputConflict = error else {
        XCTFail("expected outputConflict, got \(error)")
        return
      }
    }
    XCTAssertEqual(FileManager.default.contents(atPath: output), Data([7, 7, 7]))
  }

  func testMissingCatalogFailsBeforeReconstruction() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let catalog = try? mirrorFetchCatalogBytes(
        releasePrefix: fixture.releasePrefix, encodedMetadata: fixture.encodedMetadata)
      server.publish(
        trainReleaseCatalogObjectName, bytes: catalog ?? [], behavior: .missing)
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorDiscoveryError.documentStatus(let document, let status) = error
      else {
        XCTFail("expected documentStatus, got \(error)")
        return
      }
      XCTAssertEqual(document, "/" + trainReleaseCatalogObjectName)
      XCTAssertEqual(status, 404)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testCatalogThatDoesNotBindTheMetadataFailsBeforeReconstruction() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    var foreign = fixture.metadata
    foreign.securityVersion += 1
    let foreignMetadata = encodeTrainReleaseMetadata(foreign)
    // Deliberately leave the original catalog in place: it no longer binds
    // this metadata document, so object reconstruction must never start.
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      server.publish(inside + "train.trm", bytes: foreignMetadata)
    }
    defer { server.stop() }
    let output = fetchOutputPath()

    XCTAssertThrowsError(try fetch(fixture, server: server, output: output)) { error in
      guard case TrainMirrorFetchError.catalogMismatch = error else {
        XCTFail("expected catalogMismatch, got \(error)")
        return
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testSelectedFetchResolvesAndReconstructsTheExactPackage() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let output = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: output) }

    let report = try fetchSelectedTrainMirrorPackage(
      host: "127.0.0.1", port: server.port,
      kernelArchitecture: fixture.metadata.kernelArchitecture,
      output: output, authority: fixture.package.authority)

    XCTAssertEqual(report.selection.entry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.selection.metadata, fixture.metadata)
    XCTAssertEqual(report.package.packageDigest, fixture.metadata.packageDigest)
    let original = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    let reproduced = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual(reproduced, original)
  }

  func testSelectedFetchCheckBindsSelectionAndRetainedPackageReproduction() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let before = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))

    let report = try validateSelectedTrainMirrorPackageFetch(
      host: "127.0.0.1", port: server.port,
      kernelArchitecture: fixture.metadata.kernelArchitecture,
      package: fixture.package.archive, authority: fixture.package.authority)

    XCTAssertEqual(report.selection.entry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.selection.metadata, fixture.metadata)
    XCTAssertEqual(report.package.packageDigest, fixture.metadata.packageDigest)
    XCTAssertEqual(report.package.packageBytes, UInt64(before.count))
    XCTAssertEqual(FileManager.default.contents(atPath: fixture.package.archive), before)

    let evidence = try makeTrainMirrorSelectedFetchValidationEvidence(
      report: report,
      options: TrainPublicationValidationOptions(
        trustedRoots: [
          TrustedSigningRoot(der: [1, 2, 3, 4], signerClass: .tesseraRelease)
        ],
        trust: .certified, bootDrivers: ["drivers/test"], revocations: nil,
        now: 1_800_000_000, securityFloor: 0))
    XCTAssertEqual(evidence.operation, .servedMirrorSelectedFetch)
    XCTAssertEqual(evidence.subject.bytes, report.package.packageBytes)
    XCTAssertEqual(evidence.subject.digest, report.package.wholePackageDigest)
    XCTAssertNotEqual(evidence.subject.digest, report.package.packageDigest)
    XCTAssertEqual(evidence.trainPackageObject, evidence.subject)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)
  }

  func testSelectedFetchCheckValidatesWithinANonRootDocumentTree() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture, documentRoot: "/mirror/")
    defer { server.stop() }
    let before = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))

    let report = try validateSelectedTrainMirrorPackageFetch(
      host: "127.0.0.1", port: server.port, root: "/mirror/",
      kernelArchitecture: fixture.metadata.kernelArchitecture,
      package: fixture.package.archive, authority: fixture.package.authority)

    XCTAssertEqual(report.selection.entry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.package.packageDigest, fixture.metadata.packageDigest)
    XCTAssertEqual(FileManager.default.contents(atPath: fixture.package.archive), before)
  }

  func testSelectedFetchCheckAppliesTheSecurityFloorBeforeObjectTransfer() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }

    XCTAssertThrowsError(
      try validateSelectedTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port,
        kernelArchitecture: fixture.metadata.kernelArchitecture,
        package: fixture.package.archive, authority: fixture.package.authority,
        securityFloor: fixture.metadata.securityVersion + 1)
    ) { error in
      guard case TrainMirrorSelectionError.securityFloorUnavailable = error else {
        XCTFail("expected securityFloorUnavailable, got \(error)")
        return
      }
    }
    XCTAssertEqual(server.requestCount(containing: "/objects/"), 0)
  }

  func testSelectedFetchCheckRejectsATamperedRetainedPackageWithoutMutatingIt() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let copy = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: copy) }
    try FileManager.default.copyItem(atPath: fixture.package.archive, toPath: copy)
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: copy))
    bytes[bytes.count - 33] ^= 0x40
    try bytes.write(to: URL(fileURLWithPath: copy))
    let tampered = try XCTUnwrap(FileManager.default.contents(atPath: copy))

    XCTAssertThrowsError(
      try validateSelectedTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port,
        kernelArchitecture: fixture.metadata.kernelArchitecture,
        package: copy, authority: fixture.package.authority)
    ) { error in
      guard case TrainMirrorFetchError.packageMismatch = error else {
        XCTFail("expected packageMismatch, got \(error)")
        return
      }
    }
    XCTAssertEqual(FileManager.default.contents(atPath: copy), tampered)
  }

  func testMaximumEditionSelectedFetchCheckScale() throws {
    let fixture = try prepareMirrorFetchFixture(deltaEditions: 52)
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let started = ContinuousClock.now

    let report = try validateSelectedTrainMirrorPackageFetch(
      host: "127.0.0.1", port: server.port,
      kernelArchitecture: fixture.metadata.kernelArchitecture,
      package: fixture.package.archive, authority: fixture.package.authority)

    XCTAssertEqual(report.selection.entry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.package.train.deltaBases.count, 52)
    XCTAssertEqual(report.package.objects, 322)
    XCTAssertEqual(report.package.bytes, fixture.objectBytes)
    XCTAssertEqual(report.package.packageDigest, fixture.metadata.packageDigest)
    let elapsed = ContinuousClock.now - started
    print(
      "maximum-edition catalog-selected mirror fetch check: \(report.package.objects) objects, "
        + "\(report.package.bytes) bytes in \(elapsed)")
  }

  func testFetchCheckValidatesARetainedPackageAgainstTheServedMirror() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let before = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))

    let report = try validateTrainMirrorPackageFetch(
      host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
      package: fixture.package.archive, authority: fixture.package.authority)

    XCTAssertEqual(report.objects, 16)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    XCTAssertEqual(report.packageDigest, fixture.metadata.packageDigest)
    XCTAssertEqual(report.packageDigest, mirrorSha256([UInt8](before)))
    XCTAssertEqual(report.packageBytes, UInt64(before.count))
    XCTAssertEqual(report.packageBytes, fixture.metadata.packageBytes)
    let after = try XCTUnwrap(FileManager.default.contents(atPath: fixture.package.archive))
    XCTAssertEqual(after, before)
  }

  func testFetchCheckRejectsATamperedRetainedPackageWithoutMutatingIt() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let copy = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: copy) }
    try FileManager.default.copyItem(atPath: fixture.package.archive, toPath: copy)
    var bytes = try XCTUnwrap(FileManager.default.contents(atPath: copy))
    bytes[bytes.count - 33] ^= 0x40
    try bytes.write(to: URL(fileURLWithPath: copy))
    let tampered = try XCTUnwrap(FileManager.default.contents(atPath: copy))

    XCTAssertThrowsError(
      try validateTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
        package: copy, authority: fixture.package.authority)
    ) { error in
      guard case TrainMirrorFetchError.packageMismatch = error else {
        XCTFail("expected packageMismatch, got \(error)")
        return
      }
    }
    XCTAssertEqual(FileManager.default.contents(atPath: copy), tampered)
  }

  func testFetchCheckRejectsAMissingRetainedPackage() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }

    XCTAssertThrowsError(
      try validateTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
        package: fetchOutputPath(), authority: fixture.package.authority)
    ) { error in
      guard case TrainMirrorFetchError.packageMismatch = error else {
        XCTFail("expected packageMismatch, got \(error)")
        return
      }
    }
  }

  func testFetchCheckRejectsASymbolicLinkInsteadOfFollowingIt() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }
    let link = fetchOutputPath()
    defer { try? FileManager.default.removeItem(atPath: link) }
    try FileManager.default.createSymbolicLink(
      atPath: link, withDestinationPath: fixture.package.archive)

    XCTAssertThrowsError(
      try validateTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
        package: link, authority: fixture.package.authority)
    ) { error in
      guard case TrainMirrorFetchError.packageMismatch = error else {
        XCTFail("expected packageMismatch, got \(error)")
        return
      }
    }
  }

  func testFetchCheckFailsWhenTheMirrorNoLongerReconstructsThePackage() throws {
    let fixture = try prepareMirrorFetchFixture()
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture) { server in
      let inside = String(fixture.releasePrefix.dropFirst())
      if let bytes = fixture.objects["objects/IMAGE-A.TDL"] {
        server.publish(inside + "objects/IMAGE-A.TDL", bytes: bytes, behavior: .tamper)
      }
    }
    defer { server.stop() }

    XCTAssertThrowsError(
      try validateTrainMirrorPackageFetch(
        host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
        package: fixture.package.archive, authority: fixture.package.authority)
    )
  }

  func testMaximumEditionMirrorFetchCheckScale() throws {
    let fixture = try prepareMirrorFetchFixture(deltaEditions: 52)
    defer { removeMirrorFetchFixture(fixture) }
    let server = try serveMirrorFetch(fixture)
    defer { server.stop() }

    let started = ContinuousClock.now
    let report = try validateTrainMirrorPackageFetch(
      host: "127.0.0.1", port: server.port, releasePrefix: fixture.releasePrefix,
      package: fixture.package.archive, authority: fixture.package.authority)
    let elapsed = ContinuousClock.now - started

    XCTAssertEqual(report.objects, 322)
    XCTAssertEqual(report.bytes, fixture.objectBytes)
    print(
      "maximum-edition mirror fetch check: \(report.objects) objects, "
        + "\(report.bytes) bytes in \(elapsed)")
  }
}
