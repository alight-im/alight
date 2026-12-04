import TarwinTime
import Testing

@Suite struct ParavirtualHintTests {
  private let allFeatures = ParavirtualHypervisor(
    tarwin: true, clock: true, stealTime: true, kick: true, yield: true,
    featureBase: ParavirtualGuestABI.x64CompatibleBase)

  @Test func x64EncodingMatchesTheHostContractExactly() {
    #expect(
      ParavirtualHints.x64Encoding(.kick, cpu: 7, cpuCount: 8, hypervisor: allFeatures)
        == .available(.x64(rax: ParavirtualGuestABI.x64Kick, rbx: 0, rcx: 7)))
    #expect(
      ParavirtualHints.x64Encoding(.yield, cpu: 3, cpuCount: 8, hypervisor: allFeatures)
        == .available(.x64(rax: ParavirtualGuestABI.x64Yield, rbx: 3, rcx: 0)))
  }

  @Test func x64InvocationUsesExactOperandsAndPreservesCompletionEvidence() {
    var calls: [(rax: UInt64, rbx: UInt64, rcx: UInt64)] = []
    let completed = ParavirtualHints.invokeX64(
      .kick, cpu: 5, cpuCount: 6, hypervisor: allFeatures
    ) { rax, rbx, rcx in
      calls.append((rax, rbx, rcx))
      // Independent host-side decoding of the wire contract: rcx is the
      // kick target and a valid target completes with zero.
      return rax == ParavirtualGuestABI.x64Kick && rbx == 0 && rcx < 6
        ? 0
        : UInt64(bitPattern: -1000)
    }
    #expect(completed == .completed)
    #expect(calls.count == 1)
    #expect(calls[0].rax == ParavirtualGuestABI.x64Kick)
    #expect(calls[0].rbx == 0)
    #expect(calls[0].rcx == 5)

    let refusal = UInt64(bitPattern: -1000)
    let refused = ParavirtualHints.invokeX64(
      .yield, cpu: 5, cpuCount: 6, hypervisor: allFeatures
    ) { rax, rbx, _ in
      // The host contract decodes the yield target from rbx. Answer as the
      // host does for a target outside its machine so the refusal path is
      // exercised through the same operands, not a test-only short cut.
      rax == ParavirtualGuestABI.x64Yield && rbx < 4 ? 0 : refusal
    }
    #expect(refused == .refused(refusal))
  }

  @Test func missingFeaturesAndInvalidTargetsNeverInvokeTheHypercall() {
    let noYield = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: true, yield: false, featureBase: 0)
    var invoked = 0
    let unavailable = ParavirtualHints.invokeX64(
      .yield, cpu: 1, cpuCount: 4, hypervisor: noYield
    ) { _, _, _ in
      invoked += 1
      return 0
    }
    #expect(unavailable == .unavailable)
    #expect(invoked == 0)

    let atEnd = ParavirtualHints.invokeX64(
      .kick, cpu: 4, cpuCount: 4, hypervisor: allFeatures
    ) { _, _, _ in
      invoked += 1
      return 0
    }
    let emptyMachine = ParavirtualHints.invokeX64(
      .kick, cpu: 0, cpuCount: 0, hypervisor: allFeatures
    ) { _, _, _ in
      invoked += 1
      return 0
    }
    #expect(atEnd == .invalidCPU)
    #expect(emptyMachine == .invalidCPU)
    #expect(invoked == 0)

    #expect(
      ParavirtualHints.encoding(
        .kick, architecture: .x64, cpu: 0, cpuCount: 1, hypervisor: nil) == .unavailable)
  }

  @Test func armInvocationMatchesTheSMCCCContractAndReportsMissingConduit() {
    var seen: (x0: UInt64, x1: UInt64)? 
    let completed = ParavirtualHints.invokeArm(
      .yield, cpu: 9, cpuCount: 16, hypervisor: allFeatures
    ) { x0, x1 in
      seen = (x0, x1)
      // Independent host-side SMCCC decoding: valid yield targets complete
      // in x0 zero; the remaining result registers carry no hint evidence.
      return [x0 == ParavirtualGuestABI.armYield && x1 < 16 ? 0 : UInt64(bitPattern: -1), 0, 0, 0]
    }
    #expect(completed == .completed)
    #expect(seen?.x0 == ParavirtualGuestABI.armYield)
    #expect(seen?.x1 == 9)

    let noConduit = ParavirtualHints.invokeArm(
      .kick, cpu: 0, cpuCount: 1, hypervisor: allFeatures
    ) { _, _ in nil }
    #expect(noConduit == .noConduit)

    #expect(
      ParavirtualHints.armEncoding(.kick, cpu: 2, cpuCount: 4, hypervisor: allFeatures)
        == .available(.arm(x0: ParavirtualGuestABI.armKick, x1: 2)))
  }

  @Test func rv64InvocationMatchesTheSBIContractExactly() {
    var calls: [(a7: UInt64, a6: UInt64, a0: UInt64)] = []
    let completed = ParavirtualHints.invokeRv64(
      .kick, cpu: 11, cpuCount: 12, hypervisor: allFeatures
    ) { a7, a6, a0 in
      calls.append((a7, a6, a0))
      // Independent host-side SBI decoding: extension Tarwin, function zero
      // is kick, and a valid target hart completes with error zero.
      let valid = a7 == ParavirtualGuestABI.sbiTarwin && a6 == 0 && a0 < 12
      return (valid ? 0 : UInt64(bitPattern: -3), 0)
    }
    #expect(completed == .completed)
    #expect(calls.count == 1)
    #expect(calls[0].a7 == ParavirtualGuestABI.sbiTarwin)
    #expect(calls[0].a6 == 0)
    #expect(calls[0].a0 == 11)

    #expect(
      ParavirtualHints.rv64Encoding(.yield, cpu: 1, cpuCount: 2, hypervisor: allFeatures)
        == .available(.rv64(a7: ParavirtualGuestABI.sbiTarwin, a6: 1, a0: 1)))

    let failure = UInt64(bitPattern: -3)
    let refused = ParavirtualHints.invokeRv64(
      .yield, cpu: 1, cpuCount: 2, hypervisor: allFeatures
    ) { _, _, _ in (failure, 0) }
    #expect(refused == .refused(failure))
  }

  @Test func architectureNeutralEncodingDispatchesWithoutChangingOperands() {
    #expect(
      ParavirtualHints.encoding(
        .yield, architecture: .arm, cpu: 6, cpuCount: 8, hypervisor: allFeatures)
        == ParavirtualHints.armEncoding(.yield, cpu: 6, cpuCount: 8, hypervisor: allFeatures))
    #expect(
      ParavirtualHints.encoding(
        .kick, architecture: .rv64, cpu: 6, cpuCount: 8, hypervisor: allFeatures)
        == ParavirtualHints.rv64Encoding(.kick, cpu: 6, cpuCount: 8, hypervisor: allFeatures))
    #expect(
      ParavirtualHints.encoding(
        .kick, architecture: .x64, cpu: 6, cpuCount: 8, hypervisor: allFeatures)
        == ParavirtualHints.x64Encoding(.kick, cpu: 6, cpuCount: 8, hypervisor: allFeatures))
  }
}
