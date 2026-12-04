import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinPower
import TarwinPowerHosted
import TarwinTime
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// The kernel's suspend path (admission, the dependency-ordered power plane,
// the wake gate, the power state machine, the §34.1 cycle runner) over the
// hosted machine: the other virtual CPUs really park, memory really enters
// self-refresh, the suspending CPU really idles in its suspended idle, and
// the machine's wake alarm or a wake-capable line ends it.

private final class Counter: Sendable {
  private let value = Atomic<UInt64>(0)
  func add() { value.wrappingAdd(1, ordering: .relaxed) }
  var total: UInt64 { value.load(ordering: .relaxed) }
}

private final class Log<Element: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [Element] = []
  func append(_ item: Element) { lock.withLock { items.append(item) } }
  var values: [Element] { lock.withLock { items } }
}

/// The power plane of the test machine: it records the order and what the
/// machine looked like when each device was asked.
private struct Plane: HostedDevicePower {
  let machine: HostedMachine
  var down: [Int] = []
  var order: [String] = []
  var recordOrder = false
  /// Requests made while some CPU was parked or memory was in self-refresh.
  var violations = 0
  var suspends = 0
  var resumes = 0

  mutating func suspendDevice(_ node: Int) -> Bool {
    if machine.suspendPhase != .running || down.contains(node) { violations += 1 }
    down.append(node)
    suspends += 1
    if recordOrder { order.append("down\(node)") }
    return true
  }
  mutating func resumeDevice(_ node: Int) -> Bool {
    if machine.suspendPhase != .running || down.last != node { violations += 1 }
    down.removeAll { $0 == node }
    resumes += 1
    if recordOrder { order.append("up\(node)") }
    return true
  }
}

private struct Rig {
  let machine: HostedMachine
  let wake: HostedWakeSources
  let work: Counter
  let seen: Log<HostedInterruptSource>
}

/// Brings up a machine whose CPUs other than 0 do counted work, and runs
/// `body` as CPU 0 with interrupts unmasked and a three-device plane
/// (0 depends on 1, 1 on 2).
private func withMachine<Result>(
  cpus: Int, lines: Int = 2, wakeLines: [Int] = [0], masked: Set<Int> = [],
  parkBound: UInt64 = 20_000_000_000,
  _ body: (
    inout SystemSleep, inout WakeLocks, inout WakeAlarms, inout HostedSuspendPlatform<Plane>, Rig
  ) throws -> Result
) throws -> Result {
  let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: lines))
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  gate.initialize(to: WakeGate())
  defer {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
  let wake = try XCTUnwrap(
    HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: wakeLines))
  let seen = Log<HostedInterruptSource>()
  machine.setInterruptHandler { interrupt in
    wake.interrupt(interrupt)
    if interrupt.source != .park { seen.append(interrupt.source) }
    if case .line(let line) = interrupt.source {
      _ = machine.completeLine(line, sequence: interrupt.sequence)
    }
  }
  for line in 0..<lines { XCTAssertTrue(machine.enableLine(line, target: 0)) }

  let work = Counter()
  let done = Counter()
  let running = Counter()
  let threads = try (1..<cpus).map { index in
    try XCTUnwrap(
      machine.start(cpu: index) {
        if !masked.contains(index) { machine.restoreInterrupts(0) }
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
  let rig = Rig(machine: machine, wake: wake, work: work, seen: seen)
  return try dependencies.withUnsafeBufferPointer { edges in
    try scratch.withUnsafeMutableBufferPointer { scratch in
      try order.withUnsafeMutableBufferPointer { order in
        try alarmSlots.withUnsafeMutableBufferPointer { alarmSlots in
          try lockSlots.withUnsafeMutableBufferPointer { lockSlots in
            try buckets.withUnsafeMutableBufferPointer { buckets in
              var sleep = SystemSleep(
                nodes: 3, dependencies: edges, scratch: scratch, order: order,
                gate: UnsafePointer(gate), connectedStandbySupported: true)!
              var alarms = WakeAlarms(slots: alarmSlots)!
              var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)!
              var platform = HostedSuspendPlatform(
                wake: wake, gate: UnsafePointer(gate), devices: Plane(machine: machine),
                parkBound: parkBound)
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

/// One admitted suspend with a self-wake `interval` from now.
private func suspendOnce(
  _ sleep: inout SystemSleep, _ locks: inout WakeLocks, _ alarms: inout WakeAlarms,
  _ platform: inout HostedSuspendPlatform<Plane>, interval: UInt64
) -> SuspendResult? {
  let now = platform.bootNow()
  let alarm = alarms.schedule(process: 9, port: 4, key: 0, deadline: now + interval, tolerance: 0)
  guard alarm != 0 else { return nil }
  defer { _ = alarms.cancel(alarm) }
  guard
    case .admitted(let token) = sleep.admit(
      .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
      timerSleepAdmission: .admissible, now: now, expired: { _ in })
  else { return nil }
  return sleep.suspend(token, on: &platform)
}

/// Calls `act` from a host thread once the machine has been fully suspended
/// for a while, and reports whether any CPU did work in that while.
private func whileSuspended(
  _ rig: Rig, _ act: @escaping @Sendable () -> Void
) -> (thread: Thread, ranWhileSuspended: Counter) {
  let ran = Counter()
  let thread = Thread {
    while rig.machine.suspendPhase != .selfRefresh { usleep(100) }
    let before = rig.work.total
    usleep(20_000)
    if rig.work.total != before { ran.add() }
    act()
  }
  thread.start()
  return (thread, ran)
}

private let second: UInt64 = 1_000_000_000

final class HostedSuspendPlatformTests: XCTestCase {
  private func cyclePlan(_ mode: SleepMode = .suspendToIdle, cycles: UInt64) -> SuspendCyclePlan {
    // The resume bound is wide: the suite shares its host with other work.
    SuspendCyclePlan(
      mode: mode, cycles: cycles, sleepInterval: 300_000, tolerance: 0, resumeBound: 5 * second,
      recoveryAttempts: 3)!
  }

  func testSuspendCyclesOverTheMachineAllSucceed() throws {
    try withMachine(cpus: 4) { sleep, locks, alarms, platform, rig in
      var events: [PowerStateEvent] = []
      var state = SystemPowerStateMachine(
        bootNow: platform.bootNow(),
        standby: StandbyPolicy(maintenanceBudget: 1_000_000, spuriousLimit: 2))
      let tally = runSuspendCycles(
        cyclePlan(cycles: 200), sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
        platform: &platform, process: 9, port: 4
      ) { events.append($0) }
      XCTAssertEqual(tally.successful, 200)
      XCTAssertEqual(tally.failed, 0, "\(String(describing: tally.firstFailure))")
      XCTAssertFalse(tally.aborted)
      XCTAssertEqual(platform.devices.violations, 0)
      XCTAssertEqual(platform.devices.suspends, platform.devices.resumes)
      XCTAssertTrue(platform.devices.down.isEmpty)
      XCTAssertEqual(state.state, .running)
      XCTAssertEqual(events.filter { $0.to == .suspendToIdle }.count, 200)
      // The machine is whole again: nothing parked, memory back, CPUs working.
      XCTAssertEqual(rig.machine.suspendPhase, .running)
      XCTAssertEqual(rig.machine.parkedCPUCount, 0)
      let before = rig.work.total
      while rig.work.total == before { usleep(100) }
      // Every cycle ended by the alarm's interrupt, delivered once.
      XCTAssertEqual(rig.seen.values.filter { $0 == .wakeAlarm }.count, 200)
    }
  }

  func testConnectedStandbyCyclesOverTheMachine() throws {
    try withMachine(cpus: 2) { sleep, locks, alarms, platform, rig in
      var state = SystemPowerStateMachine(
        bootNow: platform.bootNow(),
        standby: StandbyPolicy(maintenanceBudget: second, spuriousLimit: 2))
      let tally = runSuspendCycles(
        cyclePlan(.connectedStandby, cycles: 40), sleep: &sleep, locks: &locks, alarms: &alarms,
        state: &state, platform: &platform, process: 9, port: 4
      ) { _ in }
      XCTAssertEqual(tally.successful, 40, "\(String(describing: tally.firstFailure))")
      XCTAssertEqual(state.state, .running)
      XCTAssertEqual(rig.machine.suspendPhase, .running)
    }
  }

  func testDevicesGoDownBeforeAnyCPUParksAndComeBackAfterAllRun() throws {
    try withMachine(cpus: 3) { sleep, locks, alarms, platform, _ in
      platform.devices.recordOrder = true
      XCTAssertEqual(
        suspendOnce(&sleep, &locks, &alarms, &platform, interval: 2_000_000),
        .finished(.wake(.timer)))
      XCTAssertEqual(platform.devices.order, ["down0", "down1", "down2", "up2", "up1", "up0"])
      XCTAssertEqual(platform.devices.violations, 0)
    }
  }

  func testAWakeLineEndsTheSuspendAndOtherLinesDoNot() throws {
    try withMachine(cpus: 3) { sleep, locks, alarms, platform, rig in
      let machine = rig.machine
      let (thread, ran) = whileSuspended(rig) {
        // Line 1 is no wake source: the machine has to stay suspended.
        machine.raiseLine(1)
        usleep(20_000)
        if machine.suspendPhase != .selfRefresh { rig.seen.append(.stop) }
        machine.raiseLine(0)
      }
      let began = platform.bootNow()
      let result = suspendOnce(&sleep, &locks, &alarms, &platform, interval: 60 * second)
      XCTAssertEqual(result, .finished(.wake(.interrupt)))
      XCTAssertLessThan(platform.bootNow() - began, 60 * second, "the alarm was not what woke it")
      while !thread.isFinished { usleep(100) }
      XCTAssertEqual(ran.total, 0, "no CPU ran while the machine was suspended")
      // Both lines reach their handlers once the machine is awake; the
      // sentinel says the plain line ended the suspend by itself.
      machine.pollInterrupts()
      let seen = rig.seen.values
      XCTAssertFalse(seen.contains(.stop))
      XCTAssertEqual(seen.filter { $0 == .line(0) }.count, 1)
      XCTAssertEqual(seen.filter { $0 == .line(1) }.count, 1)
      XCTAssertFalse(seen.contains(.wakeAlarm), "the disarmed alarm never fires")
      XCTAssertFalse(machine.isWakeCapable(0), "wake marks last only as long as the suspend")
      XCTAssertEqual(platform.devices.violations, 0)
      XCTAssertTrue(platform.devices.down.isEmpty)

      // The next suspend is a fresh one: the alarm ends it.
      XCTAssertEqual(
        suspendOnce(&sleep, &locks, &alarms, &platform, interval: 1_000_000),
        .finished(.wake(.timer)))
    }
  }

  func testAWakeThatIsNoInterruptEndsTheSuspend() throws {
    try withMachine(cpus: 2) { sleep, locks, alarms, platform, rig in
      let wake = rig.wake
      let (thread, ran) = whileSuspended(rig) { wake.signal(.policyChange) }
      let result = suspendOnce(&sleep, &locks, &alarms, &platform, interval: 60 * second)
      XCTAssertEqual(result, .finished(.wake(.policyChange)))
      while !thread.isFinished { usleep(100) }
      XCTAssertEqual(ran.total, 0)
      XCTAssertEqual(rig.machine.suspendPhase, .running)
    }
  }

  func testWakeSourcesDoNothingWhileNoSuspendIsArmed() throws {
    try withMachine(cpus: 2) { sleep, locks, alarms, platform, rig in
      XCTAssertFalse(rig.wake.signal(.policyChange))
      rig.machine.raiseLine(0)
      rig.machine.pollInterrupts()
      XCTAssertEqual(rig.seen.values, [.line(0)])
      // Neither left anything behind: the next suspend sleeps to its alarm.
      let began = platform.bootNow()
      XCTAssertEqual(
        suspendOnce(&sleep, &locks, &alarms, &platform, interval: 5_000_000),
        .finished(.wake(.timer)))
      XCTAssertGreaterThanOrEqual(platform.bootNow() - began, 5_000_000)
    }
  }

  func testACPUThatNeverParksRefusesTheSuspendAndEverythingComesBack() throws {
    try withMachine(cpus: 3, masked: [2], parkBound: 50_000_000) {
      sleep, locks, alarms, platform, rig in
      let result = suspendOnce(&sleep, &locks, &alarms, &platform, interval: 60 * second)
      XCTAssertEqual(result, .finished(.platformRefused))
      XCTAssertEqual(rig.machine.suspendPhase, .running)
      XCTAssertEqual(rig.machine.parkedCPUCount, 0)
      XCTAssertTrue(platform.devices.down.isEmpty)
      XCTAssertEqual(platform.devices.suspends, platform.devices.resumes)
      XCTAssertFalse(rig.machine.isWakeCapable(0))
      XCTAssertFalse(rig.seen.values.contains(.wakeAlarm))
      let before = rig.work.total
      while rig.work.total == before { usleep(100) }
    }
  }

  func testWakeLinesTheMachineDoesNotHaveAreRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 2))
    let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
    gate.initialize(to: WakeGate())
    defer {
      gate.deinitialize(count: 1)
      gate.deallocate()
    }
    XCTAssertNil(HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [2]))
    XCTAssertNil(HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [-1]))
    XCTAssertNil(HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [1, 1]))
    XCTAssertNotNil(HostedWakeSources(machine: machine, gate: UnsafePointer(gate), lines: [0, 1]))
  }

  /// A cycle's cost beyond its sleep, on 2 and on 8 CPUs: parking and
  /// resuming touch each CPU once, so the cost per CPU must not grow.
  func testCycleCostGrowsNoFasterThanTheCPUCount() throws {
    func overhead(cpus: Int) throws -> Double {
      try withMachine(cpus: cpus) { sleep, locks, alarms, platform, _ in
        var state = SystemPowerStateMachine(
          bootNow: platform.bootNow(),
          standby: StandbyPolicy(maintenanceBudget: 1_000_000, spuriousLimit: 2))
        let plan = cyclePlan(cycles: 100)
        let began = platform.bootNow()
        let tally = runSuspendCycles(
          plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
          platform: &platform, process: 9, port: 4
        ) { _ in }
        let spent = platform.bootNow() - began
        XCTAssertEqual(tally.successful, plan.cycles)
        return Double(spent) / Double(plan.cycles) - Double(plan.sleepInterval)
      }
    }
    let small = try overhead(cpus: 2)
    let large = try overhead(cpus: 8)
    print("hosted suspend cycle beyond its sleep: \(small) ns on 2 CPUs, \(large) ns on 8 CPUs")
    // One parked CPU against seven, with room for a busy host.
    XCTAssertLessThan(large, max(small, 100_000) * 7 * 8)
  }

  /// The machine's interrupt handler offers every interrupt to the wake
  /// sources, and the machine is running for all but a sliver of its life:
  /// the cost of one interrupt while nothing is armed may not grow with the
  /// number of wake lines the board named. Matching a line against them is
  /// work only an armed suspend makes necessary.
  func testInterruptCostWhileRunningDoesNotGrowWithWakeLineCount() throws {
    func nanoseconds() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    func perInterrupt(wakeLineCount: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 512))
      let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
      gate.initialize(to: WakeGate())
      defer {
        gate.deinitialize(count: 1)
        gate.deallocate()
      }
      let wake = try XCTUnwrap(
        HostedWakeSources(
          machine: machine, gate: UnsafePointer(gate), lines: Array(0..<wakeLineCount)))
      let box = InterruptBox()
      machine.setInterruptHandler { interrupt in
        box.last = interrupt
        if case .line(let line) = interrupt.source {
          _ = machine.completeLine(line, sequence: interrupt.sequence)
        }
      }
      XCTAssertTrue(machine.enableLine(wakeLineCount - 1, target: 0))
      return try XCTUnwrap(
        try machine.run(cpu: 0) {
          machine.restoreInterrupts(0)
          // The last wake line of the list: the worst position for a scan.
          XCTAssertTrue(machine.raiseLine(wakeLineCount - 1))
          machine.pollInterrupts()
          let interrupt = try XCTUnwrap(box.last)
          box.last = nil
          // Nothing is armed, as the machine is for almost all of its life.
          var batches: [UInt64] = []
          var start = nanoseconds()
          for iteration in 0..<200_000 {
            if wake.interrupt(interrupt) { XCTFail("a running machine has no wake") }
            if (iteration + 1) % 1_000 == 0 {
              let end = nanoseconds()
              batches.append(end - start)
              start = end
            }
          }
          guard let quietest = batches.min() else { throw HostedBenchmarkError.noBatches }
          return Double(quietest) / 1_000
        })
    }
    let small = try perInterrupt(wakeLineCount: 8)
    let large = try perInterrupt(wakeLineCount: 512)
    print("interrupt of the running machine: \(small) ns with 8 wake lines, \(large) ns with 512")
    XCTAssertLessThan(
      large, small * 3 + 20,
      "offering one interrupt of the running machine to \(512) wake lines cost \(large) ns against \(small) ns with 8")
  }
}

private enum HostedBenchmarkError: Error { case noBatches }

/// The one interrupt the machine last delivered, captured out of its
/// handler. Delivery and reading are the same CPU in this benchmark.
private final class InterruptBox: @unchecked Sendable {
  var last: HostedInterrupt?
}
