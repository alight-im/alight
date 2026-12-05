import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import TarwinPowerHostedClocks
import TarwinTime
import TarwinTimeHosted
import XCTest

// The kernel's suspend path over the hosted machine with the kernel's own
// clocks: the timekeeper's time page is the Boot clock, the timer tables
// are part of the admission, and a sleep stops Monotonic and not Boot.

private let clockResource: UInt64 = 0x436c_6f63_6b
private let powerResource: UInt64 = 0x506f_7765_72
private let second: UInt64 = 1_000_000_000
private let millisecond: UInt64 = 1_000_000

private final class Counter: Sendable {
  private let value = Atomic<UInt64>(0)
  func add() { value.wrappingAdd(1, ordering: .relaxed) }
  var total: UInt64 { value.load(ordering: .relaxed) }
}

private struct Plane: HostedDevicePower {
  var down: [Int] = []
  var suspends = 0
  var resumes = 0
  mutating func suspendDevice(_ node: Int) -> Bool {
    down.append(node)
    suspends += 1
    return true
  }
  mutating func resumeDevice(_ node: Int) -> Bool {
    down.removeAll { $0 == node }
    resumes += 1
    return true
  }
}

/// The kernel's timer tables: one queue of kernel timers on the Boot clock
/// and the two words a table of timer objects publishes.
private struct Tables: HostedSleepTimerTables, ~Copyable {
  var queue: OneShotTimers
  var objectWakeBoot: UInt64?
  var monotonicWakeSources = 0
  /// Every sleep the tables were told of, with Monotonic as the resumed
  /// clocks read it at that moment.
  var told: [UInt64] = []

  mutating func include(
    in owed: inout SystemSleepTimers, clocks: SystemClocks, counter: UInt64, now: SystemTime
  ) {
    owed.include(queue, clock: clocks, counter: counter)
    owed.includeTimerObjects(
      nextWakeBoot: objectWakeBoot, monotonicWakeSources: monotonicWakeSources, at: now)
  }
  mutating func systemSlept(for nanoseconds: UInt64, clocks: SystemClocks) {
    told.append(nanoseconds)
  }
}

private struct NoPlatform: Error {}
private typealias Platform = HostedClockedSuspendPlatform<Plane, Tables>

private struct Rig {
  let machine: HostedMachine
  let keeper: HostedTimekeeper
  let wake: HostedWakeSources
  let work: Counter
}

/// Brings up a machine whose CPUs other than 0 do counted work, boots the
/// clocks on CPU 0 and runs `body` there with interrupts unmasked and a
/// three-device plane (0 depends on 1, 1 on 2).
private func withMachine<Result>(
  cpus: Int = 2, resource: UInt64 = powerResource, timerCapacity: Int = 8,
  _ body: (inout SystemSleep, inout WakeLocks, inout WakeAlarms, inout Platform, Rig) throws
    -> Result
) throws -> Result {
  let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: 2))
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
  let wake = try XCTUnwrap(
    HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [0]))
  machine.setInterruptHandler { interrupt in
    wake.interrupt(interrupt)
    if case .line(let line) = interrupt.source {
      _ = machine.completeLine(line, sequence: interrupt.sequence)
    }
  }
  for line in 0..<2 { XCTAssertTrue(machine.enableLine(line, target: 0)) }
  let keeper = try XCTUnwrap(
    machine.run(cpu: 0) {
      try? HostedTimekeeper(
        boot: machine, clockResource: clockResource, powerResource: powerResource)
    } ?? nil)

  let work = Counter()
  let done = Counter()
  let running = Counter()
  let threads = try (1..<cpus).map { index in
    try XCTUnwrap(
      machine.start(cpu: index) {
        machine.restoreInterrupts(0)
        running.add()
        while done.total == 0 {
          work.add()
          usleep(100)
          machine.pollInterrupts()
        }
      })
  }
  while running.total < UInt64(cpus - 1) { usleep(100) }
  defer {
    done.add()
    threads.forEach { $0.join() }
  }

  let dependencies = [
    PowerEdge(dependent: 0, provider: 1), PowerEdge(dependent: 1, provider: 2),
  ]
  var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: 3, edges: 2)!)
  var order = [Int](repeating: 0, count: 3)
  var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 4)
  var lockSlots = [WakeLockSlot](repeating: WakeLockSlot(), count: 4)
  var buckets = [Int](repeating: -1, count: 4)
  var timerSlots = [TarwinTime.TimerSlot](repeating: TarwinTime.TimerSlot(), count: timerCapacity)
  let rig = Rig(machine: machine, keeper: keeper, wake: wake, work: work)
  return try dependencies.withUnsafeBufferPointer { edges in
    try scratch.withUnsafeMutableBufferPointer { scratch in
      try order.withUnsafeMutableBufferPointer { order in
        try alarmSlots.withUnsafeMutableBufferPointer { alarmSlots in
          try lockSlots.withUnsafeMutableBufferPointer { lockSlots in
            try buckets.withUnsafeMutableBufferPointer { buckets in
              try timerSlots.withUnsafeMutableBufferPointer { timerSlots in
                var sleep = SystemSleep(
                  nodes: 3, dependencies: edges, scratch: scratch, order: order,
                  gate: UnsafePointer(gate), connectedStandbySupported: true)!
                var alarms = WakeAlarms(slots: alarmSlots)!
                var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)!
                let queue = OneShotTimers(
                  storage: timerSlots, identity: 1, domain: .boot, wakesSystem: true)!
                guard
                  var platform = Platform(
                    base: HostedSuspendPlatform(
                      wake: wake, gate: UnsafePointer(gate), devices: Plane(),
                      parkBound: 20 * second),
                    keeper: keeper, powerResource: resource, timers: Tables(queue: queue))
                else { throw NoPlatform() }
                return try XCTUnwrap(
                  try machine.run(cpu: 0) {
                    machine.restoreInterrupts(0)
                    return try body(&sleep, &locks, &alarms, &platform, rig)
                  })
              }
            }
          }
        }
      }
    }
  }
}

/// One suspend as the kernel runs it: admitted against the platform's
/// tables and clock, then carried by the platform.
private func suspendOnce(
  _ sleep: inout SystemSleep, _ locks: inout WakeLocks, _ alarms: inout WakeAlarms,
  _ platform: inout Platform
) -> (SleepAdmission, SuspendResult?) {
  let admission = sleep.admit(
    .suspendToIdle, on: &platform, locks: &locks, alarms: alarms, expired: { _ in })
  guard case .admitted(let token) = admission else { return (admission, nil) }
  var result = sleep.suspend(token, on: &platform)
  while result == .recovering { result = sleep.recover(on: &platform) }
  return (admission, result)
}

final class ClockedSuspendTests: XCTestCase {
  func testASleepStopsMonotonicAndNotBootAndTheTablesAreToldTheSame() throws {
    try withMachine(cpus: 3) { sleep, locks, alarms, platform, rig in
      let before = try XCTUnwrap(rig.keeper.now())
      let alarm = alarms.schedule(
        process: 9, port: 4, key: 0, deadline: before.boot + 300 * millisecond, tolerance: 0)
      XCTAssertNotEqual(alarm, 0)
      let (_, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.wake(.timer)))
      let after = try XCTUnwrap(rig.keeper.now())

      guard case .slept(let slept)? = platform.lastPark else {
        return XCTFail("the clocks did not sleep: \(String(describing: platform.lastPark))")
      }
      XCTAssertEqual(platform.timers.told, [slept], "the tables hear what the clocks were given")
      XCTAssertEqual(platform.totalSlept, slept)
      XCTAssertGreaterThanOrEqual(after.boot, before.boot + 300 * millisecond)
      // Boot counted the sleep and Monotonic did not: they started equal.
      XCTAssertEqual(before.boot - before.monotonic, 0)
      XCTAssertEqual(after.boot - after.monotonic, slept)
      // The devices were going down and coming back while the clocks ran,
      // so the idle is most of the interval and not all of it.
      XCTAssertGreaterThan(slept, 150 * millisecond)
      XCTAssertLessThan(after.monotonic - before.monotonic, after.boot - before.boot)
      XCTAssertEqual(rig.machine.suspendPhase, .running)
      XCTAssertTrue(platform.base.devices.down.isEmpty)
      XCTAssertEqual(platform.base.devices.suspends, 3)
      // The other CPUs work again, on clocks that run.
      let work = rig.work.total
      while rig.work.total == work { usleep(100) }
      usleep(2_000)
      XCTAssertGreaterThan(try XCTUnwrap(rig.keeper.now()).monotonic, after.monotonic)
    }
  }

  func testAKernelWakeTimerEndsTheSleepWithNoPowerAlarm() throws {
    try withMachine { sleep, locks, alarms, platform, rig in
      let before = try XCTUnwrap(rig.keeper.now())
      // A wake source 200 ms on, and a timer that is none 20 ms on.
      XCTAssertNotNil(
        platform.timers.queue.arm(
          deadline: before.boot + 200 * millisecond, at: before, tolerance: .strict, cookie: 1,
          wakeSource: true))
      XCTAssertNotNil(
        platform.timers.queue.arm(
          deadline: before.boot + 20 * millisecond, at: before, tolerance: .strict, cookie: 2))
      let (_, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.wake(.timer)))
      let after = try XCTUnwrap(rig.keeper.now())
      XCTAssertGreaterThanOrEqual(
        after.boot, before.boot + 200 * millisecond,
        "the timer that is no wake source did not end the sleep")
      // Both are due once the system is awake, the deferred one late.
      var due: [UInt64] = []
      while let cookie = platform.timers.queue.takeDue(at: after) { due.append(cookie) }
      XCTAssertEqual(due.sorted(), [1, 2])
    }
  }

  func testATimerObjectTableDecidesTheWakeAsAQueueDoes() throws {
    try withMachine { sleep, locks, alarms, platform, rig in
      let before = try XCTUnwrap(rig.keeper.now())
      // Further off than the table's wake: a power alarm and a queue timer.
      XCTAssertNotEqual(
        alarms.schedule(
          process: 9, port: 4, key: 0, deadline: before.boot + 60 * second, tolerance: 0), 0)
      XCTAssertNotNil(
        platform.timers.queue.arm(
          deadline: before.boot + 90 * second, at: before, tolerance: .strict, cookie: 1,
          wakeSource: true))
      platform.timers.objectWakeBoot = before.boot + 150 * millisecond
      let (_, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.wake(.timer)))
      let after = try XCTUnwrap(rig.keeper.now())
      XCTAssertGreaterThanOrEqual(after.boot, before.boot + 150 * millisecond)
      XCTAssertLessThan(after.boot, before.boot + 60 * second, "the nearest wake ended it")
    }
  }

  func testTablesThatCannotBeSleptThroughBlockTheAdmission() throws {
    try withMachine { sleep, locks, alarms, platform, rig in
      // A wake source on Monotonic: its clock stops for the sleep.
      platform.timers.monotonicWakeSources = 1
      var (admission, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(admission, .blocked)
      XCTAssertNil(result)
      platform.timers.monotonicWakeSources = 0

      // A wake whose window has ended is owed now: it fires first.
      let now = try XCTUnwrap(rig.keeper.now())
      platform.timers.objectWakeBoot = now.boot
      (admission, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(admission, .blocked)
      XCTAssertNil(platform.lastPark, "nothing was parked and the clocks never stopped")
      XCTAssertEqual(platform.base.devices.suspends, 0)

      // Once the table has fired it, the sleep is entered.
      platform.timers.objectWakeBoot = try XCTUnwrap(rig.keeper.now()).boot + 50 * millisecond
      (admission, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.wake(.timer)))
    }
  }

  func testAnotherWakeSourceEndsTheSleepAndTheClocksCountOnlyTheSleep() throws {
    try withMachine { sleep, locks, alarms, platform, rig in
      let machine = rig.machine
      let before = try XCTUnwrap(rig.keeper.now())
      XCTAssertNotEqual(
        alarms.schedule(
          process: 9, port: 4, key: 0, deadline: before.boot + 60 * second, tolerance: 0), 0)
      let host = Thread {
        while machine.suspendPhase != .selfRefresh { usleep(100) }
        usleep(50_000)
        machine.raiseLine(0)
      }
      host.start()
      let (_, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.wake(.interrupt)))
      let after = try XCTUnwrap(rig.keeper.now())
      guard case .slept(let slept)? = platform.lastPark else { return XCTFail("not slept") }
      XCTAssertGreaterThanOrEqual(slept, 50 * millisecond)
      XCTAssertLessThan(slept, 60 * second)
      XCTAssertEqual(after.boot - after.monotonic, slept)
    }
  }

  func testWithoutThePowerResourceTheMachineDoesNotIdleAndComesBackWhole() throws {
    try withMachine(resource: clockResource) { sleep, locks, alarms, platform, rig in
      let before = try XCTUnwrap(rig.keeper.now())
      XCTAssertNotEqual(
        alarms.schedule(
          process: 9, port: 4, key: 0, deadline: before.boot + 60 * second, tolerance: 0), 0)
      let (_, result) = suspendOnce(&sleep, &locks, &alarms, &platform)
      XCTAssertEqual(result, .finished(.platformReturned))
      XCTAssertEqual(platform.lastPark, .clocksRefused)
      let after = try XCTUnwrap(rig.keeper.now(), "the clocks still run")
      XCTAssertLessThan(after.boot, before.boot + 60 * second)
      XCTAssertEqual(after.boot, after.monotonic)
      XCTAssertTrue(platform.timers.told.isEmpty)
      XCTAssertEqual(rig.machine.suspendPhase, .running)
      XCTAssertEqual(rig.machine.parkedCPUCount, 0)
      XCTAssertTrue(platform.base.devices.down.isEmpty)
      XCTAssertEqual(platform.base.devices.suspends, platform.base.devices.resumes)
    }
  }

  func testATimekeeperOfAnotherMachineIsRefused() throws {
    try withMachine { _, _, _, platform, rig in
      let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
      gate.initialize(to: WakeGate())
      defer {
        gate.deinitialize(count: 1)
        gate.deallocate()
      }
      let wake = try XCTUnwrap(HostedWakeSources(machine: other, gate: UnsafePointer(gate)))
      let made = HostedClockedSuspendPlatform(
        base: HostedSuspendPlatform(wake: wake, gate: UnsafePointer(gate), devices: Plane()),
        keeper: rig.keeper, powerResource: powerResource, timers: NoSleepTimerTables())
      XCTAssertTrue(made == nil)
    }
  }

  /// The Power suite's cycles (§34.1) on the kernel's clocks: every wake
  /// alarm is a Boot instant converted by the published clocks.
  func testTheSuiteCyclesRunOnTheKernelClocks() throws {
    try withMachine(cpus: 4) { sleep, locks, alarms, platform, rig in
      var state = SystemPowerStateMachine(
        bootNow: platform.bootNow(),
        standby: StandbyPolicy(maintenanceBudget: millisecond, spuriousLimit: 2))
      let plan = try XCTUnwrap(
        SuspendCyclePlan(
          mode: .suspendToIdle, cycles: 100, sleepInterval: 2 * millisecond, tolerance: 0,
          resumeBound: 5 * second, recoveryAttempts: 3))
      let before = try XCTUnwrap(rig.keeper.now())
      let tally = runSuspendCycles(
        plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
        platform: &platform, process: 9, port: 4
      ) { _ in }
      let after = try XCTUnwrap(rig.keeper.now())
      XCTAssertEqual(tally.successful, 100, "\(String(describing: tally.firstFailure))")
      XCTAssertEqual(tally.failed, 0)
      XCTAssertEqual(platform.timers.told.count, 100)
      XCTAssertEqual(platform.timers.told.reduce(0, +), platform.totalSlept)
      // Boot and Monotonic differ by exactly what was slept.
      XCTAssertEqual(
        (after.boot - before.boot) - (after.monotonic - before.monotonic), platform.totalSlept)
      XCTAssertEqual(state.state, .running)
      XCTAssertEqual(rig.machine.suspendPhase, .running)
    }
  }

  /// A wake timer of the kernel's nearer than the suite's self-wake is
  /// part of the cycle's admission: the cycle is judged an early wake
  /// rather than sleeping through the timer.
  func testTheSuiteAdmitsAgainstTheKernelTimers() throws {
    try withMachine { sleep, locks, alarms, platform, rig in
      var state = SystemPowerStateMachine(
        bootNow: platform.bootNow(),
        standby: StandbyPolicy(maintenanceBudget: millisecond, spuriousLimit: 2))
      let plan = try XCTUnwrap(
        SuspendCyclePlan(
          mode: .suspendToIdle, cycles: 1, sleepInterval: 30 * second, tolerance: 0,
          resumeBound: 5 * second, recoveryAttempts: 3))
      platform.timers.objectWakeBoot = try XCTUnwrap(rig.keeper.now()).boot + 100 * millisecond
      var tally = runSuspendCycles(
        plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
        platform: &platform, process: 9, port: 4
      ) { _ in }
      XCTAssertEqual(tally.failed, 1)
      XCTAssertEqual(tally.firstFailure, .earlyWake)

      platform.timers.objectWakeBoot = nil
      platform.timers.monotonicWakeSources = 1
      tally = runSuspendCycles(
        plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
        platform: &platform, process: 9, port: 4
      ) { _ in }
      XCTAssertEqual(tally.firstFailure, .notAdmitted)
      XCTAssertEqual(state.state, .running)
    }
  }

  /// What an admission asks the tables costs the same however many timers
  /// are armed: each table answers from its head.
  func testAskingTheTablesCostsTheSameHoweverManyTimersAreArmed() throws {
    func cost(timers: Int) throws -> Double {
      try withMachine(cpus: 1, timerCapacity: 65_536) { _, _, _, platform, rig in
        let now = try XCTUnwrap(rig.keeper.now())
        for index in 0..<timers {
          // Deadlines in no order, every one a wake source.
          let spread = UInt64((index &* 7_919) % 60_000)
          XCTAssertNotNil(
            platform.timers.queue.arm(
              deadline: now.boot + 3_600 * second + spread * millisecond, at: now,
              tolerance: .strict, cookie: UInt64(index + 1), wakeSource: true))
        }
        let rounds = 20_000
        var best = Double.infinity
        for _ in 0..<5 {
          let began = DispatchTime.now().uptimeNanoseconds
          for _ in 0..<rounds {
            guard case .atBoot? = platform.timersOwed()?.wake else {
              XCTFail("the tables owe a wake")
              return 0
            }
          }
          best = min(best, Double(DispatchTime.now().uptimeNanoseconds - began) / Double(rounds))
        }
        return best
      }
    }
    let few = try cost(timers: 4)
    let many = try cost(timers: 60_000)
    print("timers owed to a sleep: \(few) ns with 4 armed, \(many) ns with 60000 armed")
    XCTAssertLessThan(many, max(few, 200) * 8)
  }
}
