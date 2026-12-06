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
    deltaBases: [evidenceDigest([3]), evidenceDigest([4])], kernelArchitecture: .aarch64)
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
      kernelOptions: 0, debugImage: false, kernelArchitecture: .aarch64))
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
        train: report, packageBytes: UInt64(packageBytes.count),
        packageDigest: evidenceDigest(Array(packageBytes.dropLast(32))),
        wholePackageDigest: evidenceDigest(packageBytes)),
      options: evidenceOptions())
    XCTAssertEqual(evidence.operation, .trainPackage)
    XCTAssertEqual(evidence.subject.bytes, 250)
    XCTAssertEqual(evidence.subject.digest, evidenceDigest(packageBytes))
    XCTAssertEqual(evidence.revocationBytes, 20)
    XCTAssertEqual(evidence.trustedRootCount, 1)
    XCTAssertEqual(evidence.bootDriverCount, 2)

    let encoded = encodeTrainValidationEvidence(evidence)
    XCTAssertEqual(encoded.count, trainValidationEvidenceBytes)
    XCTAssertEqual(try decodeTrainValidationEvidence(encoded), evidence)

    let output = root.appendingPathComponent("validation.tvv").path
    try emitTrainValidationEvidence(evidence, output: output)
    XCTAssertEqual(try verifyTrainValidationEvidence(path: output), evidence)
    XCTAssertEqual(try checkTrainValidationEvidence(path: output, expected: evidence), evidence)
    let written = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual([UInt8](written), encoded)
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
        kernelArchitecture: .aarch64),
      inventory: inventory)
    let evidence = try makeTrainReleaseLayoutValidationEvidence(
      report: report, options: evidenceOptions())
    let inventoryBytes = encodeTrainReleaseInventory(inventory)
    XCTAssertEqual(evidence.operation, .releaseLayout)
    XCTAssertEqual(evidence.subject.bytes, UInt64(inventoryBytes.count))
    XCTAssertEqual(evidence.subject.digest, evidenceDigest(inventoryBytes))
    XCTAssertNotEqual(evidence.subject.digest, zeroObject.digest)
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
  }

  func testPolicyDigestChangesWithEveryPolicyInput() throws {
    let report = try evidencePublication()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let package = root.appendingPathComponent("train.tpk").path
    try Data([UInt8](repeating: 7, count: 128)).write(to: URL(fileURLWithPath: package))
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
    try Data([UInt8](repeating: 5, count: 32)).write(to: URL(fileURLWithPath: package))
    func make(_ report: TrainPublicationReport) throws -> TrainValidationEvidence {
      try makeTrainPackageValidationEvidence(path: package, report: report, options: evidenceOptions())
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
