import TarwinTime
import Testing

private let armStealHost = ParavirtualHypervisor(
  tarwin: false, clock: true, stealTime: true, kick: false, yield: false,
  featureBase: 0)

/// Independent host-side DEN0057A behavior: the PV_TIME_ST function answers
/// only the exact no-argument encoding, and its answer is the calling vCPU's
/// IPA or a negative SMCCC completion.
private func hostAnswersPVTimeST(
  _ x0: UInt64, _ x1: UInt64, recordIPA: UInt64
) -> InlineArray<4, UInt64> {
  guard x0 == ParavirtualGuestABI.armStealTime, x1 == 0 else {
    return [UInt64(bitPattern: -1), 0, 0, 0]
  }
  return [recordIPA, 0, 0, 0]
}

private final class ArmHostRecord: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init() {
    // DEN0057A guarantees sixteen meaningful bytes. Allocating exactly those
    // bytes proves the reader consumes the host contract rather than silently
    // depending on the larger x64/SBI registration stride.
    memory = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 8)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
  }

  deinit { memory.deallocate() }

  func publish(stolen: UInt64) {
    memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
  }
}

@Suite struct ArmStealTimeDiscoveryTests {
  @Test func discoveryUsesTheExactPVTimeEncodingAndBindsTheCurrentCPU() throws {
    let ipa = (UInt64(1) << 41) - ArmStealTimeRecordLocation.meaningfulByteCount
    var calls = 0
    let outcome = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 7, cpuCount: 16, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { x0, x1 in
      calls += 1
      return hostAnswersPVTimeST(x0, x1, recordIPA: ipa)
    }

    guard case .bound(let binding) = outcome else {
      Issue.record("valid host record placement was refused")
      return
    }
    #expect(calls == 1)
    #expect(binding.cpu == 7)
    #expect(binding.location.intermediatePhysicalAddress == ipa)

    let encoding = ArmStealTimeDiscovery.encoding()
    #expect(encoding.x0 == ParavirtualGuestABI.armStealTime)
    #expect(encoding.x1 == 0)
  }

  @Test func invalidCPUOrMissingEvidenceNeverInvokesTheHypercall() {
    var calls = 0
    let invalid = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 16, cpuCount: 16, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { _, _ in
      calls += 1
      return [0x1000, 0, 0, 0]
    }
    #expect(invalid == .invalidCPU)

    let noSteal = ParavirtualHypervisor(
      tarwin: false, clock: true, stealTime: false, kick: false, yield: false,
      featureBase: 0)
    let unavailable = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 3, cpuCount: 16, intermediatePhysicalBits: 41, hypervisor: noSteal
    ) { _, _ in
      calls += 1
      return [0x1000, 0, 0, 0]
    }
    #expect(unavailable == .unavailable)
    #expect(calls == 0)
  }

  @Test func missingConduitAndNegativeCompletionAreExplicitEvidence() {
    let noConduit = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { _, _ in nil }
    #expect(noConduit == .noConduit)

    let notSupported = UInt64(bitPattern: -1)
    let refused = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { _, _ in [notSupported, 0, 0, 0] }
    #expect(refused == .refused(notSupported))

    // Future SMCCC error values remain exact evidence rather than becoming
    // either success or the one NOT_SUPPORTED spelling.
    let denied = UInt64(bitPattern: -5)
    let futureRefusal = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 0, cpuCount: 1, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { _, _ in [denied, 0, 0, 0] }
    #expect(futureRefusal == .refused(denied))
  }

  @Test func malformedHostIPAsNeverBecomeMemoryBindings() {
    let malformed: [UInt64] = [
      4,  // not aligned for the atomically stored stolen-time count
      UInt64(1) << 41,  // outside the implemented IPA width
      (UInt64(1) << 41) - 8,  // only half the meaningful record remains
    ]
    for answer in malformed {
      let outcome = ArmStealTimeDiscovery.invokeForCurrentCPU(
        cpu: 2, cpuCount: 4, intermediatePhysicalBits: 41, hypervisor: armStealHost
      ) { _, _ in [answer, 0, 0, 0] }
      #expect(outcome == .invalidLocation(answer))
    }
  }

  @Test func aBoundArmRecordReadsThroughTheSixteenByteHostContract() throws {
    let record = ArmHostRecord()
    record.publish(stolen: 456_789)
    let outcome = ArmStealTimeDiscovery.invokeForCurrentCPU(
      cpu: 1, cpuCount: 2, intermediatePhysicalBits: 41, hypervisor: armStealHost
    ) { x0, x1 in
      hostAnswersPVTimeST(x0, x1, recordIPA: 0x8000)
    }
    guard case .bound(let binding) = outcome else {
      Issue.record("valid host record placement was refused")
      return
    }
    #expect(binding.location.intermediatePhysicalAddress == 0x8000)
    #expect(
      ParavirtualStealTime.read(
        UnsafeRawPointer(record.memory), format: .arm, barrier: {})
        == ParavirtualStealSample(stolen: 456_789, preempted: false))
  }
}
