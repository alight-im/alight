import Foundation
import Tarboot
import TarwinImage
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

private func evidenceDigest(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func evidenceTrain() throws -> TarwinTrainVersion {
  try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
}

private func evidencePublication() throws -> TrainPublicationReport {
  let train = try evidenceTrain()
  return TrainPublicationReport(
    train: train, systemRoot: evidenceDigest([1]), securityVersion: 7,
    kernelDigest: evidenceDigest([2]), wholeImageBytes: 123_456, kernelChanged: true,
    firmwareChanged: false, tarbootChanged: false, trainWindow: TrainWindow(first: train),
    deltaBases: [evidenceDigest([3]), evidenceDigest([4])], kernelArchitecture: .aarch64,
    tree: TrainPublicationTreeEvidence(bytes: 98_765, digest: evidenceDigest([5, 5])),
    package: TrainValidationSubjectEvidence(bytes: 12_345, digest: evidenceDigest([5, 6])))
}

private func evidenceOptions(now: Int64 = 1_800_000_000) -> TrainPublicationValidationOptions {
  TrainPublicationValidationOptions(
    trustedRoots: [
      TrustedSigningRoot(der: [UInt8]([1, 2, 3, 4]), signerClass: .tesseraRelease)
    ],
    trust: .certified, bootDrivers: ["drivers/nvme", "drivers/net"], revocations: nil,
    now: now, securityFloor: 3)
}

private func evidenceBootableMedia() throws -> BootableRecoveryMediaReport {
  let publication = try evidencePublication()
  return BootableRecoveryMediaReport(
    train: publication,
    bootSet: RecoveryBootSetReport(
      securityVersion: publication.securityVersion,
      systemRoot: publication.systemRoot, kernelDigest: publication.kernelDigest,
      kernelOptions: 0, debugImage: false, kernelArchitecture: .aarch64,
      object: makeRecoveryBootSetObjectEvidence(archive: [7, 7], signature: [8, 8])))
}

private func evidenceMirrorReleaseReport() throws -> TrainMirrorReleaseReport {
  let first = try evidencePublication()
  let secondTrain = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 2))
  var second = first
  second.train = secondTrain
  second.trainWindow = TrainWindow(first: secondTrain)
  second.kernelArchitecture = .x64
  second.systemRoot = evidenceDigest([5, 2])
  second.kernelDigest = evidenceDigest([5, 3])
  let entries = [
    TrainReleaseCatalogEntry(
      releasePrefix: "/trains/aarch64/", train: first.train, securityVersion: 7,
      kernelArchitecture: .aarch64, systemRoot: first.systemRoot,
      packageDigest: evidenceDigest([7, 1]), packageBytes: 10_000,
      metadataBytes: 240, metadataDigest: evidenceDigest([7, 2])),
    TrainReleaseCatalogEntry(
      releasePrefix: "/trains/x64/", train: second.train, securityVersion: 7,
      kernelArchitecture: .x64, systemRoot: second.systemRoot,
      packageDigest: evidenceDigest([8, 1]), packageBytes: 11_000,
      metadataBytes: 240, metadataDigest: evidenceDigest([8, 2])),
  ]
  return TrainMirrorReleaseReport(
    catalog: TrainReleaseCatalog(entries: entries), trains: [first, second],
    publicationObjects: 24, publicationBytes: 4_096,
    metadataBytes: 480, catalogBytes: 320,
    treeBytes: 4_896, treeDigest: evidenceDigest([9, 9]))
}

private func evidenceMetadata(
  for train: TrainPublicationReport, entry: TrainReleaseCatalogEntry
) -> TrainReleaseMetadata {
  TrainReleaseMetadata(
    train: train.train, securityVersion: train.securityVersion,
    kernelArchitecture: entry.kernelArchitecture, systemRoot: train.systemRoot,
    kernelDigest: train.kernelDigest, systemCallTable: evidenceDigest([3, 3]),
    packageDigest: entry.packageDigest, packageBytes: entry.packageBytes,
    kernelChanged: train.kernelChanged, firmwareChanged: train.firmwareChanged,
    tarbootChanged: train.tarbootChanged, trainWindow: train.trainWindow,
    editions: [
      TrainReleaseEdition(baseRoot: .zero, imageSize: train.wholeImageBytes, imageDigest: evidenceDigest([4, 4]))
    ])
}

private func evidenceMirrorFetchReport() throws -> TrainMirrorFetchReport {
  let train = try evidencePublication()
  let entry = TrainReleaseCatalogEntry(
    releasePrefix: "/trains/aarch64/", train: train.train, securityVersion: train.securityVersion,
    kernelArchitecture: .aarch64, systemRoot: train.systemRoot,
    packageDigest: evidenceDigest([6, 6]), packageBytes: 12_345,
    metadataBytes: 240, metadataDigest: evidenceDigest([6, 7]))
  let metadata = evidenceMetadata(for: train, entry: entry)
  return TrainMirrorFetchReport(
    train: train, metadata: metadata, objects: 16, bytes: 4_096,
    packageDigest: entry.packageDigest, packageBytes: entry.packageBytes, formatVersion: 2,
    wholePackageDigest: evidenceDigest([5, 6]))
}

private func evidenceMirrorSelectedFetchReport() throws -> TrainMirrorSelectedFetchReport {
  let package = try evidenceMirrorFetchReport()
  let entry = TrainReleaseCatalogEntry(
    releasePrefix: "/trains/aarch64/", train: package.train.train,
    securityVersion: package.train.securityVersion,
    kernelArchitecture: .aarch64, systemRoot: package.train.systemRoot,
    packageDigest: package.packageDigest, packageBytes: package.packageBytes,
    metadataBytes: 240, metadataDigest: evidenceDigest([6, 7]))
  return TrainMirrorSelectedFetchReport(
    selection: TrainMirrorSelectionReport(
      catalogEntries: 3, catalogBytes: 640, entry: entry,
      metadata: package.metadata, metadataBytes: 240),
    package: package)
}

private func evidenceMirrorSiteReport() throws -> TrainMirrorSiteReport {
  let mirror = try evidenceMirrorReleaseReport()
  var releases: [TrainMirrorSiteReleaseReport] = []
  for (index, pair) in zip(mirror.catalog.entries, mirror.trains).enumerated() {
    let (entry, train) = pair
    releases.append(TrainMirrorSiteReleaseReport(
      releasePrefix: entry.releasePrefix, train: train,
      metadata: evidenceMetadata(for: train, entry: entry),
      objects: 12, bytes: 2_048,
      treeDigest: evidenceDigest([UInt8(10 + index)])))
  }
  return TrainMirrorSiteReport(
    catalog: mirror.catalog, trains: mirror.trains, releases: releases,
    catalogEntries: mirror.catalog.entries.count, catalogBytes: mirror.catalogBytes,
    metadataBytes: mirror.metadataBytes, objects: 24, objectBytes: 4_096,
    treeBytes: mirror.treeBytes, treeDigest: mirror.treeDigest)
}

final class TrainValidationEvidenceTests: XCTestCase {
  func testEvidenceRoundTripsThroughCanonicalBytes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    let packageBytes = (0..<250).map { UInt8($0) }
    try Data(packageBytes).write(to: URL(fileURLWithPath: package))

    let report = try evidencePublication()
    let evidence = try makeTrainPackageValidationEvidence(
      report: TrainPackageArtifactValidationReport(
        train: report, packageBytes: 12_345,
        packageDigest: evidenceDigest([6, 6]),
        wholePackageDigest: evidenceDigest([5, 6])),
      options: evidenceOptions())
    XCTAssertEqual(evidence.operation, .trainPackage)
    XCTAssertEqual(evidence.subject.bytes, 12_345)
    XCTAssertEqual(evidence.subject.digest, evidenceDigest([5, 6]))
    XCTAssertEqual(evidence.revocationBytes, 20)
    XCTAssertEqual(evidence.trustedRootCount, 1)
    XCTAssertEqual(evidence.bootDriverCount, 2)

    let encoded = encodeTrainValidationEvidence(evidence)
    XCTAssertEqual(encoded.count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encoded), evidence)

    let output = root.appendingPathComponent("validation.tvv").path
    try emitTrainValidationEvidence(evidence, output: output)
    XCTAssertEqual(try verifyTrainValidationEvidence(path: output), evidence)
    XCTAssertEqual(try checkTrainValidationEvidence(path: output, expected: evidence), evidence)
    let written = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual([UInt8](written), encoded)
  }

  func testLegacyEvidenceShapesRemainExactlyReproducible() throws {
    let report = try evidencePublication()
    let current = try makeTrainPublicationValidationEvidence(
      report: report, options: evidenceOptions())
    var legacySingle = current
    legacySingle.trainPublicationLineageDigest = nil
    legacySingle.recoveryBootSetLineageDigest = nil
    let singleBytes = encodeTrainValidationEvidence(legacySingle)
    XCTAssertEqual(singleBytes.count, trainValidationEvidenceBytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(singleBytes), legacySingle)

    let mirror = try makeTrainMirrorReleaseValidationEvidence(
      report: evidenceMirrorReleaseReport(), options: evidenceOptions())
    var legacyPopulation = mirror
    legacyPopulation.trainPublicationLineageDigest = nil
    legacyPopulation.recoveryBootSetLineageDigest = nil
    let populationBytes = encodeTrainValidationEvidence(legacyPopulation)
    XCTAssertEqual(populationBytes.count, trainValidationEvidenceV2Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(populationBytes), legacyPopulation)
  }

  func testPublicationEvidenceUsesTheValidationEstablishedObjectTree() throws {
    let report = try evidencePublication()
    let tree = try XCTUnwrap(report.tree)
    let evidence = try makeTrainPublicationValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .trainPublication)
    XCTAssertEqual(evidence.subject.bytes, tree.bytes)
    XCTAssertEqual(evidence.subject.digest, tree.digest)
    XCTAssertNil(evidence.trainPopulation)
    XCTAssertNotNil(evidence.trainPublicationLineageDigest)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changed = report
    changed.tree = TrainPublicationTreeEvidence(
      bytes: tree.bytes, digest: evidenceDigest([5, 6]))
    let changedEvidence = try makeTrainPublicationValidationEvidence(
      report: changed, options: evidenceOptions())
    XCTAssertNotEqual(changedEvidence, evidence)
    XCTAssertNotEqual(changedEvidence.subject.digest, evidence.subject.digest)
    XCTAssertNotEqual(changedEvidence.trainPublicationLineageDigest, evidence.trainPublicationLineageDigest)

    var synthetic = report
    synthetic.tree = nil
    XCTAssertThrowsError(
      try makeTrainPublicationValidationEvidence(report: synthetic, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("publication tree evidence is absent"))
    }
  }

  func testLayoutEvidenceUsesTheCanonicalInventoryAsItsSubject() throws {
    let train = try evidenceTrain()
    let zeroObject = TrainReleaseObjectInventory(size: 0, digest: .zero)
    var objects: [TrainReleaseObjectInventory] = []
    for byte in 0..<6 {
      objects.append(TrainReleaseObjectInventory(
        size: UInt64(100 + byte), digest: evidenceDigest([UInt8(byte)])))
    }
    let inventory = TrainReleaseInventory(
      train: train, securityVersion: 7, package: objects[0], metadata: objects[1],
      recoveryImage: objects[2], recoveryDiskImage: objects[3], recoveryArchive: objects[4],
      recoverySignature: objects[5])
    let publication = try evidencePublication()
    let report = TrainReleaseLayoutReport(
      train: publication,
      bootSet: RecoveryBootSetReport(
        securityVersion: 7, systemRoot: publication.systemRoot,
        kernelDigest: publication.kernelDigest, kernelOptions: 0, debugImage: false,
        kernelArchitecture: .aarch64,
        object: makeRecoveryBootSetObjectEvidence(archive: [7, 7], signature: [8, 8])),
      inventory: inventory)
    let evidence = try makeTrainReleaseLayoutValidationEvidence(
      report: report, options: evidenceOptions())
    let inventoryBytes = encodeTrainReleaseInventory(inventory)
    XCTAssertEqual(evidence.operation, .releaseLayout)
    XCTAssertEqual(evidence.subject.bytes, UInt64(inventoryBytes.count))
    XCTAssertEqual(evidence.subject.digest, evidenceDigest(inventoryBytes))
    XCTAssertNotEqual(evidence.subject.digest, zeroObject.digest)
  }

  func testBundleEvidenceUsesTheCanonicalInventoryAsItsSubject() throws {
    let train = try evidenceTrain()
    var objects: [TrainReleaseObjectInventory] = []
    for byte in 0..<6 {
      objects.append(TrainReleaseObjectInventory(
        size: UInt64(100 + byte), digest: evidenceDigest([UInt8(byte)])))
    }
    let layoutInventory = TrainReleaseInventory(
      train: train, securityVersion: 7, package: objects[0], metadata: objects[1],
      recoveryImage: objects[2], recoveryDiskImage: objects[3], recoveryArchive: objects[4],
      recoverySignature: objects[5])
    let publication = try evidencePublication()
    let layout = TrainReleaseLayoutReport(
      train: publication,
      bootSet: RecoveryBootSetReport(
        securityVersion: 7, systemRoot: publication.systemRoot,
        kernelDigest: publication.kernelDigest, kernelOptions: 0, debugImage: false,
        kernelArchitecture: .aarch64,
        object: makeRecoveryBootSetObjectEvidence(archive: [7, 7], signature: [8, 8])),
      inventory: layoutInventory)
    let bundleInventory = TrainReleaseBundleInventory(
      train: train, securityVersion: 7, systemRoot: publication.systemRoot,
      releaseInventory: TrainReleaseObjectInventory(size: 90, digest: evidenceDigest([9, 0])),
      archive: TrainReleaseObjectInventory(size: 91, digest: evidenceDigest([9, 1])),
      diskImage: TrainReleaseObjectInventory(size: 92, digest: evidenceDigest([9, 2])))
    let report = TrainReleaseBundleReport(
      release: layout, archiveBytes: 91, diskImageBytes: 92, inventory: bundleInventory)
    let evidence = try makeTrainReleaseBundleValidationEvidence(
      report: report, options: evidenceOptions())
    let inventoryBytes = encodeTrainReleaseBundleInventory(bundleInventory)
    XCTAssertEqual(evidence.operation, .releaseBundle)
    XCTAssertEqual(evidence.subject.bytes, UInt64(inventoryBytes.count))
    XCTAssertEqual(evidence.subject.digest, evidenceDigest(inventoryBytes))
    XCTAssertNotNil(evidence.trainPublicationLineageDigest)
    XCTAssertNotNil(evidence.recoveryBootSetLineageDigest)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    // A bundle describing different transport bytes is different evidence even
    // when the train inside the family is unchanged.
    var changedInventory = bundleInventory
    changedInventory.archive = TrainReleaseObjectInventory(size: 91, digest: evidenceDigest([9, 3]))
    let changed = try makeTrainReleaseBundleValidationEvidence(
      report: TrainReleaseBundleReport(
        release: layout, archiveBytes: 91, diskImageBytes: 92, inventory: changedInventory),
      options: evidenceOptions())
    XCTAssertNotEqual(changed.subject.digest, evidence.subject.digest)
    XCTAssertNotEqual(changed.outcomeDigest, evidence.outcomeDigest)
    XCTAssertEqual(changed.trainPublicationLineageDigest, evidence.trainPublicationLineageDigest)

    // A release bundle authenticates the recovery pair inside its layout, so
    // evidence construction refuses a report whose recovery authentication
    // did not bind exact object bytes.
    var unboundLayout = layout
    unboundLayout.bootSet.object = nil
    XCTAssertThrowsError(try makeTrainReleaseBundleValidationEvidence(
      report: TrainReleaseBundleReport(
        release: unboundLayout, archiveBytes: 91, diskImageBytes: 92, inventory: bundleInventory),
      options: evidenceOptions()))
  }

  func testMirrorLayoutEvidenceBindsTheExactObjectTreeTranscript() throws {
    let publication = try evidencePublication()
    let treeDigest = evidenceDigest([6, 1])
    let report = TrainMirrorLayoutReport(
      train: publication, objects: 16, bytes: 2_048, treeDigest: treeDigest)
    let evidence = try makeTrainMirrorLayoutValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .mirrorLayout)
    XCTAssertEqual(evidence.subject.bytes, 2_048)
    XCTAssertEqual(evidence.subject.digest, treeDigest)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changedReport = report
    changedReport.treeDigest = evidenceDigest([6, 2])
    let changed = try makeTrainMirrorLayoutValidationEvidence(
      report: changedReport, options: evidenceOptions())
    XCTAssertNotEqual(changed.outcomeDigest, evidence.outcomeDigest)
    XCTAssertNotEqual(changed.subject.digest, evidence.subject.digest)

    var changedPopulation = report
    changedPopulation.objects += 1
    let changedOutcome = try makeTrainMirrorLayoutValidationEvidence(
      report: changedPopulation, options: evidenceOptions())
    XCTAssertNotEqual(changedOutcome.outcomeDigest, evidence.outcomeDigest)
  }

  func testPackageConsumingEvidenceRejectsAReportWhosePackageWasNotEstablished() throws {
    var publication = try evidencePublication()
    publication.package = nil
    let report = TrainMirrorLayoutReport(
      train: publication, objects: 16, bytes: 2_048, treeDigest: evidenceDigest([6, 1]))
    XCTAssertThrowsError(
      try makeTrainMirrorLayoutValidationEvidence(report: report, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("train package object evidence is absent"))
    }
  }

  func testServedMirrorPayloadEvidenceBindsTheExactObjectTree() throws {
    let publication = try evidencePublication()
    let treeDigest = evidenceDigest([7, 7])
    let report = TrainMirrorReport(
      train: publication, objects: 16, bytes: 2_048, treeDigest: treeDigest)
    let evidence = try makeTrainMirrorValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .servedMirrorPayload)
    XCTAssertEqual(evidence.subject.bytes, 2_048)
    XCTAssertEqual(evidence.subject.digest, treeDigest)
    XCTAssertNil(evidence.trainPopulation)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changed = report
    changed.treeDigest = evidenceDigest([7, 8])
    let changedEvidence = try makeTrainMirrorValidationEvidence(
      report: changed, options: evidenceOptions())
    XCTAssertNotEqual(changedEvidence.outcomeDigest, evidence.outcomeDigest)
    XCTAssertNotEqual(changedEvidence.subject.digest, evidence.subject.digest)
  }

  func testServedMirrorDiscoveryEvidenceBindsTheServedDocumentPair() throws {
    let publication = try evidencePublication()
    let mirror = try evidenceMirrorReleaseReport()
    let entry = try XCTUnwrap(mirror.catalog.entries.first)
    let metadata = evidenceMetadata(for: publication, entry: entry)
    let documentDigest = evidenceDigest([8, 8])
    let report = TrainMirrorDiscoveryReport(
      train: publication, metadata: metadata, catalogEntry: entry,
      catalogEntries: 2, metadataBytes: 240, catalogBytes: 320,
      documentDigest: documentDigest)
    let evidence = try makeTrainMirrorDiscoveryValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .servedMirrorDiscovery)
    XCTAssertEqual(evidence.subject.bytes, 560)
    XCTAssertEqual(evidence.subject.digest, documentDigest)
    XCTAssertNil(evidence.trainPopulation)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changed = report
    changed.catalogEntries = 3
    let changedEvidence = try makeTrainMirrorDiscoveryValidationEvidence(
      report: changed, options: evidenceOptions())
    XCTAssertNotEqual(changedEvidence.outcomeDigest, evidence.outcomeDigest)
    XCTAssertEqual(changedEvidence.subject, evidence.subject)
  }

  func testServedMirrorFetchEvidenceBindsTheRetainedPackageAndReconstruction() throws {
    let report = try evidenceMirrorFetchReport()
    let evidence = try makeTrainMirrorFetchValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .servedMirrorFetch)
    XCTAssertEqual(evidence.subject.bytes, report.packageBytes)
    XCTAssertEqual(evidence.subject.digest, report.wholePackageDigest)
    XCTAssertNotEqual(evidence.subject.digest, report.packageDigest)
    XCTAssertEqual(evidence.trainPackageObject, evidence.subject)
    XCTAssertNil(evidence.trainPopulation)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changedFormat = report
    changedFormat.formatVersion = 1
    let changedFormatEvidence = try makeTrainMirrorFetchValidationEvidence(
      report: changedFormat, options: evidenceOptions())
    XCTAssertNotEqual(changedFormatEvidence.outcomeDigest, evidence.outcomeDigest)
    XCTAssertEqual(changedFormatEvidence.subject, evidence.subject)

    var changedMetadata = report
    changedMetadata.metadata.editions[0].imageSize += 1
    let changedMetadataEvidence = try makeTrainMirrorFetchValidationEvidence(
      report: changedMetadata, options: evidenceOptions())
    XCTAssertNotEqual(changedMetadataEvidence.outcomeDigest, evidence.outcomeDigest)
  }

  func testLegacyMirrorFetchEvidenceKeepsTheHistoricalMetadataIdentitySubject() throws {
    let report = try evidenceMirrorFetchReport()
    let evidence = try makeLegacyTrainMirrorFetchValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.subject.bytes, report.packageBytes)
    XCTAssertEqual(evidence.subject.digest, report.packageDigest)
    XCTAssertNotEqual(evidence.subject.digest, report.wholePackageDigest)
    XCTAssertNil(evidence.trainPackageObject)
    XCTAssertNil(evidence.trainPublicationLineageDigest)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceBytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)
  }

  func testLegacySelectedMirrorFetchEvidenceKeepsTheHistoricalSubject() throws {
    let report = try evidenceMirrorSelectedFetchReport()
    let evidence = try makeLegacyTrainMirrorSelectedFetchValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .servedMirrorSelectedFetch)
    XCTAssertEqual(evidence.subject.bytes, report.package.packageBytes)
    XCTAssertEqual(evidence.subject.digest, report.package.packageDigest)
    XCTAssertNotEqual(evidence.subject.digest, report.package.wholePackageDigest)
    XCTAssertNil(evidence.trainPackageObject)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceBytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)
  }

  func testMirrorFetchEvidenceRejectsAnUnestablishedWholePackageObject() throws {
    var report = try evidenceMirrorFetchReport()
    report.wholePackageDigest = .zero

    XCTAssertThrowsError(
      try makeTrainMirrorFetchValidationEvidence(report: report, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("train package object evidence is unestablished"))
    }
  }

  func testPackageEvidenceSubjectMustBeTheExactPackageObject() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    try Data([UInt8](repeating: 3, count: 32)).write(to: URL(fileURLWithPath: package))

    XCTAssertThrowsError(
      try makeTrainPackageValidationEvidence(
        path: package, report: evidencePublication(), options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("train package object evidence is not the validation subject"))
    }
  }

  func testServedMirrorSiteEvidenceRoundTripsAsATrainPopulationRecord() throws {
    let report = try evidenceMirrorSiteReport()
    let evidence = try makeTrainMirrorSiteValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .servedMirrorSite)
    XCTAssertEqual(evidence.subject.bytes, report.treeBytes)
    XCTAssertEqual(evidence.subject.digest, report.treeDigest)
    XCTAssertEqual(evidence.trainPopulation?.count, 2)
    XCTAssertEqual(evidence.revocationBytes, 40)
    XCTAssertEqual(encodeTrainValidationEvidence(evidence).count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence)), evidence)

    var changedMetadata = report
    changedMetadata.releases[0].metadata.editions[0].imageSize += 1
    let changedEvidence = try makeTrainMirrorSiteValidationEvidence(
      report: changedMetadata, options: evidenceOptions())
    XCTAssertNotEqual(changedEvidence.outcomeDigest, evidence.outcomeDigest)

    var inconsistent = report
    inconsistent.releases.removeLast()
    XCTAssertThrowsError(
      try makeTrainMirrorSiteValidationEvidence(report: inconsistent, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("mirror site train population is inconsistent"))
    }
  }

  func testMirrorReleaseEvidenceRoundTripsAsATrainPopulationRecord() throws {
    let report = try evidenceMirrorReleaseReport()
    let evidence = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions())

    XCTAssertEqual(evidence.operation, .mirrorRelease)
    XCTAssertEqual(evidence.subject.bytes, report.treeBytes)
    XCTAssertEqual(evidence.subject.digest, report.treeDigest)
    XCTAssertEqual(evidence.trainPopulation?.count, 2)
    XCTAssertEqual(evidence.revocationBytes, 40)

    let encoded = encodeTrainValidationEvidence(evidence)
    XCTAssertEqual(encoded.count, trainValidationEvidenceV3Bytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encoded), evidence)
  }

  func testMirrorReleaseEvidenceBindsPopulationPolicyAndCompleteTreeOutcome() throws {
    let report = try evidenceMirrorReleaseReport()
    let base = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions())

    var changedTree = report
    changedTree.treeDigest = evidenceDigest([9, 8])
    let changedTreeEvidence = try makeTrainMirrorReleaseValidationEvidence(
      report: changedTree, options: evidenceOptions())
    XCTAssertNotEqual(changedTreeEvidence.subject.digest, base.subject.digest)
    XCTAssertNotEqual(changedTreeEvidence.outcomeDigest, base.outcomeDigest)

    var reversed = report
    reversed.catalog.entries.reverse()
    reversed.trains.reverse()
    let reversedEvidence = try makeTrainMirrorReleaseValidationEvidence(
      report: reversed, options: evidenceOptions())
    XCTAssertNotEqual(reversedEvidence.trainPopulation?.digest, base.trainPopulation?.digest)
    XCTAssertNotEqual(reversedEvidence.policyDigest, base.policyDigest)
    XCTAssertNotEqual(reversedEvidence.outcomeDigest, base.outcomeDigest)

    var options = evidenceOptions()
    options.bootDrivers.reverse()
    let changedPolicy = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: options)
    XCTAssertNotEqual(changedPolicy.policyDigest, base.policyDigest)

    var explicitOptions = evidenceOptions()
    explicitOptions.revocations = [9, 8, 7]
    let explicitPolicy = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: explicitOptions)
    XCTAssertEqual(explicitPolicy.revocationBytes, 6)
    XCTAssertNotEqual(explicitPolicy.policyDigest, base.policyDigest)
  }

  func testMirrorReleaseEvidenceBindsReleaseSpecificRevocationsInPopulationOrder() throws {
    let report = try evidenceMirrorReleaseReport()
    let firstTrain = report.trains[0].train
    var firstRevocations = emptyRevocations(train: firstTrain)
    // One canonical serial entry: role release, serial length one, serial 0x42.
    firstRevocations[12] = 1
    firstRevocations.append(contentsOf: [0, 1, 0, 0, 0x42])
    firstRevocations.append(contentsOf: [UInt8](repeating: 0, count: 19))

    let base = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions())
    let bound = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions(),
      sourceRevocations: ["/trains/aarch64/": firstRevocations])
    XCTAssertEqual(base.revocationBytes, 40)
    XCTAssertEqual(bound.revocationBytes, 64)
    XCTAssertNotEqual(bound.policyDigest, base.policyDigest)

    // The same member attached to the other catalog prefix changes the
    // population transcript rather than merely the presence of the bytes.
    let rebound = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions(),
      sourceRevocations: ["/trains/x64/": firstRevocations])
    XCTAssertEqual(rebound.revocationBytes, bound.revocationBytes)
    XCTAssertNotEqual(rebound.policyDigest, bound.policyDigest)

    XCTAssertThrowsError(
      try makeTrainMirrorReleaseValidationEvidence(
        report: report, options: evidenceOptions(),
        sourceRevocations: ["/trains/foreign/": firstRevocations])
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("revocation source prefix is absent"))
    }
  }

  func testMirrorReleaseEvidenceRejectsAnInconsistentReportPopulation() throws {
    var missingTrain = try evidenceMirrorReleaseReport()
    missingTrain.trains.removeLast()
    XCTAssertThrowsError(
      try makeTrainMirrorReleaseValidationEvidence(report: missingTrain, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("mirror release train population is inconsistent"))
    }

    var mismatchedTrain = try evidenceMirrorReleaseReport()
    mismatchedTrain.trains[0].securityVersion += 1
    XCTAssertThrowsError(
      try makeTrainMirrorReleaseValidationEvidence(report: mismatchedTrain, options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("mirror release train population is inconsistent"))
    }
  }

  func testPopulationEvidenceIsCanonicalOnlyForMirrorPopulationOperations() throws {
    let report = try evidenceMirrorReleaseReport()
    var evidence = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions())
    evidence.operation = .trainPublication
    let encoded = encodeTrainValidationEvidence(evidence)
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encoded)) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .malformedEvidence("train package object"))
    }
  }

  func testVersionThreeEvidenceRejectsWrongRecoveryLineageShape() throws {
    var evidence = try makeTrainPublicationValidationEvidence(
      report: evidencePublication(), options: evidenceOptions())
    evidence.recoveryBootSetLineageDigest = evidenceDigest([9, 9])
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence))) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("recovery boot-set lineage"))
    }

    let media = try evidenceBootableMedia()
    var missingRecovery = try makeBootableRecoveryVolumeImageValidationEvidence(
      report: BootableRecoveryVolumeImageValidationReport(
        media: media, imageBytes: 513, imageDigest: evidenceDigest([8, 1])),
      options: evidenceOptions())
    missingRecovery.recoveryBootSetLineageDigest = nil
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(missingRecovery))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("recovery boot-set lineage"))
    }

    var missingPublication = evidence
    missingPublication.recoveryBootSetLineageDigest = nil
    missingPublication.trainPublicationLineageDigest = nil
    // Nil lineage is the legacy-version spelling rather than malformed input;
    // the exact gate is the layer that rejects it for a current release.
    XCTAssertEqual(
      encodeTrainValidationEvidence(missingPublication).count,
      trainValidationEvidenceBytes)
  }

  func testVersionThreeEvidenceRequiresTheExactPackageObjectShape() throws {
    let artifact = TrainPackageArtifactValidationReport(
      train: try evidencePublication(), packageBytes: 12_345,
      packageDigest: evidenceDigest([6, 6]), wholePackageDigest: evidenceDigest([5, 6]))
    var missing = try makeTrainPackageValidationEvidence(
      report: artifact, options: evidenceOptions())
    missing.trainPackageObject = nil
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(missing))) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError, .malformedEvidence("train package object"))
    }

    var zeroDigest = try makeTrainPackageValidationEvidence(
      report: artifact, options: evidenceOptions())
    zeroDigest.trainPackageObject = TrainValidationSubjectEvidence(bytes: 12_345, digest: .zero)
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(zeroDigest))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError, .malformedEvidence("train population binding"))
    }

    var forbidden = try makeTrainPublicationValidationEvidence(
      report: evidencePublication(), options: evidenceOptions())
    forbidden.trainPackageObject = TrainValidationSubjectEvidence(
      bytes: 12_345, digest: evidenceDigest([5, 6]))
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(forbidden))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError, .malformedEvidence("train package object"))
    }
  }

  func testMirrorReleaseEvidenceRejectsACanonicallyImpossiblePopulationCount() throws {
    var evidence = try makeTrainMirrorReleaseValidationEvidence(
      report: evidenceMirrorReleaseReport(), options: evidenceOptions())
    let populationDigest = try XCTUnwrap(evidence.trainPopulation).digest
    // Exercise the legacy version-2 decoder shape; version 3 rejects a zero
    // population even earlier because its operation shape is inconsistent.
    evidence.trainPublicationLineageDigest = nil
    evidence.recoveryBootSetLineageDigest = nil
    evidence.trainPopulation = TrainValidationTrainPopulation(
      count: 0, digest: populationDigest)
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(evidence))) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("train population count"))
    }
  }

  func testVersionThreeEvidenceRejectsPopulationBindingDamage() throws {
    // A population operation whose record carries no population fields at all
    // is not the canonical shape of that operation, even when every other
    // field is intact.
    var missingPopulation = try makeTrainMirrorReleaseValidationEvidence(
      report: evidenceMirrorReleaseReport(), options: evidenceOptions())
    missingPopulation.trainPopulation = nil
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(missingPopulation))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("train population format"))
    }

    // A nonzero population count with a zero digest is never the digest of a
    // real catalog population, so the framing is damaged rather than merely
    // unusual.
    var zeroDigest = try makeTrainMirrorReleaseValidationEvidence(
      report: evidenceMirrorReleaseReport(), options: evidenceOptions())
    zeroDigest.trainPopulation = TrainValidationTrainPopulation(count: 2, digest: .zero)
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(zeroDigest))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("train population binding"))
    }

    // A single-train operation cannot smuggle a population binding into the
    // shared fields: the operation decides the shape.
    var smuggled = try makeTrainPublicationValidationEvidence(
      report: evidencePublication(), options: evidenceOptions())
    let populationDigest = try XCTUnwrap(zeroDigest.trainPopulation).digest
    smuggled.trainPopulation = TrainValidationTrainPopulation(count: 1, digest: populationDigest)
    XCTAssertThrowsError(
      try decodeTrainValidationEvidence(encodeTrainValidationEvidence(smuggled))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("train package object"))
    }
  }

  func testMirrorReleaseEvidenceConstructorScalesToTheCatalogPopulationBound() throws {
    let template = try evidenceMirrorReleaseReport()
    var entries: [TrainReleaseCatalogEntry] = []
    var trains: [TrainPublicationReport] = []
    entries.reserveCapacity(trainReleaseCatalogMaximumEntries)
    trains.reserveCapacity(trainReleaseCatalogMaximumEntries)
    var versions: [TarwinTrainVersion] = []
    versionLoop: for year in 1...99 {
      for month in 1...12 {
        for week in 1...5 {
          versions.append(
            try XCTUnwrap(
              TarwinTrainVersion(year: UInt8(year), month: UInt8(month), week: UInt8(week))))
          if versions.count == trainReleaseCatalogMaximumEntries { break versionLoop }
        }
      }
    }
    for (index, version) in Array(versions.reversed()).enumerated() {
      var train = try XCTUnwrap(template.trains.first)
      train.train = version
      train.trainWindow = TrainWindow(first: version)
      var entry = try XCTUnwrap(template.catalog.entries.first)
      entry.releasePrefix = String(format: "/t%04d/", index)
      entry.train = version
      entry.packageDigest = evidenceDigest([UInt8(index & 0xff), 1])
      entries.append(entry)
      trains.append(train)
    }
    let catalog = TrainReleaseCatalog(entries: entries)
    XCTAssertEqual(
      try decodeTrainReleaseCatalog(encodeTrainReleaseCatalog(catalog)), catalog)
    let report = TrainMirrorReleaseReport(
      catalog: catalog, trains: trains,
      publicationObjects: template.publicationObjects,
      publicationBytes: template.publicationBytes,
      metadataBytes: template.metadataBytes, catalogBytes: template.catalogBytes,
      treeBytes: template.treeBytes, treeDigest: template.treeDigest)
    let start = Date()
    let evidence = try makeTrainMirrorReleaseValidationEvidence(
      report: report, options: evidenceOptions())
    let elapsed = Date().timeIntervalSince(start)
    print(
      "mirror release evidence benchmark: \(trains.count) train population bound "
        + "in \(elapsed)s")
    XCTAssertEqual(evidence.trainPopulation?.count, UInt64(trainReleaseCatalogMaximumEntries))
    XCTAssertEqual(evidence.revocationBytes, UInt64(20 * trainReleaseCatalogMaximumEntries))
  }

  func testRecoveryImageEvidenceBindsTheArtifactReportValidationProduced() throws {
    let media = try evidenceBootableMedia()
    let volumeDigest = evidenceDigest([8, 1])
    let volume = try makeBootableRecoveryVolumeImageValidationEvidence(
      report: BootableRecoveryVolumeImageValidationReport(
        media: media, imageBytes: 513, imageDigest: volumeDigest),
      options: evidenceOptions())
    XCTAssertEqual(volume.operation, .recoveryVolumeImage)
    XCTAssertEqual(volume.subject.bytes, 513)
    XCTAssertEqual(volume.subject.digest, volumeDigest)
    XCTAssertEqual(try decodeTrainValidationEvidence(encodeTrainValidationEvidence(volume)), volume)

    let diskDigest = evidenceDigest([8, 2])
    let disk = try makeBootableRecoveryDiskImageValidationEvidence(
      report: BootableRecoveryDiskImageValidationReport(
        media: media, imageBytes: 1025, imageDigest: diskDigest),
      options: evidenceOptions())
    XCTAssertEqual(disk.operation, .recoveryDiskImage)
    XCTAssertEqual(disk.subject.bytes, 1025)
    XCTAssertEqual(disk.subject.digest, diskDigest)

    var changedMedia = media
    changedMedia.bootSet.kernelOptions = 1
    let changed = try makeBootableRecoveryVolumeImageValidationEvidence(
      report: BootableRecoveryVolumeImageValidationReport(
        media: changedMedia, imageBytes: 513, imageDigest: volumeDigest),
      options: evidenceOptions())
    XCTAssertNotEqual(changed.outcomeDigest, volume.outcomeDigest)
    XCTAssertEqual(volume.recoveryBootSetLineageDigest, disk.recoveryBootSetLineageDigest)

    var changedObjectMedia = media
    changedObjectMedia.bootSet.object = makeRecoveryBootSetObjectEvidence(
      archive: [7, 7, 1], signature: [8, 8])
    let changedObject = try makeBootableRecoveryVolumeImageValidationEvidence(
      report: BootableRecoveryVolumeImageValidationReport(
        media: changedObjectMedia, imageBytes: 513, imageDigest: volumeDigest),
      options: evidenceOptions())
    XCTAssertNotEqual(changedObject.recoveryBootSetLineageDigest, volume.recoveryBootSetLineageDigest)
    XCTAssertNotEqual(changedObject, volume)
  }

  func testRecoveryEvidenceRequiresExactObjectLineage() throws {
    var media = try evidenceBootableMedia()
    media.bootSet.object = nil
    XCTAssertThrowsError(
      try makeBootableRecoveryVolumeImageValidationEvidence(
        report: BootableRecoveryVolumeImageValidationReport(
          media: media, imageBytes: 513, imageDigest: evidenceDigest([8, 1])),
        options: evidenceOptions())
    ) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("recovery boot-set object evidence is absent"))
    }
  }

  func testRecoveryObjectEvidenceBenchmarkCoversReleaseSizedInputs() throws {
    var archive = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
    for index in stride(from: 0, to: archive.count, by: 4096) {
      archive[index] = UInt8(truncatingIfNeeded: index / 4096)
    }
    let signature = [UInt8](repeating: 7, count: 4 * 1024)
    let start = ContinuousClock.now
    var digest = makeRecoveryBootSetObjectEvidence(archive: archive, signature: signature)
    for _ in 0..<16 {
      digest = makeRecoveryBootSetObjectEvidence(archive: archive, signature: signature)
    }
    let elapsed = ContinuousClock.now - start
    print(
      "recovery object evidence benchmark: 16 x \(digest.bytes) input bytes digested in \(elapsed)")
    XCTAssertEqual(digest.bytes, UInt64(archive.count + signature.count))
    XCTAssertEqual(
      digest, makeRecoveryBootSetObjectEvidence(archive: archive, signature: signature))
  }

  func testPolicyDigestChangesWithEveryPolicyInput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    let packageBytes = [UInt8](repeating: 7, count: 128)
    try Data(packageBytes).write(to: URL(fileURLWithPath: package))
    var report = try evidencePublication()
    report.package = TrainValidationSubjectEvidence(
      bytes: UInt64(packageBytes.count), digest: evidenceDigest(packageBytes))
    func make(_ mutate: (inout TrainPublicationValidationOptions) -> Void = { _ in }) throws
      -> TrainValidationEvidence
    {
      var options = evidenceOptions()
      mutate(&options)
      return try makeTrainPackageValidationEvidence(path: package, report: report, options: options)
    }
    let base = try make()
    var changed: [TrainValidationEvidence] = []
    changed.append(try make { $0.now += 1 })
    changed.append(try make { $0.securityFloor += 1 })
    changed.append(try make { $0.trust = .standard })
    changed.append(try make { $0.bootDrivers.reverse() })
    changed.append(try make { $0.trustedRoots[0].der.append(9) })
    changed.append(try make { $0.revocations = [0x54, 0x52, 0x56, 0x31, 26, 11, 1] + [UInt8](repeating: 0, count: 13) })
    for candidate in changed {
      XCTAssertNotEqual(candidate.policyDigest, base.policyDigest)
      XCTAssertNotEqual(candidate, base)
    }
  }

  func testOutcomeDigestChangesWithValidationReportFacts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    let packageBytes = [UInt8](repeating: 5, count: 32)
    try Data(packageBytes).write(to: URL(fileURLWithPath: package))
    func make(_ report: TrainPublicationReport) throws -> TrainValidationEvidence {
      var report = report
      report.package = TrainValidationSubjectEvidence(
        bytes: UInt64(packageBytes.count), digest: evidenceDigest(packageBytes))
      return try makeTrainPackageValidationEvidence(path: package, report: report, options: evidenceOptions())
    }
    let baseReport = try evidencePublication()
    let base = try make(baseReport)
    var changed: [TrainValidationEvidence] = []
    var firmware = baseReport
    firmware.firmwareChanged = true
    changed.append(try make(firmware))
    var deltas = baseReport
    deltas.deltaBases.reverse()
    changed.append(try make(deltas))
    var architecture = baseReport
    architecture.kernelArchitecture = .x64
    changed.append(try make(architecture))
    var rootFact = baseReport
    rootFact.systemRoot = evidenceDigest([9])
    changed.append(try make(rootFact))
    for candidate in changed {
      XCTAssertNotEqual(candidate.outcomeDigest, base.outcomeDigest)
      XCTAssertNotEqual(candidate, base)
    }
    var absentArchitecture = baseReport
    absentArchitecture.kernelArchitecture = nil
    XCTAssertThrowsError(try make(absentArchitecture)) { error in
      XCTAssertEqual(
        error as? TrainValidationEvidenceError,
        .unsupportedReport("train kernel architecture is absent"))
    }
  }

  func testMalformedAndTamperedEvidenceIsRejected() throws {
    let report = try evidencePublication()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    try Data([UInt8](repeating: 3, count: 64)).write(to: URL(fileURLWithPath: package))
    let evidence = try makeTrainPackageValidationEvidence(
      path: package, report: report, options: evidenceOptions())
    var encoded = encodeTrainValidationEvidence(evidence)

    XCTAssertThrowsError(try decodeTrainValidationEvidence(encoded + [0])) { error in
      XCTAssertEqual(error as? TrainValidationEvidenceError, .malformedEvidence("size"))
    }
    encoded[4] = 2
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encoded)) { error in
      XCTAssertEqual(error as? TrainValidationEvidenceError, .malformedEvidence("format version"))
    }
    encoded = encodeTrainValidationEvidence(evidence)
    encoded[80] ^= 1
    XCTAssertThrowsError(try decodeTrainValidationEvidence(encoded)) { error in
      XCTAssertEqual(error as? TrainValidationEvidenceError, .evidenceDigestMismatch)
    }

    let oversized = root.appendingPathComponent("oversized.tvv").path
    try Data(encoded + [0]).write(to: URL(fileURLWithPath: oversized))
    XCTAssertThrowsError(try verifyTrainValidationEvidence(path: oversized)) { error in
      XCTAssertEqual(error as? TrainValidationEvidenceError, .malformedEvidence("size"))
    }

    let output = root.appendingPathComponent("validation.tvv").path
    try emitTrainValidationEvidence(evidence, output: output)
    var changed = evidence
    changed.securityFloor += 1
    XCTAssertThrowsError(try checkTrainValidationEvidence(path: output, expected: changed)) { error in
      guard case TrainValidationEvidenceError.evidenceMismatch = error else {
        return XCTFail("unexpected error \(error)")
      }
    }
  }

  func testEvidenceOutputRefusesToOverwrite() throws {
    let report = try evidencePublication()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    try Data([1]).write(to: URL(fileURLWithPath: package))
    let evidence = try makeTrainPackageValidationEvidence(
      path: package, report: report, options: evidenceOptions())
    let output = root.appendingPathComponent("validation.tvv").path
    try Data([0]).write(to: URL(fileURLWithPath: output))
    XCTAssertThrowsError(try emitTrainValidationEvidence(evidence, output: output)) { error in
      XCTAssertEqual(error as? TrainValidationEvidenceError, .outputConflict(output))
    }
  }
}
