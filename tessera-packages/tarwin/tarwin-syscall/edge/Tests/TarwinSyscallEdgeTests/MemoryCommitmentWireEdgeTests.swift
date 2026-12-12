import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryCommitmentWireEdgeTests: XCTestCase {
  private let page: UInt64 = 4096

  private func cover(
    writeRight: Bool = true,
    forbidsCommit: Bool = false,
    objectAlive: Bool = true,
    width: UInt64
  ) -> MemoryCommitCoverEvidence {
    .covered(
      writeRight: writeRight, forbidsCommit: forbidsCommit, objectAlive: objectAlive,
      bytesToNextEdge: width)
  }

  // MARK: Range geometry

  func testCommitRangeWireAdmitsWholeNonzeroPages() {
    for lengthScale: UInt64 in [1, 2, 511, 1024] {
      switch assessMemoryCommitRangeWire(
        base: page * 4, length: page * lengthScale, machinePageSize: page)
      {
      case .valid(let end):
        XCTAssertEqual(end, page * 4 + page * lengthScale)
      case .refused(let issue):
        XCTFail("valid range refused: \(issue)")
      }
    }
  }

  func testCommitRangeWireRejectsImpossibleGeometryBeforeAnyLookup() {
    let cases: [(UInt64, UInt64, MemoryAddressRangeWireIssue)] = [
      (page, 0, .zeroLength),
      (page + 1, page, .baseNotWholePages),
      (page, page + 8, .lengthNotWholePages),
      (UInt64.max - page + 1, page * 2, .extentWraps),
    ]
    for (base, length, expected) in cases {
      switch assessMemoryCommitRangeWire(base: base, length: length, machinePageSize: page) {
      case .valid:
        XCTFail("malformed geometry admitted at base \(base) length \(length)")
      case .refused(let issue):
        XCTAssertEqual(issue, expected)
      }
    }
    // The machine page shape itself is validated first: a non-power-of-two
    // or sub-minimum page size is refused before length is even read.
    for badPage: UInt64 in [0, 2048, 4095, 4097, 6144] {
      switch assessMemoryCommitRangeWire(base: 0, length: 0, machinePageSize: badPage) {
      case .valid:
        XCTFail("invalid machine page size \(badPage) admitted")
      case .refused(let issue):
        XCTAssertEqual(issue, .invalidMachinePageSize(badPage))
      }
    }
    // An end exactly at the top of the address space does not wrap: the
    // lattice admits it, while one byte further is the wrap edge above.
    let topBase = UInt64.max - page + 1 - page
    switch assessMemoryCommitRangeWire(base: topBase, length: page, machinePageSize: page) {
    case .valid(let end):
      XCTAssertEqual(end, topBase + page)
    case .refused(let issue):
      XCTFail("range ending exactly at the top refused: \(issue)")
    }
  }

  // MARK: Whole-range prevalidation

  func testCommitPrevalidationAdmitsExactlyTiledCover() {
    let evidence = [
      cover(width: page * 2),
      cover(width: page * 3),
    ]
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page * 5, evidence: evidence),
      .admissible)
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: false, rangeLength: page * 5, evidence: evidence),
      .admissible)
  }

  func testPrevalidationHoleAnywhereEndsTheWalkAsNotFound() {
    // A hole in the first stretch.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page * 4, evidence: [.hole]),
      .holeFound)
    // A hole after valid stretches: coverage short of the range end is a hole.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(
        commit: true, rangeLength: page * 4, evidence: [cover(width: page * 2)]),
      .holeFound)
    // A hole in the middle of the tiling.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(
        commit: false, rangeLength: page * 4,
        evidence: [cover(width: page), .hole, cover(width: page * 2)]),
      .holeFound)
    XCTAssertEqual(MemoryCommitPrevalidationOutcome.holeFound.errorCode, .notFound)
  }

  func testDecommitRefusesUnwritableStretchBeforeBackingState() {
    let evidence = [cover(writeRight: false, width: page * 2)]
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: false, rangeLength: page * 2, evidence: evidence),
      .writeRightAbsent)
    XCTAssertEqual(
      MemoryCommitPrevalidationOutcome.writeRightAbsent.errorCode, .accessDenied)
    // The same stretch admits a commit: write authority is decommit's edge.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page * 2, evidence: evidence),
      .admissible)
  }

  func testCommitRefusesNoCommitBacking() {
    let evidence = [cover(forbidsCommit: true, width: page)]
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page, evidence: evidence),
      .commitForbidden)
    XCTAssertEqual(
      MemoryCommitPrevalidationOutcome.commitForbidden.errorCode, .badState)
    // Decommit of the same object shape is not forbidden.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: false, rangeLength: page, evidence: evidence),
      .admissible)
  }

  func testPrevalidationPreservesPerStretchDiscoveryOrder() {
    // Commit: the forbid bit is examined before object resolution, so a
    // no-commit dead object reports the forbid edge.
    let deadForbidden = [cover(forbidsCommit: true, objectAlive: false, width: page)]
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page, evidence: deadForbidden),
      .commitForbidden)
    // Decommit: write authority precedes object resolution.
    let deadUnwritable = [cover(writeRight: false, objectAlive: false, width: page)]
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: false, rangeLength: page, evidence: deadUnwritable),
      .writeRightAbsent)
    // Each alone surfaces its own edge.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(
        commit: true, rangeLength: page, evidence: [cover(objectAlive: false, width: page)]),
      .objectLost)
    XCTAssertEqual(MemoryCommitPrevalidationOutcome.objectLost.errorCode, .internal)
  }

  func testPrevalidationRejectsEvidenceThatCannotTileTheRange() {
    // Zero-width stretches are not evidence a conforming address space produces.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(
        commit: true, rangeLength: page, evidence: [cover(width: 0), cover(width: page)]),
      .malformedEvidence)
    // A stretch reaching past the validated extent is refused rather than
    // admitted as cover beyond the range.
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(
        commit: true, rangeLength: page, evidence: [cover(width: page * 2)]),
      .malformedEvidence)
  }

  func testPrevalidationRefusalAnywherePrecedesEveryBackingEdge() {
    // The whole-range boundary: even a refusal discovered in the final
    // stretch means no backing operation was lawful anywhere in the range.
    // The walk itself carries no mutation edge, so reaching any refusal is
    // the proof; this test pins the discovery order across a long tiling.
    var evidence: [MemoryCommitCoverEvidence] = []
    for _ in 0..<64 { evidence.append(cover(width: page)) }
    evidence.append(.hole)
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page * 65, evidence: evidence),
      .holeFound)
    // And the admissible form of the same long tiling is exact.
    var full: [MemoryCommitCoverEvidence] = []
    for _ in 0..<65 { full.append(cover(width: page)) }
    XCTAssertEqual(
      assessMemoryCommitPrevalidation(commit: true, rangeLength: page * 65, evidence: full),
      .admissible)
  }

  // MARK: Backing walk ordering

  func testDecommitBackingWalkRequiresRevocationBeforeRelease() {
    // Revocation never proved: no backing release is lawful, and the call
    // ends OutOfMemory rather than Unsupported regardless of backing health.
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: false, revocationProved: false, backingFailure: false),
      .revocationIncomplete)
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: false, revocationProved: false, backingFailure: true),
      .revocationIncomplete)
    XCTAssertEqual(MemoryBackingWalkOutcome.revocationIncomplete.errorCode, .outOfMemory)
    // With revocation proved, backing health decides.
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: false, revocationProved: true, backingFailure: false),
      .completed)
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: false, revocationProved: true, backingFailure: true),
      .decommitBackingFailed)
    XCTAssertEqual(MemoryBackingWalkOutcome.decommitBackingFailed.errorCode, .unsupported)
  }

  func testCommitBackingWalkHasNoRevocationEdge() {
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: true, revocationProved: false, backingFailure: false),
      .completed)
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: true, revocationProved: true, backingFailure: false),
      .completed)
    XCTAssertEqual(
      assessMemoryBackingWalk(commit: true, revocationProved: false, backingFailure: true),
      .commitBackingFailed)
    XCTAssertEqual(MemoryBackingWalkOutcome.commitBackingFailed.errorCode, .outOfMemory)
    XCTAssertNil(MemoryBackingWalkOutcome.completed.errorCode)
  }

  // MARK: Lock pair result vocabulary

  func testMemoryLockResultIsAStrictBoolean() {
    XCTAssertEqual(assessMemoryLockResultWire(firstWord: 0), .discarded)
    XCTAssertEqual(assessMemoryLockResultWire(firstWord: 1), .survived)
    for word: UInt64 in [2, 3, 0xffff_ffff, UInt64.max] {
      XCTAssertEqual(
        assessMemoryLockResultWire(firstWord: word), .invalidVocabulary(firstWord: word))
    }
  }

  func testMemoryUnlockOutcomeErrorVocabulary() {
    XCTAssertNil(MemoryUnlockOutcome.published.errorCode)
    XCTAssertEqual(MemoryUnlockOutcome.notDiscardable.errorCode, .badState)
    XCTAssertEqual(MemoryUnlockOutcome.markingFailed.errorCode, .internal)
  }

  func testLockSurvivalCoherenceRequiresAVolatileInterval() {
    // Pinned since creation or since the previous lock: survival is trivial.
    XCTAssertEqual(
      assessMemoryLockSurvivalCoherence(
        unlockedSincePin: false, discardedDuringVolatileInterval: false),
      .survived)
    XCTAssertEqual(
      assessMemoryLockSurvivalCoherence(
        unlockedSincePin: false, discardedDuringVolatileInterval: true),
      .survived)
    // Across a volatile interval the pressure evidence decides.
    XCTAssertEqual(
      assessMemoryLockSurvivalCoherence(
        unlockedSincePin: true, discardedDuringVolatileInterval: false),
      .survived)
    XCTAssertEqual(
      assessMemoryLockSurvivalCoherence(
        unlockedSincePin: true, discardedDuringVolatileInterval: true),
      .discarded)
  }
}
