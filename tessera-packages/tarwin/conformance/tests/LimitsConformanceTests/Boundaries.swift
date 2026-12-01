import TarwinHV
import TarwinIPC
import TarwinObject
import TarwinProbe
import TarwinTime
import Testing

private func makesCompletionPort(_ storage: UnsafeMutableBufferPointer<PortSlot>) -> Bool {
  guard var port = CompletionPort(storage: storage) else { return false }
  _ = port.readable
  return true
}

private func makesTimerQueue(_ storage: UnsafeMutableBufferPointer<TimerSlot>) -> Bool {
  guard var queue = OneShotTimers(storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
  else { return false }
  _ = queue.count
  return true
}

// §32 boundary conformance pins. Each test checks the boundary and the first
// representable input beyond it. These are mechanism conformance tests, not
// evidence that a kernel can sustain the full system-wide population.
@Test func handleTableLimitsAreSpecExact() {
  #expect(HandleLayout.defaultSlots == 65_536)
  #expect(HandleLayout.maximumSlots == 1_048_576)
}

@Test func channelMessageLimitsAreSpecExact() {
  #expect(channelMessageFits(65_536, 64))
  #expect(!channelMessageFits(65_537, 64))
  #expect(!channelMessageFits(65_536, 65))
}

@Test func ringEntryRangeAndPowerOfTwoRuleAreSpecExact() {
  for count: UInt32 in [64, 128, 4096, 65_536] {
    #expect(RingGeometry(count: count, stride: 64).valid())
    #expect(RingGeometry(count: count, stride: 128).valid())
  }
  for count: UInt32 in [0, 1, 63, 65, 96, 65_535, 65_537] {
    #expect(!RingGeometry(count: count, stride: 64).valid())
  }
  #expect(!RingGeometry(count: 64, stride: 32).valid())
  #expect(!RingGeometry(count: 64, stride: 256).valid())
}

@Test func completionPortCapacityLimitIsSpecExact() {
  let one = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
  defer { one.deallocate() }
  #expect(makesCompletionPort(one))

  let maximum = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 65_536)
  defer { maximum.deallocate() }
  #expect(makesCompletionPort(maximum))

  let beyond = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 65_537)
  defer { beyond.deallocate() }
  #expect(!makesCompletionPort(beyond))
}

@Test func perProcessTimerCapacityLimitIsSpecExact() {
  let maximum = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 65_536)
  defer { maximum.deallocate() }
  #expect(makesTimerQueue(maximum))

  let beyond = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 65_537)
  defer { beyond.deallocate() }
  #expect(!makesTimerQueue(beyond))
}

@Test func virtualMachineAndVirtualCpuLimitsAreSpecExact() {
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: 0)
  #expect(admitGuest(host, 48, 0, false, false, true, false, 63) == .ok)
  #expect(admitGuest(host, 48, 0, false, false, true, false, 64) == .limit)

  #expect(admitVcpu(511, false, 511, 512) == .ok)
  #expect(admitVcpu(511, false, 512, 513) == .limit)
  #expect(admitVcpu(512, false, 511, 513) == .limit)
}

@Test func probeInstructionAndMapCapacityLimitsAreSpecExact() {
  #expect(ProbeLimit.instructions == 1_000_000)
  #expect(ProbeLimit.entries == 16_777_216)
  #expect(sequentialCost(500_000, 500_000) == 1_000_000)
  #expect(sequentialCost(500_000, 500_001) == ProbeLimit.invalid)

  let atBoundary = ProbeMapShape(kind: .arrayMap, capacity: 16_777_216, elementSize: 1)
  #expect(validMap(atBoundary, 1, 16_777_216))
  let beyond = ProbeMapShape(kind: .arrayMap, capacity: 16_777_217, elementSize: 1)
  #expect(!validMap(beyond, 1, .max))
}
