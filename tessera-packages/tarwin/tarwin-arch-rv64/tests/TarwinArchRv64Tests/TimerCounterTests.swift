import TarwinArchRv64
import Testing

@Test func rvCounterEnableDecodesExactlyTheArchitecturalThirtyTwoBits() {
  #expect(Rv64CounterEnable(rawValue: 0)?.rawValue == 0)
  #expect(Rv64CounterEnable(rawValue: 0xffff_ffff)?.rawValue == 0xffff_ffff)
  // The register is 32-bit: any upper-half bit is malformed hardware
  // evidence, never state to be masked into the low half.
  #expect(Rv64CounterEnable(rawValue: UInt64(1) << 32) == nil)
  #expect(Rv64CounterEnable(rawValue: UInt64.max) == nil)
  #expect(Rv64CounterEnable(rawValue: 0xffff_ffff_0000_0000) == nil)
}

@Test func rvCounterEnableConstructionCarriesOnlyArchitecturalBits() {
  let timeOnly = Rv64CounterEnable(cycle: false, time: true, instret: false, hpmMask: 0)
  #expect(timeOnly?.rawValue == Rv64CounterEnable.time)
  #expect(timeOnly?.grantsTime == true)
  #expect(timeOnly?.grantsCycle == false)
  #expect(timeOnly?.grantsInstret == false)

  let full = Rv64CounterEnable(cycle: true, time: true, instret: true, hpmMask: 0xffff_fff8)
  #expect(full?.rawValue == 0xffff_ffff)

  // Bits 0...2 of the mask are not hpm counters: cycle, time and instret
  // have their own arguments, so a mask naming them is refused rather than
  // silently reinterpreting one architectural bit as another.
  #expect(Rv64CounterEnable(cycle: false, time: false, instret: false, hpmMask: 1) == nil)
  #expect(Rv64CounterEnable(cycle: false, time: false, instret: false, hpmMask: 0x4) == nil)
}

@Test func rvCounterEnableHpmBitsExistOnlyForImplementedCounterIndices() {
  #expect(Rv64CounterEnable.hpm(0) == nil)
  #expect(Rv64CounterEnable.hpm(2) == nil)
  #expect(Rv64CounterEnable.hpm(32) == nil)
  #expect(Rv64CounterEnable.hpm(3) == UInt64(1) << 3)
  #expect(Rv64CounterEnable.hpm(31) == UInt64(1) << 31)

  let grant = Rv64CounterEnable(rawValue: (UInt64(1) << 3) | (UInt64(1) << 31))
  #expect(grant?.grantsHpm(3) == true)
  #expect(grant?.grantsHpm(4) == false)
  #expect(grant?.grantsHpm(31) == true)
  #expect(grant?.grantsHpm(2) == false)
}

@Test func rvEffectiveUserCounterAccessIsTheSeriesIntersectionOfBothGates() {
  let grant = Rv64CounterEnable(cycle: true, time: true, instret: false, hpmMask: UInt32(1) << 3)
  #expect(grant != nil)
  guard let grant else { return }

  // A counter the machine never admitted to supervisor mode cannot reach
  // user mode whatever scounteren says, and the reverse equally: user
  // access is the bitwise intersection, not either register alone.
  #expect(
    rv64EffectiveUserCounterAccess(grant: grant, machineMask: Rv64CounterEnable.time)
      == Rv64CounterEnable.time)
  #expect(rv64EffectiveUserCounterAccess(grant: grant, machineMask: 0xffff_ffff) == grant.rawValue)
  #expect(rv64EffectiveUserCounterAccess(grant: grant, machineMask: 0) == 0)
  // Machine evidence outside the architectural 32 bits cannot invent a grant.
  #expect(
    rv64EffectiveUserCounterAccess(grant: grant, machineMask: UInt64.max) == grant.rawValue)
}

@Test func rvTimerInterruptPendingIsOneUnsignedWholeWordComparison() {
  #expect(rv64TimerInterruptPending(time: 0, compare: 0) == true)
  #expect(rv64TimerInterruptPending(time: 99, compare: 100) == false)
  #expect(rv64TimerInterruptPending(time: 100, compare: 100) == true)
  #expect(rv64TimerInterruptPending(time: 101, compare: 100) == true)
  // A compare in the counter's past posts immediately rather than being
  // reinterpreted through any wraparound window.
  #expect(rv64TimerInterruptPending(time: 100, compare: 99) == true)
  // UInt64.max is the largest programmable deadline, not a disarm encoding.
  #expect(rv64TimerInterruptPending(time: UInt64.max - 1, compare: UInt64.max) == false)
  #expect(rv64TimerInterruptPending(time: UInt64.max, compare: UInt64.max) == true)
  #expect(rv64TimerInterruptPending(time: 0, compare: UInt64.max) == false)
}

@Test func rvSupervisorTimerFactsAgreeWithTheTrapAndInterruptModels() {
  #expect(Rv64SupervisorTimer.interruptBit == Rv64InterruptEnable.timer)
  #expect(RvTrapCause.supervisorTimerInterrupt == RvTrapCause.interrupt(5))
  #expect(Rv64SupervisorTimer.compareCSR == 0x14d)
  #expect(Rv64SupervisorTimer.counterCSR == 0xc01)
}

@Test func rvTimerRetirementNeverInventsAPendingBitClear() {
  #expect(Rv64TimerRetirement.reprogram(7).compareWord == 7)
  #expect(Rv64TimerRetirement.maskInterrupt.compareWord == nil)
}
