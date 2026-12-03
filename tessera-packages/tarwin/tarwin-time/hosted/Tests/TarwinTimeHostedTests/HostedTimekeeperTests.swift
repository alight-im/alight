import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinTime
import TarwinTimeHosted
import XCTest

private let clockResource: UInt64 = 0x436c_6f63_6b
private let powerResource: UInt64 = 0x506f_7765_72
private let second: UInt64 = 1_000_000_000

final class HostedTimekeeperTests: XCTestCase {
  private func makeMachine(
    cpus: Int = 1, _ hardware: HostedTimeHardware? = nil, domain: HostedResetDomain? = nil
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: cpus, counter: .manual(start: 12_345), resetDomain: domain))
    if let hardware { XCTAssertTrue(machine.installTimeHardware(hardware)) }
    return machine
  }

  /// Boots the clocks on CPU 0 of a machine whose counter moves only when
  /// the calibration waits.
  private func boot(_ machine: HostedMachine) -> Result<HostedTimekeeper, HostedTimeFailure> {
    machine.run(cpu: 0) {
      Result { () throws(HostedTimeFailure) in
        try HostedTimekeeper(
          boot: machine, clockResource: clockResource, powerResource: powerResource,
          wait: { machine.advanceCounter(by: $0) })
      }
    } ?? .failure(.notOnCPU)
  }

  private func failure(_ result: Result<HostedTimekeeper, HostedTimeFailure>) -> HostedTimeFailure? {
    if case .failure(let failure) = result { return failure }
    return nil
  }

  // MARK: Calibration

  func testAnHonestFrequencyIsCorroboratedAndTheClocksCountTheCounter() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 3_579_545, bits: 24, readTicks: 900))
    let machine = try makeMachine(HostedTimeHardware(reference: timer))
    let keeper = try boot(machine).get()
    XCTAssertEqual(keeper.frequency, machine.counterFrequency)
    machine.run(cpu: 0) {
      let first = keeper.now()
      machine.advanceCounter(by: 3 * second)
      let later = keeper.now()
      XCTAssertEqual(first?.monotonic, 0, "Monotonic starts where the clocks were booted")
      XCTAssertEqual(later?.monotonic, 3 * second)
      XCTAssertEqual(later?.boot, later?.monotonic)
      XCTAssertNil(later?.utc, "nothing but the time service gives the kernel a wall time")
    }
  }

  func testAMisreportedFrequencyIsRefusedWhereTheMachineHasASecondReference() throws {
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 3_579_545, bits: 24, readTicks: 900))
    for wrong in [990_000_000 as UInt64, 1_010_000_000, 24_000_000, 4_000_000_000] {
      let machine = try makeMachine(
        HostedTimeHardware(advertisedCounterFrequency: wrong, reference: timer))
      XCTAssertEqual(failure(boot(machine)), .notCorroborated, "reported \(wrong) Hz")
    }
    // With no second reference the report is all there is.
    let alone = try makeMachine(HostedTimeHardware(advertisedCounterFrequency: 990_000_000))
    XCTAssertEqual(try boot(alone).get().frequency, 990_000_000)
  }

  func testAMachineWhoseFirmwareReportsNoFrequencyIsMeasuredAgainstItsSecondReference() throws {
    // Nothing reported and nothing to measure against: no clock.
    let alone = try makeMachine(HostedTimeHardware(advertisedCounterFrequency: nil))
    XCTAssertEqual(failure(boot(alone)), .noReportedFrequency)

    // With a second reference the counter is measured against it, and the
    // clocks then count the counter as closely as the reference allowed.
    let policy = HostedCalibrationPolicy()
    for error in [0 as Int64, 200_000, -200_000] {
      let timer = try XCTUnwrap(
        HostedReferenceTimer(frequency: 3_579_545, bits: 24, errorPartsPerBillion: error, readTicks: 900))
      let machine = try makeMachine(
        HostedTimeHardware(advertisedCounterFrequency: nil, reference: timer))
      let found = try XCTUnwrap(
        machine.run(cpu: 0) { machine.bootCounter(wait: { machine.advanceCounter(by: $0) }) }
      ).get()
      guard case .measured = found.evidence else { return XCTFail("\(found.evidence)") }
      let truth = machine.counterFrequency
      let off = (found.frequency > truth ? found.frequency - truth : truth - found.frequency)
      XCTAssertLessThanOrEqual(
        off * 1_000_000 / truth, policy.tolerancePPM + UInt64(error.magnitude) / 1_000,
        "reference off by \(error) ppb")
      let keeper = try boot(machine).get()
      machine.run(cpu: 0) {
        let first = keeper.now()
        machine.advanceCounter(by: 100 * second)
        let passed = (keeper.now()?.monotonic ?? 0) - (first?.monotonic ?? 0)
        let wrong = passed > 100 * second ? passed - 100 * second : 100 * second - passed
        XCTAssertLessThanOrEqual(wrong, 100 * second / 1_000_000 * (policy.tolerancePPM + 200))
      }
    }
  }

  func testAReferenceWithinToleranceCorroboratesAndOneFarOffDoesNot() throws {
    let policy = HostedCalibrationPolicy()
    let inside = Int64(policy.tolerancePPM) * 1_000 / 2
    let outside = Int64(policy.tolerancePPM) * 1_000 * 4
    for (error, accepted) in [(inside, true), (-inside, true), (outside, false), (-outside, false)] {
      let timer = try XCTUnwrap(
        HostedReferenceTimer(frequency: 1_000_000, bits: 32, errorPartsPerBillion: error))
      let machine = try makeMachine(HostedTimeHardware(reference: timer))
      XCTAssertEqual(failure(boot(machine)) == nil, accepted, "reference off by \(error) ppb")
    }
  }

  func testTheCalibrationReadsABoundedNumberOfTimesWhateverTheCounterDoes() throws {
    // A reference that wraps every 256 ms and a wait that never moves the
    // counter: the comparison ends by its own bound and refuses.
    let timer = try XCTUnwrap(HostedReferenceTimer(frequency: 1_000, bits: 8))
    let machine = try makeMachine(HostedTimeHardware(reference: timer))
    var waits = 0
    let result = machine.run(cpu: 0) {
      machine.bootCounterFrequency(wait: { _ in waits += 1 })
    }
    XCTAssertEqual(result, .failure(.notCorroborated))
    XCTAssertGreaterThan(waits, 0)
    // Followed properly, the same narrow reference corroborates.
    let followed = try makeMachine(HostedTimeHardware(reference: timer))
    XCTAssertNil(failure(boot(followed)))
  }

  func testCalibrationOffACPUIsRefused() throws {
    let machine = try makeMachine()
    XCTAssertEqual(machine.bootCounterFrequency(wait: { _ in }), .failure(.notOnCPU))
  }

  // MARK: UTC

  func testOnlyTheClockResourceSetsUTCAndTheTimeServiceStartsItFromTheRealTimeClock() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.setRealTimeClock(seconds: 1_800_000_000))
      machine.advanceCounter(by: 7 * second)
      // The time service: reads the real-time clock and steps UTC at boot.
      let wall = machine.readRealTimeClock().map { $0 * second }
      XCTAssertEqual(wall, 1_800_000_007 * second)
      XCTAssertFalse(keeper.update(.stepUTC(wall!), authorizedBy: powerResource))
      XCTAssertFalse(keeper.update(.stepUTC(wall!), authorizedBy: 0))
      XCTAssertNil(keeper.now()?.utc)
      var replanned: UInt64?
      XCTAssertTrue(
        keeper.update(.stepUTC(wall!), authorizedBy: clockResource) { clocks, counter in
          replanned = clocks.read(counter: counter)?.utc
        })
      XCTAssertEqual(replanned, wall, "replanning sees the clocks the page shows")
      XCTAssertEqual(keeper.now()?.utc, wall)
      machine.advanceCounter(by: 2 * second)
      XCTAssertEqual(keeper.now()?.utc, wall! + 2 * second)
      // The sleep transitions are not the time service's to make.
      XCTAssertFalse(keeper.update(.suspend, authorizedBy: clockResource))
      XCTAssertFalse(keeper.update(.suspend, authorizedBy: powerResource))
      XCTAssertNotNil(keeper.now())
    }
  }

  func testASlewMovesUTCGraduallyAndNeverBackwards() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      XCTAssertTrue(keeper.update(.stepUTC(1_000 * second), authorizedBy: clockResource))
      XCTAssertTrue(keeper.update(.slewUTC(-1_000_000), authorizedBy: clockResource))
      var last = keeper.now()!.utc!
      var lost: UInt64 = 0
      for _ in 0..<50 {
        machine.advanceCounter(by: second / 10)
        let utc = keeper.now()!.utc!
        XCTAssertGreaterThan(utc, last)
        let taken = second / 10 - (utc - last)
        // Section 17.1: slewed at no more than 500 ppm.
        XCTAssertLessThanOrEqual(taken, second / 10 / 1_000_000 * 500)
        lost += taken
        last = utc
      }
      XCTAssertGreaterThan(lost, 0)
      XCTAssertLessThanOrEqual(lost, 1_000_000)
      machine.advanceCounter(by: 3_600 * second)
      XCTAssertEqual(keeper.now()!.utc!, 1_000 * second + 3_605 * second - 1_000_000)
    }
  }

  // MARK: Sleep

  func testASystemSleepStopsMonotonicAndNotBootOrUTC() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      XCTAssertTrue(keeper.update(.stepUTC(500 * second), authorizedBy: clockResource))
      machine.advanceCounter(by: second)
      let before = keeper.now()!
      var readAsleep = true
      var tablesTold: UInt64?
      let slept = keeper.sleep(
        authorizedBy: powerResource,
        park: {
          readAsleep = keeper.now() != nil
          // The suspending CPU's deepest idle, ended by the wake alarm five
          // seconds on; the alarm's interrupt stays masked and is withdrawn.
          let prior = machine.maskInterrupts()
          machine.armWakeAlarm(machine.counter() + 5 * second, target: 0)
          let host = Thread { machine.advanceCounter(by: 5 * second) }
          host.start()
          machine.waitForWake()
          machine.cancelWakeAlarm()
          machine.restoreInterrupts(prior)
        },
        afterWake: { _, ns in tablesTold = ns })
      XCTAssertEqual(slept, 5 * second)
      XCTAssertEqual(tablesTold, 5 * second)
      XCTAssertFalse(readAsleep, "no clock is read while the system sleeps")
      let after = keeper.now()!
      XCTAssertEqual(after.monotonic, before.monotonic)
      XCTAssertEqual(after.boot, before.boot + 5 * second)
      XCTAssertEqual(after.utc, before.utc! + 5 * second)
      // Awake again, all three count together.
      machine.advanceCounter(by: second)
      let later = keeper.now()!
      XCTAssertEqual(later.monotonic, before.monotonic + second)
      XCTAssertEqual(later.boot, before.boot + 6 * second)
    }
  }

  func testOnlyThePowerResourcePutsTheClocksToSleep() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      var parked = false
      XCTAssertNil(keeper.sleep(authorizedBy: clockResource, park: { parked = true }))
      XCTAssertFalse(parked)
      XCTAssertNotNil(keeper.now())
      // A sleep begun inside a sleep is refused and leaves the outer one whole.
      var inner: UInt64?? = nil
      let outer = keeper.sleep(
        authorizedBy: powerResource,
        park: {
          machine.advanceCounter(by: second)
          inner = .some(keeper.sleep(authorizedBy: powerResource, park: { parked = true }))
        })
      XCTAssertEqual(inner, .some(nil))
      XCTAssertFalse(parked)
      XCTAssertEqual(outer, second)
      XCTAssertEqual(keeper.now()?.monotonic, 0)
    }
  }

  func testASleepIsPlannedToEndAtAWakeTimerOnTheBootClock() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      machine.advanceCounter(by: second)
      guard let now = keeper.now() else { return XCTFail("no clock") }
      var slots = Array(repeating: TimerSlot(), count: 8)
      slots.withUnsafeMutableBufferPointer { storage in
        guard
          var timers = unsafe OneShotTimers(
            storage: storage, identity: 1, domain: .boot, wakesSystem: true)
        else { return XCTFail("no timer table") }
        let deadline = now.boot + 30 * second
        XCTAssertNotNil(
          timers.arm(deadline: deadline, at: now, tolerance: .strict, cookie: 1, wakeSource: true))
        let plan = keeper.withClocks { clocks, counter in
          timers.nextWake(clock: clocks, counter: counter, preparingSleep: true)
        }
        XCTAssertEqual(plan, .atBoot(deadline))
        // The sleep ends at the alarm set for it; the timer is due on waking.
        let alarm = keeper.withClocks { clocks, counter in
          clocks.compareValue(forBoot: deadline, counter: counter)
        }
        guard let alarm, let ticks = alarm else { return XCTFail("no compare value") }
        let slept = keeper.sleep(
          authorizedBy: powerResource,
          park: { machine.advanceCounter(by: ticks - machine.counter()) })
        XCTAssertEqual(slept, 30 * second)
        XCTAssertEqual(keeper.now()?.boot, deadline)
        XCTAssertEqual(keeper.now()?.monotonic, now.monotonic)
      }
    }
  }

  // MARK: The counter's epoch

  /// Runs the check between CPU 0, which asks, and CPU 1, which answers.
  /// The manual counter moves a tick at each look of the asking CPU.
  private func epochVerdict(skew: [UInt64]) throws -> CounterEpochVerdict {
    let machine = try makeMachine(cpus: 2, HostedTimeHardware(counterSkew: skew))
    let keeper = try boot(machine).get()
    let done = Atomic<Bool>(false)
    let peer = try XCTUnwrap(
      machine.start(cpu: 1) {
        keeper.answerCounterCheck(waiting: { !done.load(ordering: .acquiring) })
      })
    let verdict = machine.run(cpu: 0) {
      var looks = 0
      return keeper.checkPeerCounter(waiting: {
        machine.advanceCounter(by: 1)
        looks += 1
        return looks < 200_000_000
      })
    }
    done.store(true, ordering: .releasing)
    peer.join()
    return try XCTUnwrap(verdict)
  }

  func testCPUsThatReadOneCounterShareItsEpoch() throws {
    XCTAssertEqual(try epochVerdict(skew: []), .common)
  }

  func testACPUWhoseCounterIsAheadOrBehindIsFound() throws {
    XCTAssertEqual(try epochVerdict(skew: [0, second]), .outsideBracket)
    // The asking CPU ahead is the answering CPU behind.
    XCTAssertEqual(try epochVerdict(skew: [second, 0]), .outsideBracket)
  }

  func testACPUThatNeverAnswersIsReported() throws {
    let machine = try makeMachine(cpus: 2)
    let keeper = try boot(machine).get()
    let verdict = machine.run(cpu: 0) {
      var looks = 0
      return keeper.checkPeerCounter(waiting: {
        looks += 1
        return looks < 1_000
      })
    }
    XCTAssertEqual(verdict, .noAnswer)
  }

  // MARK: Cost

  /// A clock read takes no lock and no call: the page's words and one
  /// counter read, whatever else the machine does.
  func testClockReadBenchmark() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      XCTAssertTrue(keeper.update(.stepUTC(500 * second), authorizedBy: clockResource))
      var sum: UInt64 = 0
      measure {
        for _ in 0..<100_000 { sum &+= keeper.now()?.utc ?? 0 }
      }
      XCTAssertNotEqual(sum, 0)
    }
  }

  /// A change of the clocks costs the same however many were made before.
  func testClockUpdateBenchmark() throws {
    let machine = try makeMachine()
    let keeper = try boot(machine).get()
    machine.run(cpu: 0) {
      XCTAssertTrue(keeper.update(.stepUTC(500 * second), authorizedBy: clockResource))
      measure {
        for step in 0..<50_000 {
          machine.advanceCounter(by: 1_000)
          XCTAssertTrue(
            keeper.update(.slewUTC(step % 2 == 0 ? 1_000 : -1_000), authorizedBy: clockResource))
        }
      }
    }
  }
}
