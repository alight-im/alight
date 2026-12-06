import TarwinTime
import Testing

private func barrier() {}

private final class WallClockRecord: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  deinit { memory.deallocate() }

  /// Publish exactly as the host contract does: an odd sequence while the
  /// payload is replaced, then the next even sequence.
  func publish(seconds: UInt32, nanoseconds: UInt32) {
    let version = memory.load(as: UInt32.self) | 1
    memory.storeBytes(of: version, as: UInt32.self)
    memory.storeBytes(of: seconds, toByteOffset: 4, as: UInt32.self)
    memory.storeBytes(of: nanoseconds, toByteOffset: 8, as: UInt32.self)
    memory.storeBytes(of: version &+ 1, as: UInt32.self)
  }
}

private final class ScalingRecord: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  deinit { memory.deallocate() }

  func publish(tscTimestamp: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8, flags: UInt8) {
    let version = memory.load(as: UInt32.self) | 1
    memory.storeBytes(of: version, as: UInt32.self)
    memory.storeBytes(of: tscTimestamp, toByteOffset: 8, as: UInt64.self)
    memory.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
    memory.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
    memory.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
    memory.storeBytes(of: flags, toByteOffset: 29, as: UInt8.self)
    memory.storeBytes(of: version &+ 1, as: UInt32.self)
  }
}

private let allX64Features = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: true, kick: true, yield: true,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

@Suite struct ParavirtualWallClockTests {
  @Test func aPublishedWallClockReadsBackAsUTCAtSystemTimeZero() throws {
    let record = WallClockRecord()
    record.publish(seconds: 1_700_000_000, nanoseconds: 123_456_789)
    let sample = try #require(ParavirtualWallClock.read(UnsafeRawPointer(record.memory), barrier: barrier))
    #expect(sample.seconds == 1_700_000_000)
    #expect(sample.nanoseconds == 123_456_789)
    #expect(sample.nanosecondsSinceZero == 1_700_000_000_123_456_789)
  }

  @Test func unpublishedMidUpdateAndCorruptWallClocksAreNoEvidence() {
    let record = WallClockRecord()
    #expect(ParavirtualWallClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)

    record.publish(seconds: 1, nanoseconds: 2)
    let version = record.memory.load(as: UInt32.self)
    record.memory.storeBytes(of: version | 1, as: UInt32.self)
    #expect(ParavirtualWallClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)

    record.publish(seconds: 1, nanoseconds: 1_000_000_000)
    #expect(ParavirtualWallClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
  }

  @Test func utcSeedCompositionUsesOneUnchangedScaleAndStepsTheSystemClock() throws {
    let wall = WallClockRecord()
    wall.publish(seconds: 1_700_000_000, nanoseconds: 123_456_789)
    let scaling = ScalingRecord()
    // One tick per nanosecond: multiplier 2^31 with shift 1. The first and
    // second counter samples are 1000 and 1100, so the seed names the exact
    // second sample rather than whichever value a caller later supplies.
    scaling.publish(tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31, shift: 1, flags: 1)
    var counterReads = 0
    let seed = try #require(
      ParavirtualUTCSeed.read(
        wallClockRecord: UnsafeRawPointer(wall.memory),
        clockRecord: UnsafeRawPointer(scaling.memory),
        hypervisor: allX64Features,
        counter: {
          counterReads += 1
          return counterReads == 1 ? 1_000 : 1_100
        },
        barrier: barrier))
    #expect(seed.counter == 1_100)
    #expect(seed.systemTime == 5_100)
    #expect(seed.utc == 1_700_000_000_123_456_789 + 5_100)
    #expect(seed.machineStable)

    var clocks = try #require(SystemClocks(frequency: 1_000_000_000, counter: 0))
    #expect(seed.stepUTC(into: &clocks))
    let before = try #require(clocks.read(counter: 1_100))
    let after = try #require(clocks.read(counter: 1_200))
    #expect(before.utc == seed.utc)
    #expect(after.utc == seed.utc + 100)
    #expect(after.monotonic - before.monotonic == 100)
  }

  @Test func counterSnapshotPairsTheScaleAndProgramsDeadlinesInThatEpoch() throws {
    let scaling = ScalingRecord()
    scaling.publish(tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31, shift: 1, flags: 1)
    var counterReads = 0
    let snapshot = try #require(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(scaling.memory), hypervisor: allX64Features,
        counter: {
          counterReads += 1
          return counterReads == 1 ? 1_000 : 1_100
        },
        barrier: barrier))
    #expect(snapshot.counter == 1_100)
    #expect(snapshot.systemTime == 5_100)
    #expect(snapshot.machineStable)
    #expect(snapshot.scale.multiplier == 1 << 31)

    let deadline = try #require(snapshot.counterDeadline(systemTime: 5_300))
    #expect(deadline.counter == 1_300)
    #expect(deadline.exact)
    // A target before the scale epoch's anchor has already passed; answering
    // with modular arithmetic would program meaningless evidence.
    #expect(snapshot.counterDeadline(systemTime: 4_999) == nil)
  }

  @Test func counterSnapshotRefusesMissingEvidenceAndBackwardsCounters() {
    let scaling = ScalingRecord()
    scaling.publish(tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31, shift: 1, flags: 1)
    var counterReads = 0
    #expect(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(scaling.memory), hypervisor: nil,
        counter: {
          counterReads += 1
          return 1_000
        },
        barrier: barrier) == nil)
    #expect(counterReads == 0)

    var second = false
    #expect(
      ParavirtualCounterSnapshot.read(
        clockRecord: UnsafeRawPointer(scaling.memory), hypervisor: allX64Features,
        counter: {
          if second { return 999 }
          second = true
          return 1_000
        },
        barrier: barrier) == nil)
  }

  @Test func aScalingUpdateAcrossTheCounterSampleMakesTheSeedNoEvidence() {
    let wall = WallClockRecord()
    wall.publish(seconds: 100, nanoseconds: 0)
    let scaling = ScalingRecord()
    scaling.publish(tscTimestamp: 0, systemTime: 0, multiplier: 1 << 31, shift: 1, flags: 1)
    var barriers = 0
    var counter = UInt64(0)
    let seed = ParavirtualUTCSeed.read(
      wallClockRecord: UnsafeRawPointer(wall.memory),
      clockRecord: UnsafeRawPointer(scaling.memory),
      hypervisor: allX64Features,
      counter: {
        counter &+= 1
        return counter
      },
      barrier: {
        barriers += 1
        if barriers == 3 {
          // The first complete copy exists and the second copy is just
          // starting. Replace the scale now: the seed may not combine the
          // counter sample with a scale whose epoch is not known to cover it.
          scaling.publish(
            tscTimestamp: 10_000, systemTime: 90_000, multiplier: 1 << 30, shift: 2, flags: 1)
        }
      })
    #expect(seed == nil)

    // Once publication is stable again the same records compose successfully.
    counter = 0
    #expect(
      ParavirtualUTCSeed.read(
        wallClockRecord: UnsafeRawPointer(wall.memory),
        clockRecord: UnsafeRawPointer(scaling.memory),
        hypervisor: allX64Features,
        counter: {
          counter &+= 1
          return counter
        },
        barrier: barrier) != nil)
  }

  @Test func unstableEvidenceIsPerCPURatherThanMachineWide() throws {
    let wall = WallClockRecord()
    wall.publish(seconds: 1, nanoseconds: 0)
    let scaling = ScalingRecord()
    scaling.publish(tscTimestamp: 0, systemTime: 0, multiplier: 1 << 31, shift: 1, flags: 0)
    var counter = UInt64(0)
    let unstableRecord = try #require(
      ParavirtualUTCSeed.read(
        wallClockRecord: UnsafeRawPointer(wall.memory),
        clockRecord: UnsafeRawPointer(scaling.memory),
        hypervisor: allX64Features,
        counter: {
          counter &+= 1
          return counter
        },
        barrier: barrier))
    #expect(!unstableRecord.machineStable)

    let unstableHost = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: false, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    scaling.publish(tscTimestamp: 0, systemTime: 0, multiplier: 1 << 31, shift: 1, flags: 1)
    counter = 0
    let unstableFeature = try #require(
      ParavirtualUTCSeed.read(
        wallClockRecord: UnsafeRawPointer(wall.memory),
        clockRecord: UnsafeRawPointer(scaling.memory),
        hypervisor: unstableHost,
        counter: {
          counter &+= 1
          return counter
        },
        barrier: barrier))
    #expect(!unstableFeature.machineStable)
  }
}

@Suite struct X64ParavirtualRegistrationTests {
  /// Independent host-side placement contract, mirroring what a KVM-compatible
  /// hypervisor validates before accepting one of these MSRs. The test drives
  /// the guest encoder against this acceptance behavior rather than merely
  /// restating constants.
  private func hostAcceptsClock(msr: UInt32, value: UInt64, physicalBits: UInt8) -> Bool {
    let enabled = value & 1 != 0
    let address = value & ~1
    func fitsRange(_ base: UInt64, bytes: UInt64) -> Bool {
      guard physicalBits < 64, base >> UInt64(physicalBits) == 0,
        base <= UInt64.max - (bytes - 1)
      else { return false }
      return (base + bytes - 1) >> UInt64(physicalBits) == 0
    }
    guard physicalBits < 64 else { return false }
    switch msr {
    case ParavirtualGuestABI.x64SystemTimeMSR:
      return fitsRange(address, bytes: UInt64(ParavirtualClock.recordSize))
        && address & 3 == 0
        && (!enabled || address & 0xfff <= 4096 - UInt64(ParavirtualClock.recordSize))
    case ParavirtualGuestABI.x64WallClockMSR:
      return fitsRange(value, bytes: UInt64(ParavirtualWallClock.recordSize))
        && value & 3 == 0 && value & 0xfff <= 4096 - UInt64(ParavirtualWallClock.recordSize)
    case ParavirtualGuestABI.x64StealTimeMSR:
      return fitsRange(address, bytes: UInt64(ParavirtualStealTime.recordSize)) && address & 63 == 0
    default:
      return false
    }
  }

  @Test func aCompleteClockPlanIsAcceptedByTheHostContractBeforeAnyWrite() throws {
    let plan = try #require(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: allX64Features))
    #expect(hostAcceptsClock(msr: plan.wallClock.msr, value: plan.wallClock.value, physicalBits: 48))
    #expect(hostAcceptsClock(msr: plan.systemTime.msr, value: plan.systemTime.value, physicalBits: 48))
    #expect(plan.wallClock.msr == ParavirtualGuestABI.x64WallClockMSR)
    #expect(plan.systemTime.msr == ParavirtualGuestABI.x64SystemTimeMSR)
    #expect(plan.systemTimeReadbackMatches(plan.systemTime.value))
    #expect(!plan.systemTimeReadbackMatches(0))
  }

  @Test func malformedPlacementOrMissingEvidenceProducesNoPartialRegistration() {
    // The wall-clock record at 0x3ff8 straddles the page. Even though the
    // system-time record is valid, there is no half-plan to unwind.
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3ff8, systemTimeAddress: 0x3000, physicalBits: 48,
        hypervisor: allX64Features) == nil)
    // The system-time record is not four-byte aligned.
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3002, physicalBits: 48,
        hypervisor: allX64Features) == nil)
    // Both placements are individually valid and page-local, but the system
    // record overlaps the twelve-byte wall-clock publication.
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3008, physicalBits: 48,
        hypervisor: allX64Features) == nil)
    // Above the implemented physical-address width.
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 1 << 40, systemTimeAddress: 0x3000, physicalBits: 40,
        hypervisor: allX64Features) == nil)
    // The whole publication extent, not just its base, must fit the
    // implemented width. Five bits exactly admit one 32-byte system record
    // at zero, but a four-byte displacement leaves that width.
    #expect(
      X64ParavirtualRegistration.systemTime(
        address: 4, physicalBits: 5, hypervisor: allX64Features) == nil)
    #expect(
      X64ParavirtualRegistration.systemTime(
        address: 0, physicalBits: 5, hypervisor: allX64Features) != nil)

    let noClock = ParavirtualHypervisor(
      tarwin: true, clock: false, stealTime: true, kick: true, yield: true,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: noClock) == nil)
    #expect(
      X64ParavirtualRegistration.clock(
        wallClockAddress: 0x3000, systemTimeAddress: 0x3100, physicalBits: 48,
        hypervisor: nil) == nil)
  }

  @Test func stealTimeRegistrationIsPerCPUValidatedAndDisableIsExact() throws {
    let plan = try #require(
      X64ParavirtualRegistration.stealTime(
        address: 0x2000, physicalBits: 48, hypervisor: allX64Features))
    #expect(hostAcceptsClock(msr: plan.write.msr, value: plan.write.value, physicalBits: 48))
    #expect(plan.readbackMatches(plan.write.value))
    #expect(!plan.readbackMatches(plan.write.value & ~1))

    // Steal-time records are naturally aligned; a sixteen-byte-aligned guest
    // slot is not enough even when it fits the page and physical width.
    #expect(
      X64ParavirtualRegistration.stealTime(
        address: 0x2010, physicalBits: 48, hypervisor: allX64Features) == nil)
    let noSteal = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: true, yield: true,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
    #expect(
      X64ParavirtualRegistration.stealTime(
        address: 0x2000, physicalBits: 48, hypervisor: noSteal) == nil)
    // Natural alignment does not rescue a machine narrower than the record:
    // no storage exists at five bits, while six bits exactly admit address zero.
    #expect(
      X64ParavirtualRegistration.stealTime(
        address: 0, physicalBits: 5, hypervisor: allX64Features) == nil)
    #expect(
      X64ParavirtualRegistration.stealTime(
        address: 0, physicalBits: 6, hypervisor: allX64Features) != nil)

    let disableClock = X64ParavirtualRegistration.disableSystemTime()
    let disableSteal = X64ParavirtualRegistration.disableStealTime()
    #expect(disableClock.msr == ParavirtualGuestABI.x64SystemTimeMSR)
    #expect(disableClock.value == 0)
    #expect(disableSteal.msr == ParavirtualGuestABI.x64StealTimeMSR)
    #expect(disableSteal.value == 0)
    #expect(hostAcceptsClock(msr: disableClock.msr, value: disableClock.value, physicalBits: 48))
    #expect(hostAcceptsClock(msr: disableSteal.msr, value: disableSteal.value, physicalBits: 48))
  }
}
