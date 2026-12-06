import TarwinTime
import XCTest

private func spinHypervisor(kick: Bool = true, yield: Bool = true) -> ParavirtualHypervisor {
  ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: kick, yield: yield,
    featureBase: ParavirtualGuestABI.x64CompatibleBase)
}

final class ParavirtualSpinPolicyTests: XCTestCase {
  func testBareMetalAndUndetectedHostsUseOnlyTheArchitecturalFallback() {
    // Even an exhausted budget and preempted-owner evidence cannot manufacture
    // a paravirtual action without detection evidence.
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 1_000_000, budget: 1, holder: 2, holderPreempted: true,
        cpuCount: 4, hypervisor: nil),
      .spin)
  }

  func testAPreemptedHolderYieldsImmediatelyRatherThanBeingSpunAgainst() {
    let host = spinHypervisor()
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: 3, holderPreempted: true,
        cpuCount: 8, hypervisor: host),
      .yield(cpu: 3))

    // Without positive yield evidence the same preemption evidence falls
    // through to the ordinary spin/halt policy rather than invoking anyway.
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 0, budget: 1_000, holder: 3, holderPreempted: true,
        cpuCount: 8, hypervisor: spinHypervisor(yield: false)),
      .spin)
  }

  func testAnExhaustedBudgetHaltsOnlyWhenTheKickWakeExists() {
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 32, budget: 32, holder: nil, holderPreempted: false,
        cpuCount: 8, hypervisor: spinHypervisor()),
      .halt)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 32, budget: 32, holder: nil, holderPreempted: false,
        cpuCount: 8, hypervisor: spinHypervisor(kick: false)),
      .spin)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 31, budget: 32, holder: nil, holderPreempted: false,
        cpuCount: 8, hypervisor: spinHypervisor()),
      .spin)
  }

  func testShapeCorruptionDominatesEveryFeatureAndNeverEncodesAYield() {
    let host = spinHypervisor()
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 100, budget: 1, holder: 8, holderPreempted: true,
        cpuCount: 8, hypervisor: host),
      .invalidCPU)
    XCTAssertEqual(
      ParavirtualSpinPolicy.step(
        spins: 100, budget: 1, holder: 0, holderPreempted: true,
        cpuCount: 0, hypervisor: host),
      .invalidCPU)

    let step = ParavirtualSpinPolicy.step(
      spins: 100, budget: 1, holder: 8, holderPreempted: true,
      cpuCount: 8, hypervisor: host)
    XCTAssertEqual(
      ParavirtualSpinPolicy.yieldEncoding(
        step, architecture: .x64, cpuCount: 8, hypervisor: host),
      .unavailable)
  }

  func testAValidYieldStepEncodesThroughTheHostContract() {
    let host = spinHypervisor()
    let step = ParavirtualSpinPolicy.step(
      spins: 0, budget: 100, holder: 5, holderPreempted: true,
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
          if case .invalidCPU = ParavirtualSpinPolicy.step(
            spins: round, budget: 64, holder: cpu, holderPreempted: cpu & 1 == 0,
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
