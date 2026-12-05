import Foundation
import Synchronization
import TarwinTime
import Testing

// Test-side publishers write the documented wire formats exactly as a host
// does: sequence odd while the payload changes, barriers on both sides, even
// advancement by two. The readers under test must observe either consistent
// copy or none, never a torn mixture of two publications.

private func barrier() {}

private final class ClockRecord: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  deinit { memory.deallocate() }

  func publish(tscTimestamp: UInt64, systemTime: UInt64, multiplier: UInt32, shift: Int8, flags: UInt8) {
    let version = memory.load(as: UInt32.self)
    memory.storeBytes(of: version | 1, as: UInt32.self)
    barrier()
    memory.storeBytes(of: tscTimestamp, toByteOffset: 8, as: UInt64.self)
    memory.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
    memory.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
    memory.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
    memory.storeBytes(of: flags, toByteOffset: 29, as: UInt8.self)
    barrier()
    memory.storeBytes(of: (version | 1) &+ 1, as: UInt32.self)
  }
}

private final class StealRecord: @unchecked Sendable {
  let memory: UnsafeMutableRawPointer

  init() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  deinit { memory.deallocate() }

  func publish(stolen: UInt64, preempted: Bool, format: ParavirtualStealFormat) {
    switch format {
    case .arm:
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
    case .x64:
      let version = memory.load(fromByteOffset: 8, as: UInt32.self) | 1
      memory.storeBytes(of: version, toByteOffset: 8, as: UInt32.self)
      barrier()
      memory.storeBytes(of: stolen, as: UInt64.self)
      memory.storeBytes(of: preempted ? 1 : 0, toByteOffset: 16, as: UInt8.self)
      barrier()
      memory.storeBytes(of: version &+ 1, toByteOffset: 8, as: UInt32.self)
    case .sbi:
      let sequence = memory.load(as: UInt32.self) | 1
      memory.storeBytes(of: sequence, as: UInt32.self)
      barrier()
      memory.storeBytes(of: stolen, toByteOffset: 8, as: UInt64.self)
      memory.storeBytes(of: preempted ? 1 : 0, toByteOffset: 16, as: UInt8.self)
      barrier()
      memory.storeBytes(of: sequence &+ 1, as: UInt32.self)
    }
  }
}

@Suite struct ParavirtualClockTests {
  @Test func aPublishedRecordReadsBackExactly() {
    let record = ClockRecord()
    record.publish(
      tscTimestamp: 0x1234_5678_9abc_def0, systemTime: 0xfedc_ba98_7654_3210,
      multiplier: 0x8000_0001, shift: -3, flags: 1)
    let sample = ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier)
    #expect(
      sample
        == ParavirtualClockSample(
          tscTimestamp: 0x1234_5678_9abc_def0, systemTime: 0xfedc_ba98_7654_3210,
          multiplier: 0x8000_0001, shift: -3, stable: true))
  }

  @Test func anUnpublishedOrMidUpdateRecordIsNoEvidence() {
    let record = ClockRecord()
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
    record.publish(tscTimestamp: 1, systemTime: 2, multiplier: 3, shift: 0, flags: 0)
    let version = record.memory.load(as: UInt32.self)
    record.memory.storeBytes(of: version | 1, as: UInt32.self)
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
  }

  @Test func aCorruptedScaleIsRefused() {
    let record = ClockRecord()
    record.publish(tscTimestamp: 0, systemTime: 0, multiplier: 0, shift: 0, flags: 0)
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
    record.publish(tscTimestamp: 0, systemTime: 0, multiplier: 1, shift: 32, flags: 0)
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
    record.publish(tscTimestamp: 0, systemTime: 0, multiplier: 1, shift: -32, flags: 0)
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil)
  }

  @Test func aPublicationInsideTheReadIsAlwaysDetected() {
    // The consistency discipline is deterministic: whatever a host
    // publication does between the reader's two sequence samples, the final
    // comparison refuses the copy. Drive the interleaving exactly through
    // the barrier points instead of relying on thread timing.
    let record = ClockRecord()
    record.publish(tscTimestamp: 100, systemTime: 1_000, multiplier: 1 << 31, shift: 1, flags: 1)
    var firstBarrier = true
    let sample = ParavirtualClock.read(UnsafeRawPointer(record.memory)) {
      if firstBarrier {
        firstBarrier = false
        // A complete second publication lands between the reader's sequence
        // sample and its payload reads.
        record.publish(tscTimestamp: 900, systemTime: 9_000, multiplier: 1 << 30, shift: 2, flags: 0)
      }
    }
    #expect(sample == nil)
    // Once no publication intervenes the copy is exact again.
    #expect(
      ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier)
        == ParavirtualClockSample(
          tscTimestamp: 900, systemTime: 9_000, multiplier: 1 << 30, shift: 2, stable: false))
  }

  @Test func everyReadInsideAPublicationIsRefused() {
    // Both barrier points of the publisher's own sequence are mid-update:
    // a reader that runs there must never observe a stable copy.
    let record = ClockRecord()
    record.publish(tscTimestamp: 1, systemTime: 2, multiplier: 1 << 31, shift: 1, flags: 0)
    var refusals = 0
    record.publish(tscTimestamp: 3, systemTime: 4, multiplier: 1 << 31, shift: 1, flags: 0)
    let version = record.memory.load(as: UInt32.self)
    record.memory.storeBytes(of: version | 1, as: UInt32.self)
    if ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil { refusals += 1 }
    record.memory.storeBytes(of: UInt64(3), toByteOffset: 8, as: UInt64.self)
    record.memory.storeBytes(of: UInt64(4), toByteOffset: 16, as: UInt64.self)
    if ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) == nil { refusals += 1 }
    record.memory.storeBytes(of: (version | 1) &+ 1, as: UInt32.self)
    #expect(refusals == 2)
    #expect(ParavirtualClock.read(UnsafeRawPointer(record.memory), barrier: barrier) != nil)
  }

  @Test func conversionIsExactAtExactlyRepresentableFrequencies() {
    // 1 GHz: multiplier 2^31 with shift 1 scales every tick to exactly one
    // nanosecond; the anchor lands on the published system time.
    let sample = ParavirtualClockSample(
      tscTimestamp: 5_000, systemTime: 777, multiplier: 1 << 31, shift: 1, stable: true)
    #expect(paravirtualClockNanoseconds(sample, counter: 5_000) == 777)
    #expect(paravirtualClockNanoseconds(sample, counter: 5_001) == 778)
    #expect(paravirtualClockNanoseconds(sample, counter: 5_000 + 1_000_000_000) == 777 + 1_000_000_000)
    // 500 MHz ticks are 2 ns each: multiplier 2^31 shift 2 gives
    // (delta << 2) * 2^31 >> 32 == delta * 2 exactly.
    let half = ParavirtualClockSample(
      tscTimestamp: 0, systemTime: 0, multiplier: 1 << 31, shift: 2, stable: false)
    #expect(paravirtualClockNanoseconds(half, counter: 1_000_000) == 2_000_000)
  }

  @Test func conversionTracksExactRationalArithmeticWithinQuantization() {
    // An awkward frequency whose scale carries rounding error: 24 MHz. Over
    // one second the fixed-point error stays within the format's
    // quantization rather than growing without bound.
    let hz: UInt64 = 24_000_000
    // Encode the scale the way the format specifies: normalize the
    // frequency into (0.5e9, 1e9] by shifting the tick delta, then take
    // multiplier = floor(1e9 * 2^32 / normalized), halving once when the
    // quotient does not fit the 32-bit field.
    var normalized = hz
    var shift = 0
    while normalized <= 500_000_000 {
      normalized <<= 1
      shift += 1
    }
    var quotient = (UInt64(1_000_000_000) << 32) / normalized
    if quotient > UInt64(UInt32.max) {
      quotient >>= 1
      shift += 1
    }
    let sample = ParavirtualClockSample(
      tscTimestamp: 0, systemTime: 0, multiplier: UInt32(quotient), shift: Int8(shift), stable: false)
    for delta in [hz / 1000, hz / 10, hz, hz * 3] {
      let exact = counterDuration(delta, frequency: hz)
      #expect(exact.valid)
      let read = paravirtualClockNanoseconds(sample, counter: delta)
      let error = read > exact.ns ? read - exact.ns : exact.ns - read
      // Quantization never exceeds the sub-2^32 rounding of the scale over
      // the interval plus the division truncation of the exact value.
      #expect(error <= exact.ns / 1_000_000 + 1000)
    }
    // Monotonicity is a hard requirement of a clock: the conversion never
    // runs backwards within a sample.
    var previous: UInt64 = 0
    for tick in stride(from: UInt64(0), through: hz * 4, by: Int(hz / 17 + 1)) {
      let now = paravirtualClockNanoseconds(sample, counter: tick)
      #expect(now >= previous)
      previous = now
    }
  }

  @Test func counterWrappingAtTheAnchorWrapsExactly() {
    // A host may publish an anchor near overflow; the modular arithmetic is
    // the format, so the delta across the wrap still scales correctly.
    let sample = ParavirtualClockSample(
      tscTimestamp: .max - 4, systemTime: 100, multiplier: 1 << 31, shift: 1, stable: false)
    #expect(paravirtualClockNanoseconds(sample, counter: 2) == 107)
  }
}

@Suite struct ParavirtualStealTimeTests {
  @Test func x64AndSBIRecordsReadBackExactly() {
    let record = StealRecord()
    record.publish(stolen: 0x1122_3344_5566_7788, preempted: true, format: .x64)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .x64, barrier: barrier)
        == ParavirtualStealSample(stolen: 0x1122_3344_5566_7788, preempted: true))

    let sbi = StealRecord()
    sbi.publish(stolen: 42, preempted: false, format: .sbi)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(sbi.memory), format: .sbi, barrier: barrier)
        == ParavirtualStealSample(stolen: 42, preempted: false))
  }

  @Test func armRecordsReadAtomicallyAndRefuseCorruption() {
    let record = StealRecord()
    record.publish(stolen: 777, preempted: false, format: .arm)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .arm, barrier: barrier)
        == ParavirtualStealSample(stolen: 777, preempted: false))
    // A nonzero revision or attributes word is not a steal-time record.
    record.memory.storeBytes(of: UInt32(1), as: UInt32.self)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .arm, barrier: barrier)
        == nil)
  }

  @Test func midUpdateSequenceIsNoEvidence() {
    let record = StealRecord()
    record.publish(stolen: 10, preempted: false, format: .x64)
    let version = record.memory.load(fromByteOffset: 8, as: UInt32.self)
    record.memory.storeBytes(of: version | 1, toByteOffset: 8, as: UInt32.self)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .x64, barrier: barrier)
        == nil)
  }

  @Test func aPublicationInsideTheReadIsAlwaysDetected() {
    let record = StealRecord()
    record.publish(stolen: 1_000, preempted: false, format: .x64)
    var firstBarrier = true
    let sample = ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .x64) {
      if firstBarrier {
        firstBarrier = false
        record.publish(stolen: 9_000, preempted: true, format: .x64)
      }
    }
    #expect(sample == nil)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .x64, barrier: barrier)
        == ParavirtualStealSample(stolen: 9_000, preempted: true))
  }

  @Test func sbiPublicationInsideTheReadIsAlwaysDetected() {
    let record = StealRecord()
    record.publish(stolen: 10, preempted: true, format: .sbi)
    var firstBarrier = true
    let sample = ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .sbi) {
      if firstBarrier {
        firstBarrier = false
        record.publish(stolen: 20, preempted: false, format: .sbi)
      }
    }
    #expect(sample == nil)
    #expect(
      ParavirtualStealTime.read(UnsafeRawPointer(record.memory), format: .sbi, barrier: barrier)
        == ParavirtualStealSample(stolen: 20, preempted: false))
  }
}

@Suite struct StealTimeAccrualTests {
  @Test func timeBeforeTheAccrualIsNeverChargedIntoIt() {
    var accrual = StealTimeAccrual(stolen: 500)
    // The record already held 500 ns when accounting began; only the delta
    // after that point can be charged.
    #expect(accrual.account(elapsed: 100, stolen: 500) == (ran: 100, stolen: 0))
    #expect(accrual.account(elapsed: 100, stolen: 560) == (ran: 40, stolen: 60))
  }

  @Test func stolenTimeBeyondOneIntervalCarriesExactly() {
    var accrual = StealTimeAccrual()
    // A coarse host publication of 150 stolen ns inside a 100 ns interval
    // charges 100 now and carries 50 into the next intervals.
    #expect(accrual.account(elapsed: 100, stolen: 150) == (ran: 0, stolen: 100))
    #expect(accrual.account(elapsed: 100, stolen: 150) == (ran: 50, stolen: 50))
    #expect(accrual.account(elapsed: 100, stolen: 150) == (ran: 100, stolen: 0))
  }

  @Test func ranAndStolenAlwaysSumToTheElapsedInterval() {
    var accrual = StealTimeAccrual()
    var stolen: UInt64 = 0
    var elapsed: UInt64 = 1
    for step in UInt64(0)..<200 {
      if step % 3 == 0 { stolen &+= step * 7 + 13 }
      let parts = accrual.account(elapsed: elapsed, stolen: stolen)
      #expect(parts.ran + parts.stolen == elapsed)
      elapsed = elapsed &* 3 &+ 1
    }
  }

  @Test func noPublicationChargesNoThread() {
    var accrual = StealTimeAccrual()
    #expect(accrual.ran(elapsed: 1_000_000, stolen: 0) == 1_000_000)
  }
}
