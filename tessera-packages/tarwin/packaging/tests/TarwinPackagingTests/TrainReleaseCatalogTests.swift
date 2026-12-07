import Foundation
import TarwinBoot
import TarwinImage
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

private func catalogTestHash(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func catalogTestMetadata(
  year: UInt8, week: UInt8, architecture: KernelImageArchitecture, securityVersion: UInt64,
  seed: UInt8
) -> TrainReleaseMetadata {
  let train = TarwinTrainVersion(year: year, month: 11, week: week)!
  return TrainReleaseMetadata(
    train: train,
    securityVersion: securityVersion,
    kernelArchitecture: architecture,
    systemRoot: catalogTestHash([1, seed]),
    kernelDigest: catalogTestHash([2, seed]),
    systemCallTable: catalogTestHash([3, seed]),
    packageDigest: catalogTestHash([4, seed]),
    packageBytes: 1_000 + UInt64(seed),
    kernelChanged: true, firmwareChanged: false, tarbootChanged: false,
    trainWindow: TrainWindow(first: train),
    editions: [
      TrainReleaseEdition(
        baseRoot: .zero,
        imageSize: 2_000 + UInt64(seed),
        imageDigest: catalogTestHash([5, seed]))
    ])
}

private func catalogTestInput(
  prefix: String, metadata: TrainReleaseMetadata
) -> TrainReleaseCatalogInput {
  TrainReleaseCatalogInput(
    releasePrefix: prefix, encodedMetadata: encodeTrainReleaseMetadata(metadata))
}

private func catalogTestEntry(
  prefix: String, metadata: TrainReleaseMetadata
) -> TrainReleaseCatalogEntry {
  let encoded = encodeTrainReleaseMetadata(metadata)
  return TrainReleaseCatalogEntry(
    releasePrefix: prefix,
    train: metadata.train,
    securityVersion: metadata.securityVersion,
    kernelArchitecture: metadata.kernelArchitecture,
    systemRoot: metadata.systemRoot,
    packageDigest: metadata.packageDigest,
    packageBytes: metadata.packageBytes,
    metadataBytes: UInt64(encoded.count),
    metadataDigest: catalogTestHash(encoded))
}

private func writeCatalogMetadata(
  _ metadata: TrainReleaseMetadata, at path: String
) throws {
  try Data(encodeTrainReleaseMetadata(metadata)).write(to: URL(fileURLWithPath: path))
}

final class TrainReleaseCatalogTests: XCTestCase {
  func testCatalogRoundTripsInCanonicalOrder() throws {
    let newerArm = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 8, seed: 1)
    let olderArm = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 2)
    let newerX64 = catalogTestMetadata(year: 26, week: 2, architecture: .x64, securityVersion: 8, seed: 3)
    let catalog = try makeTrainReleaseCatalog(inputs: [
      catalogTestInput(prefix: "/trains/26.11.1-aarch64/", metadata: olderArm),
      catalogTestInput(prefix: "/trains/26.11.2-x64/", metadata: newerX64),
      catalogTestInput(prefix: "/trains/26.11.2-aarch64/", metadata: newerArm),
    ])

    XCTAssertEqual(
      catalog.entries.map(\.releasePrefix),
      [
        "/trains/26.11.2-aarch64/",
        "/trains/26.11.1-aarch64/",
        "/trains/26.11.2-x64/",
      ])
    let encoded = encodeTrainReleaseCatalog(catalog)
    XCTAssertEqual(try decodeTrainReleaseCatalog(encoded), catalog)
  }

  func testCatalogRejectsASecondOfferOfOneTrainAndArchitecture() {
    let metadata = catalogTestMetadata(year: 26, week: 1, architecture: .rv64, securityVersion: 7, seed: 4)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/one/", metadata: metadata),
        catalogTestInput(prefix: "/two/", metadata: metadata),
      ])
    ) { error in
      guard case TrainReleaseCatalogError.duplicateRelease = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCatalogRejectsReusingOneReleasePrefix() {
    let first = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 7, seed: 16)
    let second = catalogTestMetadata(year: 26, week: 1, architecture: .x64, securityVersion: 7, seed: 17)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/train/", metadata: first),
        catalogTestInput(prefix: "/train/", metadata: second),
      ])
    ) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .duplicateReleasePrefix("/train/"))
    }
  }

  func testCatalogRejectsDifferentSecurityVersionsForOneTrain() {
    let arm = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 8, seed: 18)
    let x64 = catalogTestMetadata(year: 26, week: 2, architecture: .x64, securityVersion: 7, seed: 19)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/arm/", metadata: arm),
        catalogTestInput(prefix: "/x64/", metadata: x64),
      ])
    ) { error in
      guard case TrainReleaseCatalogError.trainInconsistent = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCatalogRejectsOlderTrainWithHigherSecurityVersion() {
    let newer = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 7, seed: 5)
    let older = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 8, seed: 6)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/newer/", metadata: newer),
        catalogTestInput(prefix: "/older/", metadata: older),
      ])
    ) { error in
      guard case TrainReleaseCatalogError.securityRegression = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCatalogRejectsReleasePrefixTraversal() {
    let metadata = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 7)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/trains/../secret/", metadata: metadata)
      ])
    ) { error in
      XCTAssertEqual(
        error as? TrainReleaseCatalogError,
        .invalidReleasePrefix("/trains/../secret/"))
    }
  }

  func testCatalogRejectsNonCanonicalEntryOrder() throws {
    let newer = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 8, seed: 8)
    let older = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 9)
    let entries = [
      catalogTestEntry(prefix: "/older/", metadata: older),
      catalogTestEntry(prefix: "/newer/", metadata: newer),
    ]
    let encoded = encodeTrainReleaseCatalog(TrainReleaseCatalog(entries: entries))
    XCTAssertThrowsError(try decodeTrainReleaseCatalog(encoded)) { error in
      guard case TrainReleaseCatalogError.malformedCatalog = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCatalogRejectsTamperedBytes() throws {
    let metadata = catalogTestMetadata(year: 26, week: 1, architecture: .x64, securityVersion: 7, seed: 10)
    let catalog = try makeTrainReleaseCatalog(inputs: [
      catalogTestInput(prefix: "/train/", metadata: metadata)
    ])
    var bytes = encodeTrainReleaseCatalog(catalog)
    bytes[bytes.count - trainReleaseCatalogTrailerBytes - 1] ^= 1
    XCTAssertThrowsError(try decodeTrainReleaseCatalog(bytes)) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .catalogDigestMismatch)
    }
  }

  func testCatalogEmissionAndReproductionCheck() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let arm = catalogTestMetadata(year: 26, week: 2, architecture: .aarch64, securityVersion: 8, seed: 11)
    let x64 = catalogTestMetadata(year: 26, week: 2, architecture: .x64, securityVersion: 8, seed: 12)
    let armMetadata = directory.appendingPathComponent("arm.trm").path
    let x64Metadata = directory.appendingPathComponent("x64.trm").path
    try writeCatalogMetadata(arm, at: armMetadata)
    try writeCatalogMetadata(x64, at: x64Metadata)
    let output = directory.appendingPathComponent("catalog.trc").path
    let sources = [
      TrainReleaseCatalogSource(releasePrefix: "/trains/x64/", metadataPath: x64Metadata),
      TrainReleaseCatalogSource(releasePrefix: "/trains/arm64/", metadataPath: armMetadata),
    ]

    let emitted = try emitTrainReleaseCatalog(sources: sources, output: output)
    XCTAssertEqual(try checkTrainReleaseCatalog(catalog: output, sources: sources), emitted)
    XCTAssertEqual(
      FileManager.default.contents(atPath: output).map { [UInt8]($0) },
      encodeTrainReleaseCatalog(emitted))
  }

  func testCatalogCheckRejectsCatalogThatDoesNotReproduce() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 13)
    let second = catalogTestMetadata(year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 14)
    let firstMetadata = directory.appendingPathComponent("first.trm").path
    let secondMetadata = directory.appendingPathComponent("second.trm").path
    try writeCatalogMetadata(first, at: firstMetadata)
    try writeCatalogMetadata(second, at: secondMetadata)
    let output = directory.appendingPathComponent("catalog.trc").path
    let firstSource = TrainReleaseCatalogSource(releasePrefix: "/train/", metadataPath: firstMetadata)
    try emitTrainReleaseCatalog(sources: [firstSource], output: output)

    XCTAssertThrowsError(
      try checkTrainReleaseCatalog(catalog: output, sources: [
        TrainReleaseCatalogSource(releasePrefix: "/train/", metadataPath: secondMetadata)
      ])
    ) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .catalogMismatch)
    }
  }

  func testCatalogFileInputIsBoundedByTheWireFormat() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadata = catalogTestMetadata(
      year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 22)
    let catalog = try makeTrainReleaseCatalog(inputs: [
      catalogTestInput(prefix: "/train/", metadata: metadata)
    ])
    var bytes = encodeTrainReleaseCatalog(catalog)
    bytes += [UInt8](
      repeating: 0, count: trainReleaseCatalogMaximumBytes + 1 - bytes.count)
    let path = directory.appendingPathComponent("catalog.trc").path
    try Data(bytes).write(to: URL(fileURLWithPath: path))

    XCTAssertThrowsError(try verifyTrainReleaseCatalog(path: path)) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .malformedCatalog("size"))
    }
  }

  func testCatalogMetadataInputIsBoundedByTheMetadataWireFormat() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadata = catalogTestMetadata(
      year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 23)
    var bytes = encodeTrainReleaseMetadata(metadata)
    bytes += [UInt8](
      repeating: 0, count: trainReleaseMetadataMaximumBytes + 1 - bytes.count)
    let metadataPath = directory.appendingPathComponent("train.trm").path
    try Data(bytes).write(to: URL(fileURLWithPath: metadataPath))

    XCTAssertThrowsError(
      try emitTrainReleaseCatalog(sources: [
        TrainReleaseCatalogSource(releasePrefix: "/train/", metadataPath: metadataPath)
      ], output: directory.appendingPathComponent("catalog.trc").path)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .malformedCatalog("metadata size"))
    }
  }

  func testCatalogMaximumEntriesReproduceAndBenchmark() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let architectures: [KernelImageArchitecture] = [.aarch64, .x64, .rv64]
    var sources: [TrainReleaseCatalogSource] = []
    for index in 0..<trainReleaseCatalogMaximumEntries {
      let trainIndex = index / architectures.count
      let metadata = catalogTestMetadata(
        year: UInt8(1 + trainIndex / 5),
        week: UInt8(1 + trainIndex % 5),
        architecture: architectures[index % architectures.count],
        securityVersion: 7,
        seed: UInt8(truncatingIfNeeded: index))
      let metadataPath = directory.appendingPathComponent("metadata-\(index).trm").path
      try writeCatalogMetadata(metadata, at: metadataPath)
      sources.append(
        TrainReleaseCatalogSource(
          releasePrefix: "/release-\(index)/", metadataPath: metadataPath))
    }
    let output = directory.appendingPathComponent("catalog.trc").path

    let start = Date()
    let emitted = try emitTrainReleaseCatalog(sources: sources, output: output)
    let checked = try checkTrainReleaseCatalog(catalog: output, sources: sources)
    let elapsed = Date().timeIntervalSince(start)
    print(
      "TarwinPackaging catalog benchmark: \(sources.count) entries emitted and checked "
        + "in \(elapsed) s")
    XCTAssertEqual(checked, emitted)
  }

  func testCatalogRejectsNestedReleasePrefixes() {
    let first = catalogTestMetadata(
      year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 20)
    let second = catalogTestMetadata(
      year: 26, week: 1, architecture: .x64, securityVersion: 7, seed: 21)
    XCTAssertThrowsError(
      try makeTrainReleaseCatalog(inputs: [
        catalogTestInput(prefix: "/trains/", metadata: first),
        catalogTestInput(prefix: "/trains/aarch64/", metadata: second),
      ])
    ) { error in
      guard case TrainReleaseCatalogError.nestedReleasePrefix = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCatalogEmissionRefusesExistingOutput() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let metadata = catalogTestMetadata(
      year: 26, week: 1, architecture: .aarch64, securityVersion: 7, seed: 15)
    let metadataPath = directory.appendingPathComponent("train.trm").path
    try writeCatalogMetadata(metadata, at: metadataPath)
    let output = directory.appendingPathComponent("catalog.trc").path
    try Data([1, 2]).write(to: URL(fileURLWithPath: output))

    XCTAssertThrowsError(
      try emitTrainReleaseCatalog(sources: [
        TrainReleaseCatalogSource(releasePrefix: "/train/", metadataPath: metadataPath)
      ], output: output)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseCatalogError, .outputConflict(output))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: output), Data([1, 2]))
  }
}
