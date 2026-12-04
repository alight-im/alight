import BootChainEvidence
import Testing

/// Behavioral tests of signed-W0 artifact boundary consistency.
@Suite struct W0ConsistencyTests {
  private let key = BoundaryLedger.Key(architecture: .aarch64, configuration: "signed-w0")
  private let unbuildable = KernelEntryOutcome.kernelImageUnbuildable.chainResult
  private let entered = KernelEntryOutcome.selfTestPassed.chainResult

  private func ledger(_ result: ChainResult, configuration: String = "signed-w0") -> BoundaryLedger {
    var ledger = BoundaryLedger()
    ledger.record(
      result,
      for: BoundaryLedger.Key(architecture: key.architecture, configuration: configuration))
    return ledger
  }

  @Test func anUnbuildableImageMustRemainTheRecordedBoundary() throws {
    #expect(try ledger(unbuildable).w0Consistency(for: key, imageBuildable: false) == .agrees)
    #expect(
      try ledger(entered).w0Consistency(for: key, imageBuildable: false)
        == .imageRegressed(from: entered))
  }

  @Test func anImageThatAssemblesMakesOnlyTheUnbuildableBoundaryStale() throws {
    #expect(
      try ledger(unbuildable).w0Consistency(for: key, imageBuildable: true)
        == .imageBoundaryStale(from: unbuildable))
    // A later boundary already implies the artifact assembled; it does not
    // become stale merely because this bootless check cannot say how far the
    // machine now boots.
    #expect(try ledger(entered).w0Consistency(for: key, imageBuildable: true) == .agrees)
  }

  @Test func onlyTheSignedW0BootIsThisArtifactEvidence() throws {
    let otherKey = BoundaryLedger.Key(architecture: .aarch64, configuration: "staged-kernel")
    #expect(throws: W0ConsistencyError.notASignedW0Configuration) {
      try ledger(unbuildable, configuration: "staged-kernel").w0Consistency(
        for: otherKey, imageBuildable: false)
    }
    let missing = BoundaryLedger.Key(architecture: .rv64, configuration: "signed-w0")
    #expect(try ledger(unbuildable).w0Consistency(for: missing, imageBuildable: true) == .unrecorded)
  }
}
