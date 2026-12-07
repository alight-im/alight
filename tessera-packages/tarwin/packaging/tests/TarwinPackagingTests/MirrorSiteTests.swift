import Foundation
import TarwinBoot
import TarwinImage
import XCTest

@testable import TarwinPackaging

// Complete served-mirror site validation tests. The loopback server carries
// the document tree and object payloads of more than one authenticated train
// package beneath one document root. Validation must prove the canonical
// catalog across the whole site, every metadata document and every object
// payload as one channel rather than as independent single-release checks.

private struct MirrorSitePackage {
  var package: DiscoveryPackage
  var metadata: TrainReleaseMetadata
  var encodedMetadata: [UInt8]
  var objects: [String: [UInt8]]
  var objectBytes: UInt64
}

private struct MirrorSiteInput {
  var releasePrefix: String
  var package: MirrorSitePackage
}

private func removeMirrorSitePackage(_ site: MirrorSitePackage) {
  removeDiscoveryPackage(site.package)
}

private func prepareMirrorSitePackage(week: UInt8) throws -> MirrorSitePackage {
  let package = try prepareDiscoveryPackage(week: week)
  do {
    let extraction = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: extraction) }
    let contents = try extractTrainPackage(path: package.archive, directory: extraction.path)
    let metadata = try deriveTrainReleaseMetadata(contents: contents) { entry in
      var url = extraction
      for component in entry.path.split(separator: "/") {
        url.appendPathComponent(String(component))
      }
      guard let data = FileManager.default.contents(atPath: url.path) else {
        throw MirrorFixtureFailure.invalid
      }
      return [UInt8](data)
    }
    let objects = try mirrorTreeFiles(package.publication)
    var objectBytes: UInt64 = 0
    for (_, bytes) in objects { objectBytes += UInt64(bytes.count) }
    return MirrorSitePackage(
      package: package, metadata: metadata,
      encodedMetadata: encodeTrainReleaseMetadata(metadata),
      objects: objects, objectBytes: objectBytes)
  } catch {
    removeDiscoveryPackage(package)
    throw error
  }
}

private func mirrorSitePath(root: String, releasePrefix: String, suffix: String) -> String {
  String(root.dropFirst()) + String(releasePrefix.dropFirst()) + suffix
}

private func mirrorSiteCatalog(_ inputs: [MirrorSiteInput]) throws -> TrainReleaseCatalog {
  try makeTrainReleaseCatalog(
    inputs: inputs.map {
      TrainReleaseCatalogInput(
        releasePrefix: $0.releasePrefix,
        encodedMetadata: $0.package.encodedMetadata)
    })
}

private func serveMirrorSite(
  _ inputs: [MirrorSiteInput], root: String = "/", catalogBytes: [UInt8]? = nil,
  mutate: (MirrorServer) -> Void = { _ in }
) throws -> MirrorServer {
  let catalog = try mirrorSiteCatalog(inputs)
  let server = MirrorServer(prefix: "/")
  server.publish(
    String(root.dropFirst()) + trainReleaseCatalogObjectName,
    bytes: catalogBytes ?? encodeTrainReleaseCatalog(catalog))
  for input in inputs {
    server.publish(
      mirrorSitePath(root: root, releasePrefix: input.releasePrefix, suffix: "train.trm"),
      bytes: input.package.encodedMetadata)
    for (name, bytes) in input.package.objects {
      server.publish(
        mirrorSitePath(
          root: root, releasePrefix: input.releasePrefix, suffix: "objects/" + name),
        bytes: bytes)
    }
  }
  mutate(server)
  try server.start()
  return server
}

private func validateMirrorSite(
  _ inputs: [MirrorSiteInput], server: MirrorServer, root: String = "/"
) throws -> TrainMirrorSiteReport {
  guard let authority = inputs.first?.package.package.authority else {
    throw MirrorFixtureFailure.invalid
  }
  return try validateTrainMirrorSite(
    sources: inputs.map {
      TrainMirrorReleaseSource(
        releasePrefix: $0.releasePrefix, packagePath: $0.package.package.archive)
    },
    host: "127.0.0.1", port: server.port, root: root, authority: authority)
}

final class MirrorSiteTests: XCTestCase {
  func testCompleteServedMirrorSiteValidatesUnderDocumentRoot() throws {
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let newer = try prepareMirrorSitePackage(week: 2)
    defer { removeMirrorSitePackage(newer) }
    // Input order is neither the catalog's nor the report's order: prefix
    // byte order is the report contract and canonical TRC1 order the catalog's.
    let inputs = [
      MirrorSiteInput(releasePrefix: "/older/", package: older),
      MirrorSiteInput(releasePrefix: "/newer/", package: newer),
    ]
    let root = "/mirror/"
    let server = try serveMirrorSite(inputs, root: root)
    defer { server.stop() }

    let report = try validateMirrorSite(inputs, server: server, root: root)
    XCTAssertEqual(report.releases.map(\.releasePrefix), ["/newer/", "/older/"])
    XCTAssertEqual(report.catalogEntries, inputs.count)
    XCTAssertEqual(report.objects, older.objects.count + newer.objects.count)
    XCTAssertEqual(report.objectBytes, older.objectBytes + newer.objectBytes)
    XCTAssertEqual(
      report.metadataBytes,
      UInt64(older.encodedMetadata.count + newer.encodedMetadata.count))
    XCTAssertEqual(report.releases[0].metadata, newer.metadata)
    XCTAssertEqual(report.releases[1].metadata, older.metadata)
    XCTAssertEqual(report.trains.count, inputs.count)
    XCTAssertNotEqual(report.treeDigest, .zero)
    XCTAssertNotEqual(report.releases[0].treeDigest, .zero)
    XCTAssertGreaterThan(report.treeBytes, report.objectBytes)
  }

  func testCompleteServedMirrorSiteTransfersReleaseObjectsInOneParallelPass() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel object transfer needs more than one host processor")
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let newer = try prepareMirrorSitePackage(week: 2)
    defer { removeMirrorSitePackage(newer) }
    let inputs = [
      MirrorSiteInput(releasePrefix: "/older/", package: older),
      MirrorSiteInput(releasePrefix: "/newer/", package: newer),
    ]
    let server = try serveMirrorSite(inputs) { server in
      for input in inputs {
        guard let image = input.package.objects["IMAGE-A.TDL"] else { continue }
        server.publish(
          mirrorSitePath(
            root: "/", releasePrefix: input.releasePrefix,
            suffix: "objects/IMAGE-A.TDL"),
          bytes: image, behavior: .delayed)
      }
    }
    defer { server.stop() }

    let report = try validateMirrorSite(inputs, server: server)

    XCTAssertEqual(report.objects, older.objects.count + newer.objects.count)
    XCTAssertTrue(
      server.sawOverlap(
        containing: "/newer/objects/IMAGE-A.TDL", and: "/older/objects/IMAGE-A.TDL"))
  }

  func testCompleteServedMirrorSiteParallelBenchmark() throws {
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let newer = try prepareMirrorSitePackage(week: 2)
    defer { removeMirrorSitePackage(newer) }
    let inputs = [
      MirrorSiteInput(releasePrefix: "/older/", package: older),
      MirrorSiteInput(releasePrefix: "/newer/", package: newer),
    ]
    let server = try serveMirrorSite(inputs)
    defer { server.stop() }

    let started = ContinuousClock.now
    let report = try validateMirrorSite(inputs, server: server)
    let elapsed = ContinuousClock.now - started

    XCTAssertEqual(report.objects, older.objects.count + newer.objects.count)
    XCTAssertEqual(report.objectBytes, older.objectBytes + newer.objectBytes)
    print(
      "complete mirror site validation: \(report.releases.count) releases, "
        + "\(report.objects) objects, \(report.objectBytes) bytes in \(elapsed)")
  }

  func testConcurrentSiteFailuresReportTheCanonicalReleaseOrder() throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.activeProcessorCount > 1,
      "parallel failure ordering needs more than one host processor")
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let newer = try prepareMirrorSitePackage(week: 2)
    defer { removeMirrorSitePackage(newer) }
    let inputs = [
      MirrorSiteInput(releasePrefix: "/older/", package: older),
      MirrorSiteInput(releasePrefix: "/newer/", package: newer),
    ]
    let server = try serveMirrorSite(inputs) { server in
      if let image = newer.objects["IMAGE-A.TDL"] {
        server.publish(
          mirrorSitePath(
            root: "/", releasePrefix: "/newer/", suffix: "objects/IMAGE-A.TDL"),
          bytes: image, behavior: .tamper)
      }
      if let boot = older.objects["BOOT-A.TIR"] {
        server.publish(
          mirrorSitePath(
            root: "/", releasePrefix: "/older/", suffix: "objects/BOOT-A.TIR"),
          bytes: boot, behavior: .tamper)
      }
    }
    defer { server.stop() }

    // `/newer/` precedes `/older/` in prefix byte order, so its image failure
    // is the sequential pass's first failure even though the older release's
    // boot-set object is earlier inside its own object inventory.
    XCTAssertThrowsError(try validateMirrorSite(inputs, server: server)) { error in
      guard case TrainMirrorValidationError.objectMismatch(let object, _) = error else {
        XCTFail("expected objectMismatch, got \(error)")
        return
      }
      XCTAssertEqual(object, "IMAGE-A.TDL")
    }
  }

  func testOverlappingReleasePrefixesRefuseBeforeTouchingPackages() throws {
    let authority = MirrorFixtureAuthority(
      targetRoot: .zero, kernelDigest: .zero, securityVersion: 0)
    let sources = [
      TrainMirrorReleaseSource(releasePrefix: "/release/", packagePath: "missing-one"),
      TrainMirrorReleaseSource(releasePrefix: "/release/nested/", packagePath: "missing-two"),
    ]
    XCTAssertThrowsError(
      try validateTrainMirrorSite(
        sources: sources, host: "127.0.0.1", port: 1, root: "/", authority: authority)
    ) { error in
      guard case TrainMirrorSiteError.invalidArguments = error else {
        return XCTFail("expected invalidArguments, got \(error)")
      }
    }
  }

  func testForeignCatalogEntryFailsCompleteSiteValidation() throws {
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let inputs = [MirrorSiteInput(releasePrefix: "/release/", package: older)]
    let canonical = try mirrorSiteCatalog(inputs)
    let entry = canonical.entries[0]
    let foreign = TrainReleaseCatalogEntry(
      releasePrefix: "/x64/", train: entry.train,
      securityVersion: entry.securityVersion, kernelArchitecture: .x64,
      systemRoot: entry.systemRoot, packageDigest: entry.packageDigest,
      packageBytes: entry.packageBytes, metadataBytes: entry.metadataBytes,
      metadataDigest: entry.metadataDigest)
    // The foreign entry is structurally valid in canonical architecture
    // order, so its rejection is the complete-site exactness check rather
    // than catalog decoding.
    let catalog = TrainReleaseCatalog(entries: canonical.entries + [foreign])
    let server = try serveMirrorSite(
      inputs, catalogBytes: encodeTrainReleaseCatalog(catalog))
    defer { server.stop() }

    XCTAssertThrowsError(try validateMirrorSite(inputs, server: server)) { error in
      guard case TrainMirrorSiteError.catalogMismatch = error else {
        return XCTFail("expected catalogMismatch, got \(error)")
      }
    }
  }

  func testTamperedServedMetadataFailsCompleteSiteValidation() throws {
    let site = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(site) }
    let inputs = [MirrorSiteInput(releasePrefix: "/release/", package: site)]
    let server = try serveMirrorSite(inputs) { server in
      server.publish(
        mirrorSitePath(root: "/", releasePrefix: "/release/", suffix: "train.trm"),
        bytes: site.encodedMetadata, behavior: .tamper)
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validateMirrorSite(inputs, server: server)) { error in
      guard case TrainMirrorSiteError.metadataMismatch = error else {
        return XCTFail("expected metadataMismatch, got \(error)")
      }
    }
  }

  func testTamperedObjectPayloadFailsCompleteSiteValidation() throws {
    let site = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(site) }
    let inputs = [MirrorSiteInput(releasePrefix: "/release/", package: site)]
    guard let image = site.objects["IMAGE-A.TDL"] else { throw MirrorFixtureFailure.invalid }
    let server = try serveMirrorSite(inputs) { server in
      server.publish(
        mirrorSitePath(
          root: "/", releasePrefix: "/release/", suffix: "objects/IMAGE-A.TDL"),
        bytes: image, behavior: .tamper)
    }
    defer { server.stop() }

    XCTAssertThrowsError(try validateMirrorSite(inputs, server: server)) { error in
      guard case TrainMirrorValidationError.objectMismatch(let object, _) = error else {
        return XCTFail("expected objectMismatch, got \(error)")
      }
      XCTAssertEqual(object, "IMAGE-A.TDL")
    }
  }

  func testMirrorSiteValidationBenchmark() throws {
    let older = try prepareMirrorSitePackage(week: 1)
    defer { removeMirrorSitePackage(older) }
    let newer = try prepareMirrorSitePackage(week: 2)
    defer { removeMirrorSitePackage(newer) }
    let inputs = [
      MirrorSiteInput(releasePrefix: "/older/", package: older),
      MirrorSiteInput(releasePrefix: "/newer/", package: newer),
    ]
    let server = try serveMirrorSite(inputs)
    defer { server.stop() }

    let started = Date()
    let report = try validateMirrorSite(inputs, server: server)
    let elapsed = Date().timeIntervalSince(started)
    print(
      "mirror site validation benchmark: \(report.releases.count) releases, "
        + "\(report.objectBytes) object bytes in \(elapsed) s")
    XCTAssertEqual(report.objects, older.objects.count + newer.objects.count)
  }
}
