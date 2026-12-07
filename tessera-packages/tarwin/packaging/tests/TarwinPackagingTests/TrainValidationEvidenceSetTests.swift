import Foundation
import TarwinImage
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

private func setTestDigest(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func setTestDigest(_ seed: UInt8, index: Int) -> Digest256 {
  setTestDigest([
    seed,
    UInt8(truncatingIfNeeded: index >> 24),
    UInt8(truncatingIfNeeded: index >> 16),
    UInt8(truncatingIfNeeded: index >> 8),
    UInt8(truncatingIfNeeded: index),
  ])
}

private func setTestEvidence(
  operation: TrainValidationEvidenceOperation = .trainPackage, index: Int
) throws -> TrainValidationEvidence {
  let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
  let population: TrainValidationTrainPopulation?
  if operation == .mirrorRelease || operation == .servedMirrorSite {
    population = TrainValidationTrainPopulation(count: 1, digest: setTestDigest(6, index: index))
  } else {
    population = nil
  }
  return TrainValidationEvidence(
    operation: operation, train: train, kernelArchitecture: .aarch64,
    trust: .certified, securityVersion: 7, now: 1_800_000_000 + Int64(index),
    securityFloor: 3, trustedRootCount: 1, bootDriverCount: 2, revocationBytes: 20,
    systemRoot: setTestDigest(1, index: index), kernelDigest: setTestDigest(2, index: index),
    subject: TrainValidationSubjectEvidence(
      bytes: UInt64(1000 + index), digest: setTestDigest(3, index: index)),
    outcomeDigest: setTestDigest(4, index: index),
    policyDigest: setTestDigest(5, index: index), trainPopulation: population)
}

private func coherentGateEvidence(
  operation: TrainValidationEvidenceOperation, salt: Int
) throws -> TrainValidationEvidence {
  var evidence = try setTestEvidence(operation: operation, index: 1)
  // The operation and subject necessarily differ between validation records;
  // every train and installation-policy fact is then reset to one release
  // gate's coherent values. Salt keeps two records of one operation distinct
  // when a test needs the conflicting-operation refusal.
  evidence.subject = TrainValidationSubjectEvidence(
    bytes: UInt64(10_000 + salt), digest: setTestDigest(8, index: salt))
  evidence.outcomeDigest = setTestDigest(9, index: salt)
  // Exact lineage is deliberately independent of the subject and outcome so a
  // coherent release gate exercises only the release object binding.
  evidence.trainPublicationLineageDigest = setTestDigest(14, index: 1)
  switch operation {
  case .releaseLayout, .macOSArchive, .macOSDiskImage, .releaseBundle,
    .recoveryVolumeImage, .recoveryDiskImage, .bootableRecoveryMedia:
    evidence.recoveryBootSetLineageDigest = setTestDigest(15, index: 1)
  default:
    evidence.recoveryBootSetLineageDigest = nil
  }
  if operation == .mirrorRelease || operation == .servedMirrorSite {
    evidence.trainPopulation = TrainValidationTrainPopulation(
      count: 1, digest: setTestDigest(10, index: 1))
  } else {
    evidence.trainPopulation = nil
  }
  evidence.trainPackageObject = operationConsumesTrainPackageObject(operation)
    ? TrainValidationSubjectEvidence(bytes: 20_000, digest: setTestDigest(16, index: 1))
    : nil
  return evidence
}

private let allGateOperations: [TrainValidationEvidenceOperation] = [
  .trainPackage, .releaseLayout, .macOSArchive, .macOSDiskImage, .releaseBundle,
  .recoveryVolumeImage, .recoveryDiskImage, .mirrorLayout, .carriedRecoveryMedia,
  .bootableRecoveryMedia, .mirrorRelease, .servedMirrorPayload, .servedMirrorDiscovery,
  .servedMirrorSite, .servedMirrorFetch, .servedMirrorSelectedFetch, .trainPublication,
]

private func replaceEvidenceSetTrailer(_ bytes: [UInt8]) -> [UInt8] {
  var changed = bytes
  let covered = changed.count - trainValidationEvidenceSetTrailerBytes
  let digest = changed[0..<covered].withUnsafeBytes { SHA256.hash($0) }
  for index in 0..<32 { changed[covered + index] = digest.byte(index) }
  return changed
}

final class TrainValidationEvidenceSetTests: XCTestCase {
  func testEvidenceSetRoundTripsIndependentOfInputOrder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let first = try setTestEvidence(operation: .trainPackage, index: 1)
    let second = try setTestEvidence(operation: .releaseLayout, index: 2)
    let forward = try makeTrainValidationEvidenceSet(evidence: [first, second])
    let backward = try makeTrainValidationEvidenceSet(evidence: [second, first])
    XCTAssertEqual(forward, backward)
    XCTAssertEqual(forward.evidence.count, 2)

    let encoded = encodeTrainValidationEvidenceSet(forward)
    XCTAssertEqual(encoded.count, 16 + 2 * (8 + trainValidationEvidenceBytes) + 32)
    XCTAssertEqual(try decodeTrainValidationEvidenceSet(encoded), forward)

    let output = root.appendingPathComponent(trainValidationEvidenceSetObjectName).path
    try emitTrainValidationEvidenceSet(forward, output: output)
    XCTAssertEqual(try verifyTrainValidationEvidenceSet(path: output), forward)
    XCTAssertEqual(
      try checkTrainValidationEvidenceSet(path: output, evidence: [second, first]), forward)
    XCTAssertThrowsError(try checkTrainValidationEvidenceSet(path: output, evidence: [first])) {
      XCTAssertEqual($0 as? TrainValidationEvidenceSetError, .evidenceSetMismatch(output))
    }
    let written = try XCTUnwrap(FileManager.default.contents(atPath: output))
    XCTAssertEqual([UInt8](written), encoded)
  }

  func testMixedSingleTrainAndPopulationEvidenceRoundTrips() throws {
    let single = try setTestEvidence(operation: .trainPackage, index: 1)
    let population = try setTestEvidence(operation: .mirrorRelease, index: 2)
    let set = try makeTrainValidationEvidenceSet(evidence: [population, single])
    let encoded = encodeTrainValidationEvidenceSet(set)
    XCTAssertEqual(
      encoded.count,
      trainValidationEvidenceSetHeaderBytes
        + trainValidationEvidenceSetEntryHeaderBytes + trainValidationEvidenceBytes
        + trainValidationEvidenceSetEntryHeaderBytes + trainValidationEvidenceV2Bytes
        + trainValidationEvidenceSetTrailerBytes)
    XCTAssertEqual(try decodeTrainValidationEvidenceSet(encoded), set)
    XCTAssertEqual(set.evidence.map(\.operation), [.trainPackage, .mirrorRelease])
  }

  func testDuplicateAndEmptyEvidencePopulationsAreRefused() throws {
    let evidence = try setTestEvidence(index: 1)
    XCTAssertThrowsError(try makeTrainValidationEvidenceSet(evidence: [])) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceSetError,
        .malformedEvidenceSet("entry count"))
    }
    XCTAssertThrowsError(try makeTrainValidationEvidenceSet(evidence: [evidence, evidence])) {
      XCTAssertEqual($0 as? TrainValidationEvidenceSetError, .duplicateEvidence)
    }
    XCTAssertThrowsError(
      try makeTrainValidationEvidenceSet(
        evidence: Array(repeating: evidence, count: trainValidationEvidenceSetMaximumEntries + 1))
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceSetError,
        .malformedEvidenceSet("entry count"))
    }
  }

  func testEvidenceSetRejectsTamperingAndNoncanonicalMemberOrder() throws {
    let first = try setTestEvidence(operation: .trainPackage, index: 1)
    let second = try setTestEvidence(operation: .releaseLayout, index: 2)
    let set = try makeTrainValidationEvidenceSet(evidence: [first, second])
    let encoded = encodeTrainValidationEvidenceSet(set)

    var tampered = encoded
    tampered[tampered.count - 1] ^= 1
    XCTAssertThrowsError(try decodeTrainValidationEvidenceSet(tampered)) {
      XCTAssertEqual($0 as? TrainValidationEvidenceSetError, .evidenceSetDigestMismatch)
    }

    // Both members are format-version-one records of the same size, so their
    // entry frames can be exchanged without changing the set's length. The
    // trailer is repaired to prove ordering itself is part of the canonical
    // contract rather than something the digest accidentally hides.
    let memberBytes = trainValidationEvidenceSetEntryHeaderBytes + trainValidationEvidenceBytes
    let firstStart = trainValidationEvidenceSetHeaderBytes
    let secondStart = firstStart + memberBytes
    var reordered = encoded
    let firstRecord = Array(encoded[firstStart..<secondStart])
    let secondRecord = Array(encoded[secondStart..<(secondStart + memberBytes)])
    reordered.replaceSubrange(firstStart..<secondStart, with: secondRecord)
    reordered.replaceSubrange(secondStart..<(secondStart + memberBytes), with: firstRecord)
    reordered = replaceEvidenceSetTrailer(reordered)
    XCTAssertThrowsError(try decodeTrainValidationEvidenceSet(reordered)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceSetError,
        .malformedEvidenceSet("canonical order"))
    }
  }

  func testEvidenceSetConstructionRejectsOperationPopulationShapeDamage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var unboundMirror = try coherentGateEvidence(operation: .mirrorRelease, salt: 1)
    unboundMirror.trainPopulation = nil
    XCTAssertThrowsError(try makeTrainValidationEvidenceSet(evidence: [unboundMirror])) {
      guard case .invalidEvidence(_) = $0 as? TrainValidationEvidenceSetError else {
        XCTFail("expected invalid evidence, got \($0)")
        return
      }
    }

    var singleTrain = try coherentGateEvidence(operation: .trainPackage, salt: 2)
    singleTrain.trainPopulation = TrainValidationTrainPopulation(
      count: 1, digest: setTestDigest(14, index: 2))
    XCTAssertThrowsError(try makeTrainValidationEvidenceSet(evidence: [singleTrain])) {
      guard case .invalidEvidence(_) = $0 as? TrainValidationEvidenceSetError else {
        XCTFail("expected invalid evidence, got \($0)")
        return
      }
    }

    let output = root.appendingPathComponent("invalid.tvv").path
    XCTAssertThrowsError(try emitTrainValidationEvidence(singleTrain, output: output)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceError,
        .malformedEvidence("train population format"))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testEvidenceSetRoundTripsMixedLegacyAndLineageBoundRecords() throws {
    let legacy = try setTestEvidence(operation: .trainPackage, index: 1)
    let current = try coherentGateEvidence(operation: .releaseLayout, salt: 2)
    let set = try makeTrainValidationEvidenceSet(evidence: [legacy, current])
    let encoded = encodeTrainValidationEvidenceSet(set)
    XCTAssertEqual(try decodeTrainValidationEvidenceSet(encoded), set)
    XCTAssertEqual(
      encoded.count,
      trainValidationEvidenceSetHeaderBytes
        + 2 * trainValidationEvidenceSetEntryHeaderBytes
        + trainValidationEvidenceBytes + trainValidationEvidenceV3Bytes
        + trainValidationEvidenceSetTrailerBytes)
  }

  func testMalformedEmbeddedEvidenceIsNamedAsSetMemberDamage() throws {
    let first = try setTestEvidence(operation: .trainPackage, index: 1)
    let second = try setTestEvidence(operation: .releaseLayout, index: 2)
    let set = try makeTrainValidationEvidenceSet(evidence: [first, second])
    var encoded = encodeTrainValidationEvidenceSet(set)

    // Damage the first embedded record's trailing TVV digest, then repair the
    // outer TVE1 trailer. The decoder must reject the member, not merely the
    // container checksum.
    let memberDigestOffset = trainValidationEvidenceSetHeaderBytes
      + trainValidationEvidenceSetEntryHeaderBytes + trainValidationEvidenceBytes - 1
    encoded[memberDigestOffset] ^= 1
    encoded = replaceEvidenceSetTrailer(encoded)
    XCTAssertThrowsError(try decodeTrainValidationEvidenceSet(encoded)) {
      guard case .invalidEvidence(_) = $0 as? TrainValidationEvidenceSetError else {
        XCTFail("expected invalid embedded evidence, got \($0)")
        return
      }
    }
  }

  func testOversizedEvidenceSetInputIsRefusedBeforeWholeFileUse() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let input = root.appendingPathComponent("oversized.tve").path
    try Data(repeating: 0, count: trainValidationEvidenceSetMaximumBytes + 1)
      .write(to: URL(fileURLWithPath: input))
    XCTAssertThrowsError(try verifyTrainValidationEvidenceSet(path: input)) {
      XCTAssertEqual($0 as? TrainValidationEvidenceSetError, .malformedEvidenceSet("size"))
    }
  }

  func testEvidenceSetOutputRefusesToOverwrite() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let output = root.appendingPathComponent(trainValidationEvidenceSetObjectName).path
    let set = try makeTrainValidationEvidenceSet(evidence: [setTestEvidence(index: 1)])
    try emitTrainValidationEvidenceSet(set, output: output)
    XCTAssertThrowsError(try emitTrainValidationEvidenceSet(set, output: output)) {
      XCTAssertEqual($0 as? TrainValidationEvidenceSetError, .outputConflict(output))
    }
  }

  func testMaximumPopulationEvidenceSetRoundTripsAndBenchmark() throws {
    var members: [TrainValidationEvidence] = []
    members.reserveCapacity(trainValidationEvidenceSetMaximumEntries)
    for index in 0..<trainValidationEvidenceSetMaximumEntries {
      members.append(try setTestEvidence(index: index + 1))
    }
    let started = ContinuousClock.now
    let set = try makeTrainValidationEvidenceSet(evidence: members)
    let encoded = encodeTrainValidationEvidenceSet(set)
    let decoded = try decodeTrainValidationEvidenceSet(encoded)
    let elapsed = ContinuousClock.now - started
    print(
      "validation evidence set benchmark: \(members.count) records, \(encoded.count) bytes "
        + "canonicalised, encoded and decoded in \(elapsed)")
    XCTAssertEqual(decoded.evidence.count, trainValidationEvidenceSetMaximumEntries)
    XCTAssertEqual(decoded, set)
    XCTAssertLessThanOrEqual(encoded.count, trainValidationEvidenceSetMaximumBytes)
  }

  func testValidationOperationTokensRoundTripEveryOperation() throws {
    for operation in allGateOperations {
      XCTAssertEqual(
        parseTrainValidationEvidenceOperation(
          token: trainValidationEvidenceOperationToken(operation)),
        operation)
    }
    XCTAssertNil(parseTrainValidationEvidenceOperation(token: "release layout"))
    XCTAssertNil(parseTrainValidationEvidenceOperation(token: ""))
  }

  func testEvidenceGateAcceptsExactlyTheRequiredSingleTrainPopulation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var members: [TrainValidationEvidence] = []
    for (index, operation) in allGateOperations.enumerated() {
      members.append(try coherentGateEvidence(operation: operation, salt: index + 1))
    }
    let set = try makeTrainValidationEvidenceSet(evidence: Array(members.reversed()))
    let report = try validateTrainValidationEvidenceGate(
      set: set, requiredOperations: Array(allGateOperations.reversed()))
    XCTAssertEqual(report.operations, allGateOperations)
    XCTAssertEqual(report.train, members[0].train)
    XCTAssertEqual(report.kernelArchitecture, .aarch64)
    XCTAssertEqual(report.systemRoot, members[0].systemRoot)
    XCTAssertEqual(report.policyDigest, members[0].policyDigest)
    XCTAssertEqual(report.trainPublicationLineageDigest, try XCTUnwrap(members[0].trainPublicationLineageDigest))
    XCTAssertEqual(report.recoveryBootSetLineageDigest, members[1].recoveryBootSetLineageDigest)

    let output = root.appendingPathComponent(trainValidationEvidenceSetObjectName).path
    try emitTrainValidationEvidenceSet(set, output: output)
    XCTAssertEqual(
      try validateTrainValidationEvidenceGate(path: output, requiredOperations: allGateOperations),
      report)
  }

  func testEvidenceGateRejectsMissingAndUnexpectedOperations() throws {
    let package = try coherentGateEvidence(operation: .trainPackage, salt: 1)
    let layout = try coherentGateEvidence(operation: .releaseLayout, salt: 2)
    let set = try makeTrainValidationEvidenceSet(evidence: [package, layout])

    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(set: set, requiredOperations: [.trainPackage])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .unexpectedOperation(.releaseLayout))
    }
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: try makeTrainValidationEvidenceSet(evidence: [layout]),
        requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .missingOperation(.trainPackage))
    }
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(set: set, requiredOperations: [])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .malformedRequirement("empty operation population"))
    }
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: set, requiredOperations: [.trainPackage, .releaseLayout, .trainPackage])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .malformedRequirement("duplicate train-package"))
    }
  }

  func testEvidenceGateRejectsConflictingOperationsAndFactDrift() throws {
    let first = try coherentGateEvidence(operation: .trainPackage, salt: 1)
    let conflicting = try coherentGateEvidence(operation: .trainPackage, salt: 2)
    let conflictSet = try makeTrainValidationEvidenceSet(evidence: [first, conflicting])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(set: conflictSet, requiredOperations: [.trainPackage])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .conflictingOperation(.trainPackage))
    }

    var drifted = try coherentGateEvidence(operation: .releaseLayout, salt: 3)
    drifted.securityVersion += 1
    let driftedSet = try makeTrainValidationEvidenceSet(evidence: [first, drifted])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: driftedSet, requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .inconsistentTrainFacts("security version"))
    }

    var policyDrifted = try coherentGateEvidence(operation: .releaseLayout, salt: 4)
    policyDrifted.policyDigest = setTestDigest(11, index: 4)
    let policySet = try makeTrainValidationEvidenceSet(evidence: [first, policyDrifted])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: policySet, requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .inconsistentPolicy)
    }
  }

  func testEvidenceGateRejectsLineageSubstitutionAndLegacyRecords() throws {
    let first = try coherentGateEvidence(operation: .trainPackage, salt: 1)
    var substitutedPublication = try coherentGateEvidence(operation: .releaseLayout, salt: 2)
    substitutedPublication.trainPublicationLineageDigest = setTestDigest(14, index: 2)
    let publicationSet = try makeTrainValidationEvidenceSet(evidence: [first, substitutedPublication])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: publicationSet, requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError, .inconsistentTrainPublicationLineage)
    }

    // Recovery lineage inconsistency needs two operations that both
    // authenticate a recovery pair: a train package carries no recovery
    // binding of its own, so a mismatch against it is absence rather than
    // substitution.
    let coherentRecovery = try coherentGateEvidence(operation: .releaseLayout, salt: 1)
    var substitutedRecovery = try coherentGateEvidence(operation: .macOSArchive, salt: 3)
    substitutedRecovery.recoveryBootSetLineageDigest = setTestDigest(15, index: 3)
    let recoverySet = try makeTrainValidationEvidenceSet(
      evidence: [coherentRecovery, substitutedRecovery])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: recoverySet, requiredOperations: [.releaseLayout, .macOSArchive])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError, .inconsistentRecoveryBootSetLineage)
    }

    // Byte-identical extracted publications can still come from different
    // canonical containers (notably TPK1 format versions 1 and 2). The gate
    // therefore compares the exact package object each package-consuming
    // operation validated rather than flattening them to publication lineage.
    var substitutedPackage = try coherentGateEvidence(operation: .releaseLayout, salt: 5)
    substitutedPackage.trainPackageObject = TrainValidationSubjectEvidence(
      bytes: 20_001, digest: setTestDigest(16, index: 2))
    let packageSet = try makeTrainValidationEvidenceSet(evidence: [first, substitutedPackage])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: packageSet, requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .inconsistentTrainPackageObject)
    }

    let legacy = try setTestEvidence(operation: .trainPackage, index: 1)
    let coherent = try coherentGateEvidence(operation: .releaseLayout, salt: 4)
    let legacySet = try makeTrainValidationEvidenceSet(evidence: [legacy, coherent])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: legacySet, requiredOperations: [.trainPackage, .releaseLayout])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError, .missingLineage(.trainPackage))
    }
  }

  func testEvidenceGateRejectsOneTrainPopulationSubstitution() throws {
    var local = try coherentGateEvidence(operation: .mirrorRelease, salt: 1)
    local.trainPopulation = TrainValidationTrainPopulation(
      count: 1, digest: setTestDigest(12, index: 1))
    var served = try coherentGateEvidence(operation: .servedMirrorSite, salt: 2)
    served.trainPopulation = TrainValidationTrainPopulation(
      count: 1, digest: setTestDigest(12, index: 2))
    let set = TrainValidationEvidenceSet(evidence: [local, served])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: set, requiredOperations: [.mirrorRelease, .servedMirrorSite])
    ) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .inconsistentTrainPopulation(.servedMirrorSite))
    }
  }

  func testEvidenceGateRejectsMultiTrainPopulationEvidence() throws {
    let first = try coherentGateEvidence(operation: .trainPackage, salt: 1)
    var mirror = try coherentGateEvidence(operation: .mirrorRelease, salt: 2)
    mirror.trainPopulation = TrainValidationTrainPopulation(
      count: 2, digest: setTestDigest(12, index: 2))
    let set = try makeTrainValidationEvidenceSet(evidence: [first, mirror])
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(
        set: set, requiredOperations: [.trainPackage, .mirrorRelease])
    ) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .multiTrainPopulation(.mirrorRelease))
    }
  }

  func testMirrorEvidenceGateBindsLocalAndServedValidationToOnePopulation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let population = TrainValidationTrainPopulation(count: 3, digest: setTestDigest(13, index: 1))
    var local = try coherentGateEvidence(operation: .mirrorRelease, salt: 1)
    local.trainPopulation = population
    var served = try coherentGateEvidence(operation: .servedMirrorSite, salt: 2)
    served.trainPopulation = population
    served.subject = local.subject
    let set = try makeTrainValidationEvidenceSet(evidence: [served, local])
    let report = try validateTrainMirrorValidationEvidenceGate(set: set)
    XCTAssertEqual(report.trainPopulation, population)
    XCTAssertEqual(report.firstTrain, local.train)
    XCTAssertEqual(report.policyDigest, local.policyDigest)
    XCTAssertEqual(report.trainPublicationLineageDigest, try XCTUnwrap(local.trainPublicationLineageDigest))
    XCTAssertEqual(report.documentTree, local.subject)

    let output = root.appendingPathComponent(trainValidationEvidenceSetObjectName).path
    try emitTrainValidationEvidenceSet(set, output: output)
    XCTAssertEqual(try validateTrainMirrorValidationEvidenceGate(path: output), report)
  }

  func testMirrorEvidenceGateRejectsPopulationSubstitutionAndMissingBinding() throws {
    let population = TrainValidationTrainPopulation(count: 3, digest: setTestDigest(13, index: 1))
    var local = try coherentGateEvidence(operation: .mirrorRelease, salt: 1)
    local.trainPopulation = population
    var substituted = try coherentGateEvidence(operation: .servedMirrorSite, salt: 2)
    substituted.trainPopulation = TrainValidationTrainPopulation(
      count: 3, digest: setTestDigest(13, index: 2))
    let substitutedSet = try makeTrainValidationEvidenceSet(evidence: [local, substituted])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: substitutedSet)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .inconsistentTrainPopulation(.servedMirrorSite))
    }

    var substitutedSubject = try coherentGateEvidence(operation: .servedMirrorSite, salt: 4)
    substitutedSubject.trainPopulation = population
    substitutedSubject.subject = TrainValidationSubjectEvidence(
      bytes: substitutedSubject.subject.bytes, digest: setTestDigest(16, index: 4))
    let subjectSet = TrainValidationEvidenceSet(evidence: [local, substitutedSubject])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: subjectSet)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError, .inconsistentMirrorSubjects)
    }

    var unbound = try coherentGateEvidence(operation: .mirrorRelease, salt: 3)
    unbound.trainPopulation = nil
    // Canonical TVE1 construction itself now rejects this shape before an
    // artifact exists; invoke the semantic gate with an in-memory set so the
    // defence in depth is still exercised directly.
    let unboundSet = TrainValidationEvidenceSet(evidence: [unbound, substituted])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: unboundSet)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .nonCanonicalEvidence(.mirrorRelease))
    }
  }

  func testMirrorEvidenceGateRejectsExactPopulationDamage() throws {
    let population = TrainValidationTrainPopulation(count: 2, digest: setTestDigest(13, index: 3))
    var local = try coherentGateEvidence(operation: .mirrorRelease, salt: 1)
    local.trainPopulation = population
    var served = try coherentGateEvidence(operation: .servedMirrorSite, salt: 2)
    served.trainPopulation = population
    let foreign = try coherentGateEvidence(operation: .trainPackage, salt: 3)

    let extraSet = try makeTrainValidationEvidenceSet(evidence: [local, served, foreign])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: extraSet)) {
      guard case .unexpectedOperation(_) = $0 as? TrainValidationEvidenceGateError else {
        XCTFail("expected an unexpected operation, got \($0)")
        return
      }
    }
    let missingSet = try makeTrainValidationEvidenceSet(evidence: [local])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: missingSet)) {
      XCTAssertEqual($0 as? TrainValidationEvidenceGateError, .missingOperation(.servedMirrorSite))
    }

    var conflicting = try coherentGateEvidence(operation: .servedMirrorSite, salt: 4)
    conflicting.trainPopulation = population
    let conflictSet = try makeTrainValidationEvidenceSet(evidence: [local, served, conflicting])
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: conflictSet)) {
      XCTAssertEqual(
        $0 as? TrainValidationEvidenceGateError,
        .conflictingOperation(.servedMirrorSite))
    }
  }

  func testMirrorEvidenceGateMaximumContainerPopulationBenchmark() throws {
    let population = TrainValidationTrainPopulation(count: 2, digest: setTestDigest(13, index: 4))
    var members: [TrainValidationEvidence] = []
    members.reserveCapacity(trainValidationEvidenceSetMaximumEntries)
    for index in 0..<trainValidationEvidenceSetMaximumEntries {
      let operation: TrainValidationEvidenceOperation = index.isMultiple(of: 2)
        ? .mirrorRelease : .servedMirrorSite
      var evidence = try coherentGateEvidence(operation: operation, salt: index + 1)
      evidence.trainPopulation = population
      members.append(evidence)
    }
    let set = try makeTrainValidationEvidenceSet(evidence: members)
    let started = ContinuousClock.now
    XCTAssertThrowsError(try validateTrainMirrorValidationEvidenceGate(set: set)) {
      guard case .conflictingOperation(_) = $0 as? TrainValidationEvidenceGateError else {
        XCTFail("expected a conflicting mirror operation at the container bound, got \($0)")
        return
      }
    }
    print(
      "mirror validation evidence gate benchmark: \(members.count) records scanned in "
        + "\(ContinuousClock.now - started) before exact-population refusal")
  }

  func testEvidenceGateMaximumContainerPopulationBenchmark() throws {
    var members: [TrainValidationEvidence] = []
    members.reserveCapacity(trainValidationEvidenceSetMaximumEntries)
    for index in 0..<trainValidationEvidenceSetMaximumEntries {
      let operation = allGateOperations[index % allGateOperations.count]
      members.append(try coherentGateEvidence(operation: operation, salt: index + 1))
    }
    let set = try makeTrainValidationEvidenceSet(evidence: members)
    let started = ContinuousClock.now
    XCTAssertThrowsError(
      try validateTrainValidationEvidenceGate(set: set, requiredOperations: allGateOperations)
    ) {
      guard case .conflictingOperation(_) = $0 as? TrainValidationEvidenceGateError else {
        XCTFail("expected a conflicting operation at the container population bound, got \($0)")
        return
      }
    }
    print(
      "validation evidence gate benchmark: \(members.count) records scanned in "
        + "\(ContinuousClock.now - started) before exact-population refusal")
  }
}
