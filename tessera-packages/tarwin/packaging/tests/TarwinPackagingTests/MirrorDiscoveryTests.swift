import Foundation
import TarbootSet
import TarwinBoot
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

private struct DiscoveryFixture {
  var package: MirrorPackageFixture
  var metadata: TrainReleaseMetadata
  var encodedMetadata: [UInt8]
  var catalog: TrainReleaseCatalog
  var encodedCatalog: [UInt8]
  var releasePrefix: String
}

private func prepareDiscoveryFixture(releasePrefix: String = "/release/") throws
  -> DiscoveryFixture
{
  let package = try prepareMirrorPackage()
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
    defer { removeMirrorFixture(fixture.package) }
    let server = try serveDiscovery(fixture)
    defer { server.stop() }
    let report = try validateDiscovery(fixture, server: server)
    XCTAssertEqual(report.catalogEntries, 1)
    XCTAssertEqual(report.catalogEntry.releasePrefix, fixture.releasePrefix)
    XCTAssertEqual(report.metadataBytes, UInt64(fixture.encodedMetadata.count))
    XCTAssertEqual(report.catalogBytes, UInt64(fixture.encodedCatalog.count))
    XCTAssertEqual(report.metadata, fixture.metadata)
  }

  func testCatalogWithUnrelatedReleasesStillValidates() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
    let server = try serveDiscovery(fixture, metadataBehavior: .tamper)
    defer { server.stop() }
    XCTAssertThrowsError(try validateDiscovery(fixture, server: server)) { error in
      guard case TrainMirrorDiscoveryError.metadataMismatch = error else {
        return XCTFail("expected metadataMismatch, got \(error)")
      }
    }
  }

  func testMissingCatalogDocumentFails() throws {
    let fixture = try prepareDiscoveryFixture()
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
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
    defer { removeMirrorFixture(fixture.package) }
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
