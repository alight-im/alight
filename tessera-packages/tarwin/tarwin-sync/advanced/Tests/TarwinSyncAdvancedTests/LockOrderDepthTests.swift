import XCTest

@testable import TarwinSync
@testable import TarwinSyncAdvanced

private final class ValidatorRig {
  let edges: UnsafeMutableBufferPointer<LockOrderEdge>
  let search: UnsafeMutableBufferPointer<UInt16>
  let depths: UnsafeMutableBufferPointer<UInt16>
  let stacks: UnsafeMutableBufferPointer<UInt16>
  let validator: LockOrderValidator

  init(classes: Int, contexts: Int = 8, depth: Int = 8) {
    edges = .allocate(capacity: classes * classes)
    for i in edges.indices { (edges.baseAddress! + i).initialize(to: LockOrderEdge()) }
    search = .allocate(capacity: 2 * classes)
    search.initialize(repeating: 0)
    depths = .allocate(capacity: contexts)
    depths.initialize(repeating: 0)
    stacks = .allocate(capacity: contexts * depth)
    stacks.initialize(repeating: 0)
    validator = LockOrderValidator(
      edges: edges, search: search, depths: depths, stacks: stacks,
      classCount: classes, contextCount: contexts, depthLimit: depth)!
  }

  deinit {
    edges.deinitialize()
    edges.deallocate()
    search.deallocate()
    depths.deallocate()
    stacks.deallocate()
  }

  func record(context: Int, outer: Int, nested: Int) {
    XCTAssertEqual(validator.enter(context: context, class: outer), .entered)
    XCTAssertEqual(validator.enter(context: context, class: nested), .entered)
    XCTAssertTrue(validator.exit(context: context, class: nested))
    XCTAssertTrue(validator.exit(context: context, class: outer))
  }
}

private func word16(_ count: Int) -> UnsafeMutableBufferPointer<UInt16> {
  let buffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: count)
  buffer.initialize(repeating: 0)
  return buffer
}

private func word32(_ count: Int) -> UnsafeMutableBufferPointer<UInt32> {
  let buffer = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count)
  buffer.initialize(repeating: 0)
  return buffer
}

final class LockOrderDepthTests: XCTestCase {
  private func chainRig() -> ValidatorRig {
    let rig = ValidatorRig(classes: 6)
    rig.record(context: 0, outer: 1, nested: 2)
    rig.record(context: 1, outer: 2, nested: 3)
    rig.record(context: 2, outer: 3, nested: 4)
    return rig
  }

  func testWitnessReconstructsRefusedEdgeThenRecordedPath() {
    let rig = chainRig()
    XCTAssertEqual(rig.validator.enter(context: 4, class: 4), .entered)
    XCTAssertEqual(rig.validator.enter(context: 4, class: 1), .cycle(held: 4, acquiring: 1))

    let scratch = word16(18)
    let path = word16(7)
    defer { scratch.deallocate(); path.deallocate() }
    let result = LockOrderDepth.witnessCycle(
      validator: rig.validator, held: 4, acquiring: 1, scratch: scratch, path: path)
    XCTAssertEqual(result, .witness(nodes: 5))
    XCTAssertEqual(Array(path.prefix(5)), [4, 1, 2, 3, 4])
  }

  /// Successful try acquisition records real nesting edges, so diagnostic
  /// witness reconstruction can walk through them exactly as through edges
  /// recorded by waiting acquisitions.
  func testWitnessWalksAnEdgeRecordedBySuccessfulTryHolds() {
    let rig = ValidatorRig(classes: 4)
    XCTAssertEqual(rig.validator.hold(context: 0, class: 1), .entered)
    XCTAssertEqual(rig.validator.hold(context: 0, class: 2), .entered)
    XCTAssertTrue(rig.validator.leave(context: 0, class: 2))
    XCTAssertTrue(rig.validator.leave(context: 0, class: 1))
    rig.record(context: 1, outer: 2, nested: 3)
    XCTAssertEqual(rig.validator.enter(context: 2, class: 3), .entered)
    XCTAssertEqual(rig.validator.enter(context: 2, class: 1), .cycle(held: 3, acquiring: 1))

    let scratch = word16(12)
    let path = word16(5)
    defer { scratch.deallocate(); path.deallocate() }
    XCTAssertEqual(
      LockOrderDepth.witnessCycle(
        validator: rig.validator, held: 3, acquiring: 1, scratch: scratch, path: path),
      .witness(nodes: 4))
    XCTAssertEqual(Array(path.prefix(4)), [3, 1, 2, 3])
  }

  func testWitnessForSelfCycleIsTwoEntries() {
    let rig = ValidatorRig(classes: 3)
    XCTAssertEqual(rig.validator.enter(context: 0, class: 2), .entered)
    XCTAssertEqual(rig.validator.enter(context: 0, class: 2), .cycle(held: 2, acquiring: 2))
    let scratch = word16(9)
    let path = word16(4)
    defer { scratch.deallocate(); path.deallocate() }
    XCTAssertEqual(
      LockOrderDepth.witnessCycle(
        validator: rig.validator, held: 2, acquiring: 2, scratch: scratch, path: path),
      .witness(nodes: 2))
    XCTAssertEqual(Array(path.prefix(2)), [2, 2])
  }

  func testWitnessReportsNoRecordedPathForAPairThatIsNotARefusal() {
    let rig = chainRig()
    let scratch = word16(18)
    let path = word16(7)
    defer { scratch.deallocate(); path.deallocate() }
    // Taking 2 inside 1 is the recorded forward direction, not a cycle. There
    // is no recorded path from 2 back to 1 for a reverse-refusal witness.
    XCTAssertEqual(
      LockOrderDepth.witnessCycle(
        validator: rig.validator, held: 1, acquiring: 2, scratch: scratch, path: path),
      .noRecordedPath)
  }

  func testWitnessRejectsBadRangesAndInsufficientStorage() {
    let rig = chainRig()
    let scratch = word16(18)
    let shortScratch = word16(1)
    let path = word16(7)
    defer { scratch.deallocate(); shortScratch.deallocate(); path.deallocate() }
    XCTAssertEqual(
      LockOrderDepth.witnessCycle(
        validator: rig.validator, held: 99, acquiring: 1, scratch: scratch, path: path),
      .invalid)
    XCTAssertEqual(
      LockOrderDepth.witnessCycle(
        validator: rig.validator, held: 4, acquiring: 1, scratch: shortScratch, path: path),
      .insufficientStorage)
  }

  func testDepthAnalysisFindsLongestChainAndCopiesIt() {
    let rig = chainRig()
    let scratch = word32(24)
    let path = word16(6)
    defer { scratch.deallocate(); path.deallocate() }
    let result = LockOrderDepth.analyze(validator: rig.validator, scratch: scratch, path: path)
    guard case .acyclic(let report) = result else { return XCTFail("graph was not analyzed") }
    XCTAssertEqual(report.classCount, 6)
    XCTAssertEqual(report.edgeCount, 3)
    XCTAssertEqual(report.chainNodes, 4)
    XCTAssertEqual(report.chainPathNodes, 4)
    XCTAssertEqual(Array(path.prefix(4)), [1, 2, 3, 4])
  }

  func testDepthAnalysisOfEmptyGraphIsOneNotZero() {
    let rig = ValidatorRig(classes: 4)
    let scratch = word32(16)
    defer { scratch.deallocate() }
    guard case .acyclic(let report) = LockOrderDepth.analyze(
      validator: rig.validator, scratch: scratch, path: nil)
    else { return XCTFail("empty graph was not analyzed") }
    XCTAssertEqual(report.edgeCount, 0)
    XCTAssertEqual(report.chainNodes, 1)
    XCTAssertEqual(report.chainPathNodes, 0)
  }

  func testDepthAnalysisRejectsInsufficientStorage() {
    let rig = chainRig()
    let short = word32(2)
    let scratch = word32(24)
    let shortPath = word16(2)
    defer { short.deallocate(); scratch.deallocate(); shortPath.deallocate() }
    XCTAssertEqual(
      LockOrderDepth.analyze(validator: rig.validator, scratch: short, path: nil),
      .insufficientStorage)
    XCTAssertEqual(
      LockOrderDepth.analyze(validator: rig.validator, scratch: scratch, path: shortPath),
      .insufficientStorage)
  }

  func testLiveDepthAuditReportsHeldDistributionAndCopiesDepths() {
    let rig = ValidatorRig(classes: 4, contexts: 4, depth: 3)
    XCTAssertEqual(rig.validator.enter(context: 0, class: 1), .entered)
    XCTAssertEqual(rig.validator.enter(context: 1, class: 1), .entered)
    XCTAssertEqual(rig.validator.enter(context: 1, class: 2), .entered)
    XCTAssertEqual(rig.validator.enter(context: 2, class: 1), .entered)
    XCTAssertEqual(rig.validator.enter(context: 2, class: 2), .entered)
    XCTAssertEqual(rig.validator.enter(context: 2, class: 3), .entered)

    let depths = word16(4)
    defer { depths.deallocate() }
    guard case .report(let report) = LockOrderDepth.auditHeldDepths(
      validator: rig.validator, depths: depths)
    else { return XCTFail("live depth audit failed") }
    XCTAssertEqual(report.contextCount, 4)
    XCTAssertEqual(report.depthLimit, 3)
    XCTAssertEqual(report.maxDepth, 3)
    XCTAssertEqual(report.deepestContext, 2)
    XCTAssertEqual(report.contextsAtLimit, 1)
    XCTAssertEqual(report.totalHeld, 6)
    XCTAssertEqual(Array(depths.prefix(4)), [1, 2, 3, 0])
  }

  func testLiveDepthAuditOfEmptyValidatorAndStorageValidation() {
    let rig = ValidatorRig(classes: 3, contexts: 3, depth: 2)
    guard case .report(let empty) = LockOrderDepth.auditHeldDepths(
      validator: rig.validator, depths: nil)
    else { return XCTFail("empty audit failed") }
    XCTAssertEqual(empty.maxDepth, 0)
    XCTAssertEqual(empty.deepestContext, -1)
    XCTAssertEqual(empty.contextsAtLimit, 0)
    XCTAssertEqual(empty.totalHeld, 0)

    let short = word16(1)
    defer { short.deallocate() }
    XCTAssertEqual(
      LockOrderDepth.auditHeldDepths(validator: rig.validator, depths: short),
      .insufficientStorage)
  }

  /// Depth analysis is iterative matrix work, quadratic in classes rather
  /// than exponential in nesting depth. This benchmark covers the chain form
  /// that is worst for both topological ordering and path reconstruction.
  func testDepthAnalysisBenchmarkOnLongChain() {
    let classes = 512
    let rig = ValidatorRig(classes: classes, contexts: classes, depth: 2)
    for i in 1..<(classes - 1) {
      rig.record(context: i, outer: i, nested: i + 1)
    }
    let scratch = word32(4 * classes)
    let path = word16(classes)
    defer { scratch.deallocate(); path.deallocate() }
    measure {
      guard case .acyclic(let report) = LockOrderDepth.analyze(
        validator: rig.validator, scratch: scratch, path: path)
      else { return XCTFail("analysis failed") }
      XCTAssertEqual(report.chainNodes, classes - 1)
    }
  }

  /// A stopped-image depth audit is linear in validator contexts and writes
  /// only the caller-requested depth words; it does not scan the class matrix.
  func testLiveDepthAuditBenchmark() {
    let contexts = 8192
    let rig = ValidatorRig(classes: 2, contexts: contexts, depth: 2)
    for context in 0..<contexts {
      XCTAssertEqual(rig.validator.enter(context: context, class: 1), .entered)
    }
    let depths = word16(contexts)
    defer { depths.deallocate() }
    measure {
      guard case .report(let report) = LockOrderDepth.auditHeldDepths(
        validator: rig.validator, depths: depths)
      else { return XCTFail("audit failed") }
      XCTAssertEqual(report.totalHeld, UInt64(contexts))
    }
  }
}
