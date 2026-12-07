import TarwinArchRv64
import Testing

@Test func counterOverflowBitsAreExactlyTheProgrammableHpmNamespace() {
  #expect(Rv64CounterOverflowBits.bit(ofHpm: 0) == nil)
  #expect(Rv64CounterOverflowBits.bit(ofHpm: 2) == nil)
  #expect(Rv64CounterOverflowBits.bit(ofHpm: 32) == nil)
  #expect(Rv64CounterOverflowBits.bit(ofHpm: 3) == UInt32(1) << 3)
  #expect(Rv64CounterOverflowBits.bit(ofHpm: 31) == UInt32(1) << 31)

  #expect(Rv64CounterOverflowBits.validWord(0) == 0)
  #expect(Rv64CounterOverflowBits.validWord(0xffff_fff8) == 0xffff_fff8)
  // Bits 0...2 and the nonexistent upper half are malformed evidence, not
  // noise to mask into a valid counter population.
  #expect(Rv64CounterOverflowBits.validWord(1) == nil)
  #expect(Rv64CounterOverflowBits.validWord(4) == nil)
  #expect(Rv64CounterOverflowBits.validWord(UInt64(1) << 32) == nil)
  #expect(Rv64CounterOverflowBits.validWord(UInt64.max) == nil)
}

@Test func ownershipRefusesOverlapAndPreservesLifetimeReservations() {
  var ownership = Rv64CounterOverflowOwnership()
  #expect(ownership.owner(ofHpm: 2) == nil)
  #expect(ownership.owner(ofHpm: 4) == .unowned)

  #expect({ ownership.reserveHardLockup(31) }())
  #expect({ !ownership.reserveHardLockup(30) }())
  #expect({ !ownership.reserveInstructionMeter(31) }())
  #expect({ ownership.reserveInstructionMeter(30) }())
  #expect({ !ownership.acquireProfiling(30) }())
  #expect({ ownership.acquireProfiling(3) }())
  #expect({ ownership.acquireProfiling(17) }())
  #expect({ !ownership.acquireProfiling(17) }())
  #expect({ !ownership.acquireProfiling(2) }())

  #expect(ownership.owner(ofHpm: 31) == .hardLockup)
  #expect(ownership.owner(ofHpm: 30) == .instructionMeter)
  #expect(ownership.owner(ofHpm: 3) == .profiling)
  #expect(ownership.ownedMask == (UInt32(1) << 31) | (UInt32(1) << 30) | (UInt32(1) << 3) | (UInt32(1) << 17))

  // Profiling counters are dynamic. Watchdog and meter counters are lifetime
  // reservations and cannot be released through the profiling operation.
  #expect({ !ownership.releaseProfiling(31) }())
  #expect({ !ownership.releaseProfiling(30) }())
  #expect({ ownership.releaseProfiling(3) }())
  #expect(ownership.owner(ofHpm: 3) == .unowned)
  #expect({ !ownership.releaseProfiling(3) }())

  #expect(
    Rv64CounterOverflowOwnership(
      hardLockupHpm: 4, instructionMeterHpm: 4) == nil)
  #expect(Rv64CounterOverflowOwnership(hardLockupHpm: 2) == nil)
  #expect(
    Rv64CounterOverflowOwnership(
      hardLockupHpm: 4, profilingMask: UInt32(1) << 4) == nil)
  #expect(Rv64CounterOverflowOwnership(profilingMask: 1) == nil)
}

@Test func overflowMaskIterationYieldsOnlySetHpmCountersInOrder() {
  var empty = Rv64CounterOverflowMaskIterator(mask: 0)
  #expect({ empty.next() }() == nil)

  let mask = (UInt32(1) << 31) | (UInt32(1) << 17) | (UInt32(1) << 3)
  var iterator = Rv64CounterOverflowMaskIterator(mask: mask | 7)
  #expect({ iterator.next() }() == 3)
  #expect(iterator.remainingMask == (UInt32(1) << 17) | (UInt32(1) << 31))
  #expect({ iterator.next() }() == 17)
  #expect({ iterator.next() }() == 31)
  #expect({ iterator.next() }() == nil)
  #expect(iterator.remainingMask == 0)
}

private func ownershipForRouting() -> Rv64CounterOverflowOwnership {
  var ownership = Rv64CounterOverflowOwnership()
  _ = ownership.reserveHardLockup(31)
  _ = ownership.reserveInstructionMeter(30)
  _ = ownership.acquireProfiling(3)
  _ = ownership.acquireProfiling(17)
  return ownership
}

private func route(
  pending: UInt64 = Rv64InterruptEnable.counterOverflow,
  overflow: UInt64,
  ownership: Rv64CounterOverflowOwnership = ownershipForRouting()
) -> Rv64CounterOverflowRoute {
  rv64CounterOverflowRoute(
    interruptPendingWord: pending, counterOverflowWord: overflow, ownership: ownership)
}

@Test func malformedOverflowEvidenceIsNeverAttributedToAnOwner() {
  let lowNoise = route(overflow: UInt64((UInt32(1) << 31) | 1))
  #expect(lowNoise == .malformedOverflowWord(UInt64((UInt32(1) << 31) | 1)))

  let highNoise = route(overflow: UInt64(1) << 32)
  #expect(highNoise == .malformedOverflowWord(UInt64(1) << 32))
}

@Test func quiescentAndSpuriousInterruptsProduceNoOwnerWork() {
  let ownership = ownershipForRouting()
  let overflow = UInt64((UInt32(1) << 31) | (UInt32(1) << 3))
  guard case .quiescent(let sticky) = route(pending: 0, overflow: overflow, ownership: ownership)
  else {
    Issue.record("sticky overflow without LCOFIP must be quiescent")
    return
  }
  #expect(!sticky.interruptPending)
  #expect(sticky.hardLockup)
  #expect(sticky.profilingMask == UInt32(1) << 3)

  // Other interrupt bits in sip are unrelated architectural state and do not
  // make a counter-overflow route.
  guard case .quiescent = route(
    pending: Rv64InterruptEnable.timer, overflow: overflow, ownership: ownership)
  else {
    Issue.record("timer-only sip state must not route counter overflow")
    return
  }

  #expect(route(pending: Rv64InterruptEnable.counterOverflow, overflow: 0) == .spurious)
}

@Test func hardLockupOverflowRoutesFirstAndPreservesSimultaneousProfilingBits() {
  let overflow = UInt64((UInt32(1) << 31) | (UInt32(1) << 17))
  guard case .hardLockupFirst(let attribution) = route(overflow: overflow)
  else {
    Issue.record("watchdog overflow must route hardLockupFirst")
    return
  }
  #expect(attribution.hardLockup)
  #expect(attribution.profilingDrainRequired)
  #expect(attribution.profilingMask == UInt32(1) << 17)
  #expect(attribution.foreignMask == 0)
  #expect(attribution.instructionMeterMask == 0)
  #expect(!attribution.machineEvidenceRequiresDiagnosis)
}

@Test func profilingOnlyOverflowRoutesToExactlyTheOwnedMask() {
  let overflow = UInt64((UInt32(1) << 3) | (UInt32(1) << 17))
  guard case .profiling(let attribution) = route(overflow: overflow)
  else {
    Issue.record("owned profiling overflow must use the profiling route")
    return
  }
  #expect(!attribution.hardLockup)
  #expect(attribution.profilingMask == overflow)
  #expect(attribution.profilingDrainRequired)
  #expect(attribution.foreignMask == 0)
}

@Test func foreignAndInstructionMeterOverflowsAreNotCounterfeitProfileSamples() {
  let foreignBit = UInt32(1) << 4
  let meterBit = UInt32(1) << 30
  let profilingBit = UInt32(1) << 3
  let overflow = UInt64(foreignBit | meterBit | profilingBit)
  guard case .profiling(let attribution) = route(overflow: overflow)
  else {
    Issue.record("known profiling work must still route when foreign evidence accompanies it")
    return
  }
  #expect(attribution.profilingMask == profilingBit)
  #expect(attribution.instructionMeterMask == meterBit)
  #expect(attribution.foreignMask == foreignBit)
  #expect(attribution.machineEvidenceRequiresDiagnosis)

  guard case .machineFault(let foreignOnly) = route(overflow: UInt64(foreignBit))
  else {
    Issue.record("foreign-only overflow must fail closed")
    return
  }
  #expect(foreignOnly.foreignMask == foreignBit)
  #expect(!foreignOnly.profilingDrainRequired)

  guard case .machineFault(let meterOnly) = route(overflow: UInt64(meterBit))
  else {
    Issue.record("meter-only overflow must not become a profile sample")
    return
  }
  #expect(meterOnly.instructionMeterMask == meterBit)
}

@Test func counterOverflowCauseIdentificationIsExact() {
  #expect(rv64IsCounterOverflowInterrupt(.localCounterOverflowInterrupt))
  #expect(!rv64IsCounterOverflowInterrupt(.supervisorTimerInterrupt))
  #expect(!rv64IsCounterOverflowInterrupt(.supervisorExternalInterrupt))
  #expect(!rv64IsCounterOverflowInterrupt(.interrupt(14)))
  #expect(!rv64IsCounterOverflowInterrupt(.breakpoint))
}

@Test func overflowRoutingAndOwnershipOperationsStayFlatAtScale() {
  let clock = ContinuousClock()
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for round in 0..<100_000 {
      var ownership = Rv64CounterOverflowOwnership()
      #expect({ ownership.reserveHardLockup(31) }())
      #expect({ ownership.reserveInstructionMeter(30) }())
      #expect({ ownership.acquireProfiling(UInt8(3 + round % 27)) }())
      let profiling = UInt32(1) << UInt32(3 + round % 27)
      let overflow = UInt64((UInt32(1) << 31) | profiling)
      let routed = rv64CounterOverflowRoute(
        interruptPendingWord: Rv64InterruptEnable.counterOverflow,
        counterOverflowWord: overflow,
        ownership: ownership)
      guard case .hardLockupFirst(let attribution) = routed else {
        Issue.record("scale route lost the watchdog overflow")
        return
      }
      var iterator = Rv64CounterOverflowMaskIterator(mask: attribution.profilingMask)
      while let hpm = iterator.next() { checksum &+= UInt64(hpm) }
      checksum &+= UInt64(attribution.profilingMask)
    }
  }
  #expect(checksum != 0)
  print("rv64 counter-overflow routing: 100000 mixed interrupts in \(elapsed)")
}
