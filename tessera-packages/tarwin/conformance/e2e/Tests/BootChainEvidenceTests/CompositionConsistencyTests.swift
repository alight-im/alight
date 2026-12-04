import BootChainEvidence
import Testing

/// Behavioral tests of bootless composed-kernel boundary consistency.
@Suite struct CompositionConsistencyTests {
  private let key = BoundaryLedger.Key(architecture: .aarch64, configuration: "staged-kernel")
  private let unbuildable = BuildOutcome.kernelUnbuildable.refusal!
  private let booted = ChainResult(
    reached: .kernelBootstrap, boundary: .kernelCore,
    reasons: [.chainEnds, .kernelCompositionPartial])

  private func ledger(_ result: ChainResult, configuration: String? = nil) -> BoundaryLedger {
    var ledger = BoundaryLedger()
    ledger.record(
      result,
      for: BoundaryLedger.Key(
        architecture: key.architecture, configuration: configuration ?? key.configuration))
    return ledger
  }

  @Test func anUnbuildableCompositionMustStillBeTheRecordedBoundary() throws {
    #expect(try ledger(unbuildable).compositionConsistency(for: key, build: .kernelUnbuildable) == .agrees)
    #expect(
      try ledger(booted).compositionConsistency(for: key, build: .kernelUnbuildable)
        == .compositionRegressed(from: booted))
  }

  @Test func aCompositionThatBuildsMakesAnUnbuildableBoundaryStale() throws {
    for build in [BuildOutcome.partialKernel, .complete] {
      #expect(
        try ledger(unbuildable).compositionConsistency(for: key, build: build)
          == .compositionBoundaryStale(from: unbuildable, build: build))
    }
  }

  @Test func thePartialMarkerFollowsTheCompositionOutcome() throws {
    #expect(try ledger(booted).compositionConsistency(for: key, build: .partialKernel) == .agrees)
    #expect(
      try ledger(booted).compositionConsistency(for: key, build: .complete)
        == .partialMarkerStale(from: booted))
    let withoutMarker = ChainResult(
      reached: booted.reached, boundary: booted.boundary, reasons: [.chainEnds])
    #expect(
      try ledger(withoutMarker).compositionConsistency(for: key, build: .partialKernel)
        == .partialMarkerMissing(from: withoutMarker))
  }

  @Test func everyKernelProbeIsDirectCompositionEvidence() throws {
    for configuration in [
      "preempt-probe", "panic-probe", "observe-probe", "guard-probe", "shootdown-probe",
      "lockup-probe",
    ] {
      let probeKey = BoundaryLedger.Key(architecture: .aarch64, configuration: configuration)
      #expect(
        try ledger(unbuildable, configuration: configuration).compositionConsistency(
          for: probeKey, build: .kernelUnbuildable) == .agrees)
    }
  }

  @Test func chainsThroughTarbootAreNotDirectCompositionEvidence() throws {
    var chainLedger = BoundaryLedger()
    let chainKey = BoundaryLedger.Key(architecture: .aarch64, configuration: "soc-chain")
    chainLedger.record(unbuildable, for: chainKey)
    #expect(throws: CompositionConsistencyError.notADirectKernelConfiguration) {
      try chainLedger.compositionConsistency(for: chainKey, build: .kernelUnbuildable)
    }
    #expect(try ledger(unbuildable).compositionConsistency(for: key, build: .complete) != .unrecorded)
    let missing = BoundaryLedger.Key(architecture: .rv64, configuration: "staged-kernel")
    #expect(try ledger(unbuildable).compositionConsistency(for: missing, build: .complete) == .unrecorded)
  }
}
