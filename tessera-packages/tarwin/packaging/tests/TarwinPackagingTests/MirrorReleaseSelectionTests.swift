import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

// Catalog-driven release-selection tests. The network cases serve canonical
// TRC1/TRM1 documents through the same loopback HTTP transport as mirror
// validation; the scale case proves selection stays bounded at the catalog's
// maximum entry count.

private func selectionTrain(_ year: UInt8, _ month: UInt8, _ week: UInt8) throws
  -> TarwinTrainVersion
{
  try XCTUnwrap(TarwinTrainVersion(year: year, month: month, week: week))
}

private func selectionMetadata(
  train: TarwinTrainVersion, securityVersion: UInt64,
  architecture: KernelImageArchitecture, seed: UInt8
) -> TrainReleaseMetadata {
  TrainReleaseMetadata(
    train: train, securityVersion: securityVersion,
    kernelArchitecture: architecture, systemRoot: mirrorSha256([seed, 1]),
    kernelDigest: mirrorSha256([seed, 2]), systemCallTable: mirrorSha256([seed, 3]),
    packageDigest: mirrorSha256([seed, 4]), packageBytes: 1_000_000 + UInt64(seed),
    kernelChanged: true, firmwareChanged: false, tarbootChanged: false,
    trainWindow: TrainWindow(first: train),
    editions: [
      TrainReleaseEdition(
        baseRoot: .zero, imageSize: 4096, imageDigest: mirrorSha256([seed, 5])),
    ])
}

private func publishSelectionRelease(
  _ server: MirrorServer, documentRoot: String, prefix: String,
  metadata: TrainReleaseMetadata
) throws -> [UInt8] {
  let encoded = encodeTrainReleaseMetadata(metadata)
  let documentPrefix = String((documentRoot + String(prefix.dropFirst())).dropFirst())
  server.publish(documentPrefix + "train.trm", bytes: encoded)
  return encoded
}

final class MirrorReleaseSelectionTests: XCTestCase {
  private func selectionFixture(
    documentRoot: String = "/"
  ) throws -> (MirrorServer, TrainReleaseMetadata, TrainReleaseMetadata) {
    let newerTrain = try selectionTrain(26, 11, 2)
    let olderTrain = try selectionTrain(26, 11, 1)
    let otherArchitectureTrain = try selectionTrain(26, 11, 3)
    let newer = selectionMetadata(
      train: newerTrain, securityVersion: 9, architecture: .aarch64, seed: 21)
    let older = selectionMetadata(
      train: olderTrain, securityVersion: 8, architecture: .aarch64, seed: 22)
    let otherArchitecture = selectionMetadata(
      train: otherArchitectureTrain, securityVersion: 9, architecture: .x64, seed: 23)

    let server = MirrorServer(prefix: "/")
    let newerMetadata = try publishSelectionRelease(
      server, documentRoot: documentRoot, prefix: "/newer/", metadata: newer)
    let olderMetadata = try publishSelectionRelease(
      server, documentRoot: documentRoot, prefix: "/older/", metadata: older)
    let otherMetadata = try publishSelectionRelease(
      server, documentRoot: documentRoot, prefix: "/other/", metadata: otherArchitecture)
    let catalog = try makeTrainReleaseCatalog(inputs: [
      TrainReleaseCatalogInput(releasePrefix: "/newer/", encodedMetadata: newerMetadata),
      TrainReleaseCatalogInput(releasePrefix: "/older/", encodedMetadata: olderMetadata),
      TrainReleaseCatalogInput(releasePrefix: "/other/", encodedMetadata: otherMetadata),
    ])
    server.publish(
      String((documentRoot + trainReleaseCatalogObjectName).dropFirst()),
      bytes: encodeTrainReleaseCatalog(catalog))
    try server.start()
    return (server, newer, older)
  }

  func testResolveSelectsNewestReleaseForTheRequestedArchitecture() throws {
    let (server, newer, _) = try selectionFixture()
    defer { server.stop() }

    let report = try resolveTrainMirrorRelease(
      host: "127.0.0.1", port: server.port, kernelArchitecture: .aarch64)

    XCTAssertEqual(report.entry.releasePrefix, "/newer/")
    XCTAssertEqual(report.metadata, newer)
    XCTAssertEqual(report.catalogEntries, 3)
    XCTAssertEqual(report.entry.packageDigest, newer.packageDigest)
  }

  func testResolveSelectsWithinANonRootDocumentTree() throws {
    let (server, newer, _) = try selectionFixture(documentRoot: "/mirror/")
    defer { server.stop() }

    let report = try resolveTrainMirrorRelease(
      host: "127.0.0.1", port: server.port, root: "/mirror/",
      kernelArchitecture: .aarch64)

    XCTAssertEqual(report.entry.releasePrefix, "/newer/")
    XCTAssertEqual(report.metadata, newer)
  }

  func testResolveIgnoresNewerReleasesOfOtherArchitectures() throws {
    let (server, _, _) = try selectionFixture()
    defer { server.stop() }

    XCTAssertThrowsError(
      try resolveTrainMirrorRelease(
        host: "127.0.0.1", port: server.port, kernelArchitecture: .rv64)
    ) { error in
      guard case TrainMirrorSelectionError.architectureUnavailable = error else {
        XCTFail("expected architectureUnavailable, got \(error)")
        return
      }
    }
  }

  func testResolveRefusesReleasesBelowTheSecurityFloor() throws {
    let (server, _, _) = try selectionFixture()
    defer { server.stop() }

    XCTAssertThrowsError(
      try resolveTrainMirrorRelease(
        host: "127.0.0.1", port: server.port, kernelArchitecture: .aarch64,
        securityFloor: 10)
    ) { error in
      guard case TrainMirrorSelectionError.securityFloorUnavailable = error else {
        XCTFail("expected securityFloorUnavailable, got \(error)")
        return
      }
    }
  }

  func testResolveRejectsMetadataTheCatalogDoesNotBind() throws {
    let (server, newer, _) = try selectionFixture()
    defer { server.stop() }
    var damaged = encodeTrainReleaseMetadata(newer)
    damaged[damaged.count / 2] ^= 0x5a
    let replacement = MirrorServer(prefix: "/")
    replacement.publish("newer/train.trm", bytes: damaged)
    let catalog = try makeTrainReleaseCatalog(inputs: [
      TrainReleaseCatalogInput(
        releasePrefix: "/newer/", encodedMetadata: encodeTrainReleaseMetadata(newer)),
    ])
    replacement.publish("catalog.trc", bytes: encodeTrainReleaseCatalog(catalog))
    try replacement.start()
    defer { replacement.stop() }

    XCTAssertThrowsError(
      try resolveTrainMirrorRelease(
        host: "127.0.0.1", port: replacement.port, kernelArchitecture: .aarch64)
    ) { error in
      guard case TrainMirrorSelectionError.metadataBinding = error else {
        XCTFail("expected metadataBinding, got \(error)")
        return
      }
    }
  }

  func testPureSelectionUsesSecurityFloorAndNewestTrain() throws {
    let lowTrain = try selectionTrain(26, 10, 5)
    let highTrain = try selectionTrain(26, 11, 1)
    func entry(
      _ prefix: String, _ train: TarwinTrainVersion, _ security: UInt64
    ) -> TrainReleaseCatalogEntry {
      TrainReleaseCatalogEntry(
        releasePrefix: prefix, train: train, securityVersion: security,
        kernelArchitecture: .aarch64, systemRoot: mirrorSha256([1]),
        packageDigest: mirrorSha256([2]), packageBytes: 10,
        metadataBytes: 20, metadataDigest: mirrorSha256([3]))
    }
    let catalog = TrainReleaseCatalog(entries: [
      entry("/low/", lowTrain, 8), entry("/high/", highTrain, 7),
    ])

    let selected = try selectTrainRelease(
      catalog: catalog, kernelArchitecture: .aarch64, securityFloor: 7)

    XCTAssertEqual(selected.releasePrefix, "/high/")
  }

  func testSelectionAtMaximumCatalogSizeRemainsBounded() throws {
    var entries: [TrainReleaseCatalogEntry] = []
    entries.reserveCapacity(trainReleaseCatalogMaximumEntries)
    for ordinal in 0..<trainReleaseCatalogMaximumEntries {
      // Enumerate unique valid trains in descending version order. There are
      // 5*12=60 week slots per year, so 18 years cover the format's 1024 cap.
      let inverse = (17 * 60 + 59) - ordinal
      let train = try selectionTrain(
        UInt8(1 + inverse / 60), UInt8(1 + (inverse % 60) / 5),
        UInt8(1 + inverse % 5))
      entries.append(
        TrainReleaseCatalogEntry(
          releasePrefix: "/r\(ordinal)/", train: train,
          securityVersion: UInt64(2_000 - ordinal), kernelArchitecture: .aarch64,
          systemRoot: mirrorSha256([1]), packageDigest: mirrorSha256([2]),
          packageBytes: 10, metadataBytes: 20, metadataDigest: mirrorSha256([3])))
    }
    let catalog = TrainReleaseCatalog(entries: entries)

    let started = Date()
    let selected = try selectTrainRelease(
      catalog: catalog, kernelArchitecture: .aarch64, securityFloor: 1)
    let elapsed = Date().timeIntervalSince(started)

    XCTAssertEqual(selected.releasePrefix, "/r0/")
    print(
      "mirror release selection benchmark: \(entries.count) entries in \(elapsed)s")
  }
}
