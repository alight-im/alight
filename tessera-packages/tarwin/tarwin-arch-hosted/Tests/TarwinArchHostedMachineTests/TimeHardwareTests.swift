import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Section 17.1's corroboration as tarwin-time does it (`CounterCrossStamp`,
/// `BootCounterRate`), restated so the port is tested against what the time
/// layer asks of the hardware without importing the higher layer.
private struct CrossStamp {
  let before, referenceNanos, after: UInt64
}

/// The second reference extended past its width, as a kernel keeps it.
private struct ReferenceClock {
  let machine: HostedMachine
  let timer: HostedReferenceTimer
  var last: UInt64
  var total: UInt64 = 0

  init?(_ machine: HostedMachine) {
    guard let timer = machine.referenceTimer, let first = machine.readReferenceTimer() else {
      return nil
    }
    self.machine = machine
    self.timer = timer
    last = first
  }

  mutating func stamp() -> CrossStamp? {
    let before = machine.counter()
    guard let now = machine.readReferenceTimer() else { return nil }
    let after = machine.counter()
    let mask = timer.bits == 64 ? UInt64.max : UInt64(1) << UInt64(timer.bits) - 1
    total += (now &- last) & mask
    last = now
    let nanos = UInt64(UInt128(total) * 1_000_000_000 / UInt128(timer.frequency))
    return CrossStamp(before: before, referenceNanos: nanos, after: after)
  }
}

/// Whether both extremes of the interval the counter may have covered agree
/// with the reference, at the frequency firmware reports.
private func corroborates(
  advertised: UInt64, first: CrossStamp, last: CrossStamp, maximumErrorNanos: UInt64
) -> Bool {
  guard last.before > first.after, last.referenceNanos > first.referenceNanos else { return false }
  let interval = last.referenceNanos - first.referenceNanos
  func matches(_ ticks: UInt64) -> Bool {
    let nanos = UInt64(UInt128(ticks) * 1_000_000_000 / UInt128(advertised))
    return (nanos < interval ? interval - nanos : nanos - interval) <= maximumErrorNanos
  }
  return matches(last.before - first.after) && matches(last.after - first.before)
}

final class TimeHardwareTests: XCTestCase {
  private func makeMachine(
    cpus: Int = 1, _ hardware: HostedTimeHardware, domain: HostedResetDomain? = nil
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: cpus, counter: .manual(start: 12_345), resetDomain: domain))
    XCTAssertTrue(machine.installTimeHardware(hardware))
    return machine
  }

  /// Runs the corroboration over a window in which the reference is read
  /// every `step` counter ticks.
  private func corroborate(_ machine: HostedMachine, window: UInt64, step: UInt64) throws -> Bool {
    let advertised = try XCTUnwrap(machine.advertisedCounterFrequency)
    var reference = try XCTUnwrap(ReferenceClock(machine))
    let first = try XCTUnwrap(reference.stamp())
    var last = first
    while last.referenceNanos - first.referenceNanos < window {
      machine.advanceCounter(by: step)
      last = try XCTUnwrap(reference.stamp())
    }
    return corroborates(advertised: advertised, first: first, last: last, maximumErrorNanos: window / 1000)
  }

  func testAMachineWithNothingSaidReportsItsCountersOwnFrequencyAndHasNoReference() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertEqual(machine.advertisedCounterFrequency, machine.counterFrequency)
    XCTAssertNil(machine.referenceTimer)
    XCTAssertNil(machine.readReferenceTimer())
  }

  func testAnHonestFirmwareFrequencyIsCorroboratedByTheSecondReference() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 3_579_545, bits: 24, readTicks: 900))
    let machine = try makeMachine(HostedTimeHardware(reference: timer))
    // The 24-bit timer wraps many times in the window; it is read often
    // enough to follow it.
    XCTAssertTrue(try corroborate(machine, window: 20_000_000_000, step: 1_000_000_000))
  }

  func testAFrequencyFirmwareMisreportsIsNotCorroborated() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 3_579_545, bits: 24, readTicks: 900))
    for wrong in [990_000_000 as UInt64, 1_010_000_000, 24_000_000] {
      let machine = try makeMachine(
        HostedTimeHardware(advertisedCounterFrequency: wrong, reference: timer))
      XCTAssertEqual(machine.advertisedCounterFrequency, wrong)
      XCTAssertFalse(try corroborate(machine, window: 20_000_000_000, step: 1_000_000_000))
    }
    let silent = try makeMachine(HostedTimeHardware(advertisedCounterFrequency: nil, reference: timer))
    XCTAssertNil(silent.advertisedCounterFrequency, "firmware that reports no frequency reports none")
  }

  func testAReferenceWhoseOscillatorIsOffDisagreesByThatMuch() throws {
    let exact = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000_000))
    let fast = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000_000, errorPartsPerBillion: 2_000_000))
    let slow = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000_000, errorPartsPerBillion: -2_000_000))
    func counted(_ timer: HostedReferenceTimer, over ticks: UInt64) throws -> UInt64 {
      let machine = try makeMachine(HostedTimeHardware(reference: timer))
      let first = try XCTUnwrap(machine.readReferenceTimer())
      machine.advanceCounter(by: ticks)
      return try XCTUnwrap(machine.readReferenceTimer()) - first
    }
    let ticks: UInt64 = 100 * 1_000_000_000
    let nominal = try counted(exact, over: ticks)
    XCTAssertEqual(nominal, 100 * exact.frequency)
    // Two parts in a thousand of the nominal count, to the count's resolution.
    let ahead = try counted(fast, over: ticks) - nominal
    let behind = nominal - (try counted(slow, over: ticks))
    XCTAssertLessThanOrEqual(ahead > nominal / 500 ? ahead - nominal / 500 : nominal / 500 - ahead, 1)
    XCTAssertLessThanOrEqual(behind > nominal / 500 ? behind - nominal / 500 : nominal / 500 - behind, 1)
    // Off by that much, it no longer corroborates an honest firmware.
    let machine = try makeMachine(HostedTimeHardware(reference: fast))
    XCTAssertFalse(try corroborate(machine, window: 20_000_000_000, step: 1_000_000_000))
  }

  func testTheReferenceWrapsAtItsWidthAndNeverCountsBackwardsBetweenWraps() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000, bits: 8))
    let machine = try makeMachine(HostedTimeHardware(reference: timer))
    var previous = try XCTUnwrap(machine.readReferenceTimer())
    var wraps = 0
    var total: UInt64 = 0
    // A millisecond a count: read every 10 ms for a second.
    for _ in 0..<100 {
      machine.advanceCounter(by: 10_000_000)
      let now = try XCTUnwrap(machine.readReferenceTimer())
      XCTAssertLessThan(now, 256, "the count has the timer's width")
      if now < previous { wraps += 1 }
      total += (now &- previous) & 0xff
      previous = now
    }
    XCTAssertEqual(total, 1_000, "followed through its wraps, it counted a second")
    XCTAssertEqual(wraps, 3, "a thousand counts pass the eight-bit width three times")
  }

  func testAReadOfTheReferenceTakesItsTimeAndIsBracketedByTheCounter() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000_000_000, readTicks: 700))
    let manual = try makeMachine(HostedTimeHardware(reference: timer))
    let before = manual.counter()
    let count = try XCTUnwrap(manual.readReferenceTimer())
    let after = manual.counter()
    XCTAssertEqual(after - before, 700)
    // At the counter's own rate the count is a counter value.
    XCTAssertTrue((before...after).contains(count))

    let slow = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000_000_000, readTicks: 200_000))
    let host = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertTrue(host.installTimeHardware(HostedTimeHardware(reference: slow)))
    let start = host.counter()
    let sampled = try XCTUnwrap(host.readReferenceTimer())
    let end = host.counter()
    XCTAssertGreaterThanOrEqual(end - start, 200_000)
    XCTAssertTrue((start...end).contains(sampled))
  }

  func testTimeHardwareIsSaidOnceBeforeAnyCPUIsOnline() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 32_768))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertFalse(machine.installTimeHardware(HostedTimeHardware(advertisedCounterFrequency: 0)))
    XCTAssertFalse(
      machine.installTimeHardware(HostedTimeHardware(counterSkew: [0, 0, 1])),
      "a skew for a CPU the machine lacks")
    machine.run(cpu: 1) {
      XCTAssertFalse(machine.installTimeHardware(HostedTimeHardware(reference: timer)))
    }
    XCTAssertNil(machine.referenceTimer)
    XCTAssertTrue(machine.installTimeHardware(HostedTimeHardware(reference: timer)))
    XCTAssertFalse(machine.installTimeHardware(HostedTimeHardware()), "it is said once")
    XCTAssertEqual(machine.referenceTimer, timer)

    XCTAssertNil(HostedReferenceTimer(frequency: 0))
    XCTAssertNil(HostedReferenceTimer(frequency: 1 << 32))
    XCTAssertNil(HostedReferenceTimer(frequency: 1_000, bits: 7))
    XCTAssertNil(HostedReferenceTimer(frequency: 1_000, bits: 65))
    XCTAssertNil(HostedReferenceTimer(frequency: 1_000, errorPartsPerBillion: -1_000_000_000))
    XCTAssertNil(HostedReferenceTimer(frequency: 1_000, readTicks: 1_000_000_001))
  }

  /// tarwin-time's `CounterRendezvous`: a remote read between two local
  /// reads. Counters with one epoch always fall inside the bracket.
  private func rendezvous(_ machine: HostedMachine, local: Int, peer: Int) throws -> Bool {
    let slot = KernelAtomicUInt64(0)
    let taken = KernelAtomicUInt32(0)
    let go = KernelAtomicUInt32(0)
    let thread = try XCTUnwrap(machine.start(cpu: peer) {
      while go.loadSeqCst() == 0 { hostedSpinPause() }
      slot.storeSeqCst(machine.readCounter() ?? 0)
      taken.storeSeqCst(1)
    })
    let inside = machine.run(cpu: local) { () -> Bool in
      let before = machine.readCounter()!
      go.storeSeqCst(1)
      while taken.loadSeqCst() == 0 { hostedSpinPause() }
      let after = machine.readCounter()!
      let remote = slot.loadSeqCst()
      return before <= remote && remote <= after
    }
    thread.join()
    return try XCTUnwrap(inside)
  }

  func testEveryCPUReadsOneCounterUnlessTheMachineWasMadeWithASkew() throws {
    let sound = try XCTUnwrap(HostedMachine(cpuCount: 3))
    XCTAssertNil(sound.readCounter(), "a counter read is a CPU's instruction")
    XCTAssertTrue(try rendezvous(sound, local: 0, peer: 2))
    XCTAssertTrue(try rendezvous(sound, local: 2, peer: 1))

    // CPU 2's counter is an hour ahead of the others.
    let skewed = try XCTUnwrap(HostedMachine(cpuCount: 3))
    XCTAssertTrue(
      skewed.installTimeHardware(HostedTimeHardware(counterSkew: [0, 0, 3_600_000_000_000])))
    XCTAssertTrue(try rendezvous(skewed, local: 0, peer: 1))
    XCTAssertFalse(try rendezvous(skewed, local: 0, peer: 2), "the peer's read is outside the bracket")
    XCTAssertFalse(try rendezvous(skewed, local: 2, peer: 0))

    let manual = try makeMachine(cpus: 2, HostedTimeHardware(counterSkew: [0, 500]))
    manual.run(cpu: 0) { XCTAssertEqual(manual.readCounter(), manual.counter()) }
    manual.run(cpu: 1) {
      XCTAssertEqual(manual.readCounter(), manual.counter() + 500)
      // The comparator runs on the machine's counter, not on the skewed read.
      let fired = KernelAtomicUInt32(0)
      manual.setInterruptHandler { if $0.source == .timer { fired.storeSeqCst(1) } }
      manual.restoreInterrupts(0)
      manual.armDeadline(manual.counter() + 400)
      manual.advanceCounter(by: 399)
      manual.pollInterrupts()
      XCTAssertEqual(fired.loadSeqCst(), 0)
      manual.advanceCounter(by: 1)
      manual.pollInterrupts()
      XCTAssertEqual(fired.loadSeqCst(), 1)
    }
  }

  func testTheRealTimeClockCountsSecondsFromWhatItWasSetTo() throws {
    let machine = try makeMachine(HostedTimeHardware())
    XCTAssertNil(machine.readRealTimeClock(), "a clock never set has no time")
    machine.advanceCounter(by: 5_000_000_000)
    XCTAssertNil(machine.readRealTimeClock())
    XCTAssertTrue(machine.setRealTimeClock(seconds: 1_800_000_000))
    XCTAssertEqual(machine.readRealTimeClock(), 1_800_000_000)
    machine.advanceCounter(by: 999_999_999)
    XCTAssertEqual(machine.readRealTimeClock(), 1_800_000_000, "it reads whole seconds")
    machine.advanceCounter(by: 1)
    XCTAssertEqual(machine.readRealTimeClock(), 1_800_000_001)
    machine.advanceCounter(by: 86_400 * 1_000_000_000)
    XCTAssertEqual(machine.readRealTimeClock(), 1_800_086_401)
    // Setting it starts a second.
    machine.advanceCounter(by: 600_000_000)
    XCTAssertTrue(machine.setRealTimeClock(seconds: 50))
    machine.advanceCounter(by: 600_000_000)
    XCTAssertEqual(machine.readRealTimeClock(), 50)
    machine.advanceCounter(by: 400_000_000)
    XCTAssertEqual(machine.readRealTimeClock(), 51)
    XCTAssertFalse(machine.setRealTimeClock(seconds: .max), "a time the clock cannot hold")
    XCTAssertEqual(machine.readRealTimeClock(), 51)
  }

  func testTheRealTimeClockCountsThroughResetsAndTimeSpentOff() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 4096))
    XCTAssertTrue(domain.passTime(seconds: 10), "an unset clock stays unset")
    let first = try makeMachine(HostedTimeHardware(), domain: domain)
    XCTAssertNil(first.readRealTimeClock())
    XCTAssertTrue(first.setRealTimeClock(seconds: 1_000))
    first.advanceCounter(by: 30_500_000_000)
    XCTAssertFalse(domain.passTime(seconds: 1), "the system is not off while a machine runs")
    XCTAssertTrue(first.run(cpu: 0) { first.reset(.warm) } ?? false)
    XCTAssertNil(first.readRealTimeClock(), "a machine that has reset reads nothing")
    XCTAssertFalse(first.setRealTimeClock(seconds: 7))

    // The next boot's counter starts somewhere else entirely.
    let second = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 9), resetDomain: domain))
    XCTAssertEqual(second.readRealTimeClock(), 1_030)
    second.advanceCounter(by: 500_000_000)
    XCTAssertEqual(second.readRealTimeClock(), 1_031, "the part of a second before the reset counts")
    XCTAssertNil(first.readRealTimeClock(), "the earlier machine still reads nothing")
    XCTAssertTrue(second.run(cpu: 0) { second.reset(.cold) } ?? false)
    XCTAssertTrue(domain.reservedRegion.allSatisfy { $0 == 0 })

    // A week on the shelf.
    XCTAssertTrue(domain.passTime(seconds: 7 * 86_400))
    XCTAssertFalse(domain.passTime(seconds: .max))
    let third = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    XCTAssertEqual(third.readRealTimeClock(), 1_031 + 7 * 86_400, "a power cycle keeps the clock")
  }

  func testTheRealTimeClockCountsThroughASoftRebootAndAMachineThatGoesAway() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let first = try makeMachine(HostedTimeHardware(), domain: domain)
    XCTAssertTrue(first.setRealTimeClock(seconds: 2_000))
    first.advanceCounter(by: 4_000_000_000)
    first.run(cpu: 0) {
      XCTAssertNil(first.enterKernel(blockAddress: 0x8000, quiesceStarted: first.counter()))
    }
    XCTAssertNil(first.readRealTimeClock())
    do {
      let second = try XCTUnwrap(
        HostedMachine(cpuCount: 1, counter: .manual(start: 77), resetDomain: domain))
      XCTAssertEqual(second.readRealTimeClock(), 2_004)
      second.advanceCounter(by: 6_000_000_000)
    }
    let third = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 1), resetDomain: domain))
    XCTAssertEqual(third.readRealTimeClock(), 2_010)
  }

  func testOnTheHostsClockTheRealTimeClockKeepsCountingBetweenMachines() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    do {
      let first = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
      XCTAssertTrue(first.setRealTimeClock(seconds: 500))
      XCTAssertTrue(first.run(cpu: 0) { first.reset(.warm) } ?? false)
    }
    let reset = hostMonotonicNanos()
    usleep(1_100_000)
    let second = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    let read = try XCTUnwrap(second.readRealTimeClock())
    let elapsed = (hostMonotonicNanos() - reset) / 1_000_000_000
    XCTAssertGreaterThanOrEqual(read, 501, "the time between the machines counted")
    XCTAssertLessThanOrEqual(read, 501 + elapsed)
  }

  func testTheRealTimeClockCountsThroughSystemSuspend() throws {
    let machine = try makeMachine(HostedTimeHardware())
    XCTAssertTrue(machine.setRealTimeClock(seconds: 100))
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: 1_000_000_000))
      XCTAssertTrue(machine.enterMemorySelfRefresh())
      machine.advanceCounter(by: 3_600 * 1_000_000_000)
      XCTAssertTrue(machine.exitMemorySelfRefresh())
      XCTAssertTrue(machine.resumeSecondaryCPUs())
    }
    XCTAssertEqual(machine.readRealTimeClock(), 3_700)
  }
}
