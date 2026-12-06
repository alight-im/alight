import TarwinTime
import XCTest

private func spinHypervisor(kick: Bool = true, yield: Bool = true) -> ParavirtualHypervisor {
  ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: kick, yield: yield,
    featureBase: ParavirtualGuestABI.x64CompatibleBase)
}

private func ownerEvidence(
  cpu: UInt64, preemption: ParavirtualStealPreemption
) -> ParavirtualStealEvidence {
  ParavirtualStealEvidence(
    cpu: cpu, sample: ParavirtualStealSample(stolen: 1_000, preempted: preemption == .preempted),
    preemption: preemption)
}

private func owner(
  _ cpu: UInt64, preemption: ParavirtualStealPreemption? = nil, file: StaticString = #filePath,
  line: UInt = #line
) -> ParavirtualSpinOwner? {
  let evidence = preemption.map { ownerEvidence(cpu: cpu, preemption: $0) }
  let owner = ParavirtualSpinOwner(cpu: cpu, stealEvidence: evidence)
  XCTAssertNotNil(owner, "valid same-CPU owner evidence must bind", file: file, line: line)
  return owner
}

final class ParavirtualSpinPolicyTests: XCTestCase {
  func testBareMetalAndUndetectedHostsUseOnlyTheArchitecturalFallback() {
    // Even an exhausted budget and preempted-owner evidence cannot manufacture
    // a paravirtual action without detection evidence.
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 1_000_000, budget: 1, holder: owner(2, preemption: .preempted),
        cpuCount: 4, hypervisor: nil),
      .spin)
  }

  func testOnlyPositivePreemptionEvidenceYieldsImmediately() {
    let host = spinHypervisor()
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: owner(3, preemption: .preempted),
        cpuCount: 8, hypervisor: host),
      .yield(cpu: 3))

    // Running and unknown are different evidence, but neither is positive
    // preemption. In particular Arm's format cannot prove preemption and must
    // never be flattened into a false or true Boolean.
    for meaning in [ParavirtualStealPreemption.running, .unknown] {
      XCTAssertEqual(
        ParavirtualSpinPolicy.step(
          spins: 0, budget: 1_000, holder: owner(3, preemption: meaning),
          cpuCount: 8, hypervisor: host),
        .spin)
    }

    // Without positive yield evidence the same preemption evidence falls
    // through to the ordinary spin/halt policy rather than invoking anyway.
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: owner(3, preemption: .preempted),
        cpuCount: 8, hypervisor: spinHypervisor(yield: false)),
      .spin)
  }

  func testAKnownOwnerWithNoFreshSampleDoesNotReuseOrInventPreemption() {
    // A torn host record is no-evidence at this decision boundary. It does
    // not yield, but the owner identity still participates in machine-shape
    // validation rather than becoming an unknown owner.
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: owner(3),
        cpuCount: 8, hypervisor: spinHypervisor()),
      .spin)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: owner(8),
        cpuCount: 8, hypervisor: spinHypervisor()),
      .invalidCPU)
  }

  func testCrossCPUStealEvidenceCannotBecomeOwnerEvidence() {
    let evidence = ownerEvidence(cpu: 4, preemption: .preempted)
    XCTAssertNil(ParavirtualSpinOwner(cpu: 5, stealEvidence: evidence))
    XCTAssertEqual(
      ParavirtualSpinOwner(cpu: 4, stealEvidence: evidence),
      ParavirtualSpinOwner(cpu: 4, stealEvidence: evidence))
  }

  func testAnExhaustedBudgetHaltsOnlyWhenTheKickWakeExists() {
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 32, budget: 32, holder: nil,
        cpuCount: 8, hypervisor: spinHypervisor()),
      .halt)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 32, budget: 32, holder: nil,
        cpuCount: 8, hypervisor: spinHypervisor(kick: false)),
      .spin)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 31, budget: 32, holder: nil,
        cpuCount: 8, hypervisor: spinHypervisor()),
      .spin)
  }

  func testShapeCorruptionDominatesEveryFeatureAndNeverEncodesAYield() {
    let host = spinHypervisor()
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 100, budget: 1, holder: owner(8, preemption: .preempted),
        cpuCount: 8, hypervisor: host),
      .invalidCPU)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 100, budget: 1, holder: owner(0, preemption: .preempted),
        cpuCount: 0, hypervisor: host),
      .invalidCPU)

    let step = ParavirtualSpinPolicy.step(
      spins: 100, budget: 1, holder: owner(8, preemption: .preempted),
      cpuCount: 8, hypervisor: host)
    XCTAssertEqual(
      ParavirtualSpinPolicy.yieldEncoding(
        step, architecture: .x64, cpuCount: 8, hypervisor: host),
      .unavailable)
  }

  func testAValidYieldStepEncodesThroughTheHostContract() {
    let host = spinHypervisor()
    let step = ParavirtualSpinPolicy.step(
      spins: 0, budget: 100, holder: owner(5, preemption: .preempted),
      cpuCount: 8, hypervisor: host)
    XCTAssertEqual(
      ParavirtualSpinPolicy.yieldEncoding(
        step, architecture: .x64, cpuCount: 8, hypervisor: host),
      .available(.x64(rax: ParavirtualGuestABI.x64Yield, rbx: 5, rcx: 0)))
    XCTAssertEqual(
      ParavirtualSpinPolicy.yieldEncoding(
        .halt, architecture: .arm, cpuCount: 8, hypervisor: host),
      .unavailable)
  }

  /// The policy is a constant-time decision: it must not scan virtual CPUs,
  /// steal-time history or waiters as the machine reaches the physical limit.
  /// Running it for every CPU at that limit makes accidental linear behavior
  /// visible in the benchmark baseline.
  func testSpinPolicyBenchmarkAtPhysicalLimit() {
    let host = spinHypervisor()
    var rejectedValidCPU = false
    measure {
      for round in UInt32(0)..<128 {
        for cpu in UInt64(0)..<4_096 {
          let evidence = ownerEvidence(
            cpu: cpu, preemption: cpu & 1 == 0 ? .preempted : .running)
          let holder = ParavirtualSpinOwner(cpu: cpu, stealEvidence: evidence)
          if case .invalidCPU = ParavirtualSpinPolicy.step(
            spins: round, budget: 64, holder: holder,
            cpuCount: 4_096, hypervisor: host)
          {
            rejectedValidCPU = true
          }
        }
      }
    }
    XCTAssertFalse(rejectedValidCPU)
  }
}
