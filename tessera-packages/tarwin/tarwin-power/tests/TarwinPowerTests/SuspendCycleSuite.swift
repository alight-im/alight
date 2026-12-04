import Foundation
import TarwinPower
import TarwinTime
import XCTest

// Tarwin §34.1 Power suite, run against a host platform: the boot CPU really
// parks on a kernel-style kick, and a second thread plays the independent
// low-power wake alarm, advancing the Boot clock to the programmed instant and
// signalling the gate. The same runner produces the lab evidence on a
// reference device, where the platform value is the board's.

private final class HostMachine: @unchecked Sendable {
  enum Fault { case none, early, late, interruptInstead, refuseArm, stuckDevice }

  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  private let lock = NSLock()
  private var boot: UInt64 = 1_000
  private let program = DispatchSemaphore(value: 0)
  private let kick = DispatchSemaphore(value: 0)
  private var pending: (token: UInt64, at: UInt64, cause: WakeCause)?
  private var stopping = false
  private var thread: Thread?

  init() {
    gate.initialize(to: WakeGate())
    let thread = Thread { [self] in alarmLoop() }
    self.thread = thread
    thread.start()
  }

  func stop() {
    lock.lock()
    stopping = true
    lock.unlock()
    program.signal()
  }

  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }

  var now: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return boot
  }

  func advance(by delta: UInt64) {
    lock.lock()
    boot += delta
    lock.unlock()
  }

  func rewind(by delta: UInt64) {
    lock.lock()
    boot -= delta
    lock.unlock()
  }

  /// The low-power alarm: fires on its own thread at the programmed instant.
  private func alarmLoop() {
    while true {
      program.wait()
      lock.lock()
      if stopping {
        lock.unlock()
        return
      }
      guard let wake = pending else {
        lock.unlock()
        continue
      }
      pending = nil
      if wake.at > boot { boot = wake.at }
      lock.unlock()
      _ = gate.pointee.signal(wake.token, cause: wake.cause) { kick.signal() }
    }
  }

  /// When set the alarm fires on the calling thread, so a measurement holds
  /// the cycle's own cost rather than the host scheduler's thread handoff.
  var inlineAlarm = false

  func programAlarm(token: UInt64, at: UInt64, cause: WakeCause) {
    lock.lock()
    if inlineAlarm {
      if at > boot { boot = at }
      lock.unlock()
      _ = gate.pointee.signal(token, cause: cause) {}
      return
    }
    pending = (token, at, cause)
    lock.unlock()
    program.signal()
  }

  /// Deepest idle: stay parked until the gate is no longer armed.
  func park(token: UInt64) {
    while gate.pointee.armed(token) { kick.wait() }
  }
}

private struct HostPlatform: SuspendPlatform {
  let machine: HostMachine
  var fault = HostMachine.Fault.none
  /// The cycle (zero-based, counted by parks or arms) the fault applies to;
  /// nil applies it to every cycle.
  var faultCycle: UInt64?
  var cycle: UInt64 = 0
  var down: [Int] = []
  var order: [String] = []
  var recordOrder = false
  var secondariesParked = false
  var memoryPrepared = false
  var violations = 0
  var parks = 0

  private var faulting: Bool { fault != .none && (faultCycle == nil || faultCycle == cycle) }

  /// Take the processor away for `stall` at the next `stalls` admissions of
  /// the third cycle: its clock read finds the time gone.
  var stalls = 0
  var stall: UInt64 = 0
  mutating func bootNow() -> UInt64 { machine.now }
  mutating func timersOwed() -> SystemSleepTimers? {
    if stalls > 0, parks == 2 {
      stalls -= 1
      machine.advance(by: stall)
    }
    return SystemSleepTimers()
  }
  mutating func armWakeSources(_ mode: SleepMode, token: UInt64) -> Bool {
    if faulting, fault == .refuseArm {
      cycle += 1
      return false
    }
    return true
  }
  mutating func suspendDevice(_ node: Int) -> Bool {
    if down.contains(node) { violations += 1 }
    down.append(node)
    if recordOrder { order.append("down\(node)") }
    return true
  }
  mutating func resumeDevice(_ node: Int) -> Bool {
    if fault == .stuckDevice, faultCycle == nil || faultCycle! + 1 < cycle { return false }
    // Reverse order: the device resumed is the one suspended last.
    if down.last != node { violations += 1 }
    down.removeAll { $0 == node }
    if secondariesParked || memoryPrepared { violations += 1 }
    if recordOrder { order.append("up\(node)") }
    return true
  }
  mutating func disarmAndDrain(token: UInt64) -> Bool { true }
  mutating func parkSecondaryCPUs(_ mode: SleepMode, token: UInt64) -> Bool {
    secondariesParked = true
    return true
  }
  mutating func prepareMemorySelfRefresh() -> Bool {
    if !secondariesParked { violations += 1 }
    memoryPrepared = true
    return true
  }
  mutating func parkBootCPU(_ mode: SleepMode, token: UInt64, wake: TimerWakePlan) {
    if !secondariesParked || !memoryPrepared { violations += 1 }
    parks += 1
    guard case .atBoot(let instant) = wake else {
      violations += 1
      return
    }
    var at = instant
    var cause = WakeCause.timer
    if faulting {
      switch fault {
      case .early: at = machine.now + 1
      case .late: at = instant + 1_000_000
      case .interruptInstead: cause = .interrupt
      case .none, .refuseArm, .stuckDevice: break
      }
    }
    machine.programAlarm(token: token, at: at, cause: cause)
    machine.park(token: token)
    cycle += 1
  }
  mutating func finishMemorySelfRefresh() { memoryPrepared = false }
  mutating func resumeSecondaryCPUs() {
    if memoryPrepared { violations += 1 }
    secondariesParked = false
  }
}

private func withSuite<Result>(
  nodes: Int, dependencies: [PowerEdge], machine: HostMachine,
  _ body: (inout SystemSleep, inout WakeLocks, inout WakeAlarms) throws -> Result
) rethrows -> Result {
  var scratch = [Int](
    repeating: 0, count: suspendScratchCount(nodes: nodes, edges: dependencies.count)!)
  var order = [Int](repeating: 0, count: nodes)
  var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 4)
  var lockSlots = [WakeLockSlot](repeating: WakeLockSlot(), count: 4)
  var buckets = [Int](repeating: -1, count: 4)
  return try dependencies.withUnsafeBufferPointer { edges in
    try scratch.withUnsafeMutableBufferPointer { scratch in
      try order.withUnsafeMutableBufferPointer { order in
        try alarmSlots.withUnsafeMutableBufferPointer { alarmSlots in
          try lockSlots.withUnsafeMutableBufferPointer { lockSlots in
            try buckets.withUnsafeMutableBufferPointer { buckets in
              var sleep = SystemSleep(
                nodes: nodes, dependencies: edges, scratch: scratch, order: order,
                gate: machine.gate, connectedStandbySupported: true)!
              var alarms = WakeAlarms(slots: alarmSlots)!
              var locks = WakeLocks(slots: lockSlots, deviceBuckets: buckets)!
              return try body(&sleep, &locks, &alarms)
            }
          }
        }
      }
    }
  }
}

private func plan(
  _ mode: SleepMode = .suspendToIdle, cycles: UInt64, tolerance: UInt64 = 0
) -> SuspendCyclePlan {
  SuspendCyclePlan(
    mode: mode, cycles: cycles, sleepInterval: 10_000, tolerance: tolerance, resumeBound: 5_000,
    recoveryAttempts: 3)!
}

final class SuspendCycleSuiteTests: XCTestCase {
  private func run(
    _ plan: SuspendCyclePlan, fault: HostMachine.Fault = .none, faultCycle: UInt64? = nil,
    nodes: Int = 3,
    dependencies: [PowerEdge] = [
      .init(dependent: 0, provider: 1), .init(dependent: 1, provider: 2),
    ],
    recordOrder: Bool = false, stalls: Int = 0,
    prepare: (inout WakeLocks, inout WakeAlarms, HostMachine) -> Void = { _, _, _ in }
  ) -> (tally: SuspendCycleTally, platform: HostPlatform, events: [PowerStateEvent],
    residency: PowerResidency?, state: SystemPowerState)
  {
    let machine = HostMachine()
    defer { machine.stop() }
    var platform = HostPlatform(machine: machine)
    platform.fault = fault
    platform.faultCycle = faultCycle
    platform.recordOrder = recordOrder
    platform.stalls = stalls
    platform.stall = plan.sleepInterval * 4
    var events: [PowerStateEvent] = []
    var state = SystemPowerStateMachine(
      bootNow: machine.now, standby: StandbyPolicy(maintenanceBudget: 1_000, spuriousLimit: 2))
    let tally = withSuite(nodes: nodes, dependencies: dependencies, machine: machine) {
      sleep, locks, alarms in
      prepare(&locks, &alarms, machine)
      return runSuspendCycles(
        plan, sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
        platform: &platform, process: 9, port: 4
      ) { events.append($0) }
    }
    return (tally, platform, events, state.residency(at: machine.now), state.state)
  }

  func testTenThousandSuspendResumeCyclesAllSucceed() {
    let result = run(plan(cycles: 10_000))
    XCTAssertEqual(result.tally.successful, 10_000)
    XCTAssertEqual(result.tally.failed, 0)
    XCTAssertNil(result.tally.firstFailure)
    XCTAssertFalse(result.tally.aborted)
    XCTAssertEqual(result.platform.violations, 0)
    XCTAssertEqual(result.platform.parks, 10_000)
    XCTAssertTrue(result.platform.down.isEmpty)
    // Every cycle is one entry and one wake in the trace, in order.
    XCTAssertEqual(result.events.count, 20_000)
    XCTAssertEqual(result.residency?.sleepEntries, 10_000)
    XCTAssertEqual(result.residency?.wakes, 10_000)
    XCTAssertEqual(result.state, .running)
    for pair in stride(from: 0, to: result.events.count, by: 2) {
      XCTAssertEqual(result.events[pair].to, .suspendToIdle)
      XCTAssertEqual(result.events[pair + 1].to, .running)
      XCTAssertEqual(result.events[pair + 1].cause, .wakeTimer)
      XCTAssertLessThanOrEqual(result.events[pair].boot, result.events[pair + 1].boot)
    }
  }

  func testDevicesSuspendInDependencyOrderAndResumeInReverse() {
    let result = run(plan(cycles: 1), recordOrder: true)
    XCTAssertEqual(result.tally.successful, 1)
    XCTAssertEqual(result.platform.order, ["down0", "down1", "down2", "up2", "up1", "up0"])
  }

  func testConnectedStandbyCyclesStayInStandbyAndEndAwake() {
    let result = run(plan(.connectedStandby, cycles: 200, tolerance: 50))
    XCTAssertEqual(result.tally.successful, 200)
    XCTAssertEqual(result.tally.failed, 0)
    XCTAssertEqual(result.platform.violations, 0)
    XCTAssertEqual(result.residency?.maintenanceWakes, 200)
    XCTAssertEqual(result.residency?.suspendToIdle, 0)
    XCTAssertEqual(result.state, .running)
    // One entry from Running, then only phase changes, then one exit.
    XCTAssertEqual(result.events.first?.from, .running)
    XCTAssertEqual(result.events.last?.to, .running)
    XCTAssertEqual(result.events.filter { $0.from == .running }.count, 1)
    XCTAssertEqual(result.events.filter { $0.to == .running }.count, 1)
  }

  func testEachKindOfBadCycleIsCountedAsFailedAndTheRunContinues() {
    let cases: [(HostMachine.Fault, SuspendCycleFailure)] = [
      (.early, .earlyWake), (.late, .lateWake), (.interruptInstead, .wrongExit),
      (.refuseArm, .wrongExit),
    ]
    for (fault, expected) in cases {
      let result = run(plan(cycles: 50), fault: fault, faultCycle: 20)
      XCTAssertEqual(result.tally.failed, 1, "\(fault)")
      XCTAssertEqual(result.tally.successful, 49, "\(fault)")
      XCTAssertEqual(result.tally.firstFailure, expected, "\(fault)")
      XCTAssertEqual(result.tally.firstFailedCycle, 20, "\(fault)")
      XCTAssertFalse(result.tally.aborted)
      XCTAssertTrue(result.platform.down.isEmpty)
      XCTAssertEqual(result.state, .running)
    }
  }

  func testAHeldWakeLockOrAPendingWakeFailsAdmissionOfEveryCycle() {
    let reason = WakeLockReason(Array("suite".utf8))
    let held = run(plan(cycles: 5)) { locks, _, machine in
      XCTAssertNotNil(reason)
      XCTAssertNotEqual(
        locks.acquire(
          3, .system, true, kind: .cpu, reason: reason!,
          deadline: machine.now + 1_000_000_000), 0)
    }
    XCTAssertEqual(held.tally.failed, 5)
    XCTAssertEqual(held.tally.successful, 0)
    XCTAssertEqual(held.tally.firstFailure, .notAdmitted)
    XCTAssertEqual(held.platform.parks, 0)
    XCTAssertTrue(held.events.isEmpty)

    // Another process's wake alarm already due is a pending wake.
    let pending = run(plan(cycles: 5)) { _, alarms, machine in
      XCTAssertNotEqual(
        alarms.schedule(process: 5, port: 1, key: 0, deadline: machine.now, tolerance: 0), 0)
    }
    XCTAssertEqual(pending.tally.failed, 5)
    XCTAssertEqual(pending.tally.firstFailure, .notAdmitted)
  }

  func testACycleWhoseWakeCameDueBeforeItCouldSleepIsPlannedAgain() {
    // The processor is taken away between planning the third cycle and its
    // admission, twice: the machine does not sleep past the due wake, and
    // the cycle runs once the processor is back.
    let result = run(plan(cycles: 5), stalls: 2)
    XCTAssertEqual(result.tally.successful, 5)
    XCTAssertEqual(result.tally.failed, 0)
    XCTAssertEqual(result.tally.replanned, 2)
    XCTAssertEqual(result.platform.parks, 5)
    XCTAssertEqual(result.residency?.sleepEntries, 5)
    XCTAssertEqual(result.platform.violations, 0)

    // A machine that never gets from the plan to the sleep in time does not
    // run for ever: the cycle fails once its attempts are spent.
    let starved = run(plan(cycles: 5), stalls: 1_000)
    XCTAssertEqual(starved.tally.successful, 2)
    XCTAssertEqual(starved.tally.failed, 3)
    XCTAssertEqual(starved.tally.firstFailure, .wakeDueBeforeSleep)
    XCTAssertEqual(starved.tally.firstFailedCycle, 2)
    XCTAssertEqual(starved.platform.parks, 2)
  }

  func testAnEarlierForeignAlarmWakesTheCycleEarlyAndIsCounted() {
    // The suite's self-wake is not the nearest wake: the machine resumes for
    // the other alarm, which is correct behaviour but not a suite success.
    let result = run(plan(cycles: 1)) { _, alarms, machine in
      XCTAssertNotEqual(
        alarms.schedule(process: 5, port: 1, key: 0, deadline: machine.now + 10, tolerance: 0), 0)
    }
    XCTAssertEqual(result.tally.failed, 1)
    XCTAssertEqual(result.tally.firstFailure, .earlyWake)
  }

  func testADeviceThatNeverResumesStopsTheRun() {
    let result = run(plan(cycles: 10), fault: .stuckDevice, faultCycle: 3)
    XCTAssertEqual(result.tally.successful, 4)
    XCTAssertEqual(result.tally.failed, 1)
    XCTAssertEqual(result.tally.firstFailure, .recoveryStuck)
    XCTAssertEqual(result.tally.firstFailedCycle, 4)
    XCTAssertTrue(result.tally.aborted)
    XCTAssertFalse(result.platform.down.isEmpty)
  }

  func testPlansWithoutCyclesIntervalOrRecoveryAreRefused() {
    XCTAssertNil(
      SuspendCyclePlan(
        mode: .suspendToIdle, cycles: 0, sleepInterval: 1, tolerance: 0, resumeBound: 0,
        recoveryAttempts: 1))
    XCTAssertNil(
      SuspendCyclePlan(
        mode: .suspendToIdle, cycles: 1, sleepInterval: 0, tolerance: 0, resumeBound: 0,
        recoveryAttempts: 1))
    XCTAssertNil(
      SuspendCyclePlan(
        mode: .suspendToIdle, cycles: 1, sleepInterval: 1, tolerance: 0, resumeBound: 0,
        recoveryAttempts: 0))
  }

  // The evidence record is read by the §34 acceptance collection. This reads
  // it back the way that collection does: header, unique tab-separated
  // key/value lines, terminator.
  private func parse(_ bytes: [UInt8]) -> (header: [String], fields: [String: String])? {
    guard let text = String(bytes: bytes, encoding: .utf8), text.hasSuffix("\n") else { return nil }
    var lines = text.dropLast().components(separatedBy: "\n")
    guard lines.count >= 2, lines.removeLast() == "end\ttarwin-power-cycles" else { return nil }
    let header = lines.removeFirst().components(separatedBy: "\t")
    var fields: [String: String] = [:]
    for line in lines {
      let parts = line.components(separatedBy: "\t")
      guard parts.count == 2, fields[parts[0]] == nil else { return nil }
      fields[parts[0]] = parts[1]
    }
    return (header, fields)
  }

  private func evidence(
    _ tally: SuspendCycleTally, capacity: Int = 512, release: String = "1.2.3",
    uuid: UUID, arch: String = "aarch64", build: String = "tarwin-build-7"
  ) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: capacity)
    let id = withUnsafeBytes(of: uuid.uuid) { Array($0) }
    let count = buffer.withUnsafeMutableBufferPointer { out in
      Array(release.utf8).withUnsafeBufferPointer { release in
        id.withUnsafeBufferPointer { id in
          Array(arch.utf8).withUnsafeBufferPointer { arch in
            Array(build.utf8).withUnsafeBufferPointer { build in
              tally.writeEvidence(
                into: out, release: release, collection: id, arch: arch, build: build)
            }
          }
        }
      }
    }
    return count.map { Array(buffer[..<$0]) }
  }

  func testEvidenceRecordCarriesTheTallyAndTheCollectionIdentity() {
    let good = run(plan(cycles: 30))
    let bad = run(plan(cycles: 30), fault: .early, faultCycle: 7)
    let uuid = UUID()
    for tally in [good.tally, bad.tally] {
      guard let bytes = evidence(tally, uuid: uuid), let record = parse(bytes) else {
        return XCTFail("evidence must be written and well formed")
      }
      XCTAssertEqual(record.header, ["tarwin-power-cycles", "v1", "1.2.3"])
      XCTAssertEqual(
        Set(record.fields.keys),
        ["collection", "key", "arch", "build", "successful-cycles", "failed-cycles"])
      XCTAssertEqual(record.fields["collection"], uuid.uuidString)
      XCTAssertEqual(record.fields["key"], "power.10000-cycles")
      XCTAssertEqual(record.fields["arch"], "aarch64")
      XCTAssertEqual(record.fields["build"], "tarwin-build-7")
      XCTAssertEqual(record.fields["successful-cycles"].flatMap(UInt64.init), tally.successful)
      XCTAssertEqual(record.fields["failed-cycles"].flatMap(UInt64.init), tally.failed)
    }
  }

  func testEvidenceIsRefusedRatherThanTruncatedOrForged() {
    let tally = run(plan(cycles: 3)).tally
    let uuid = UUID()
    let full = evidence(tally, uuid: uuid)!
    XCTAssertNil(evidence(tally, capacity: full.count - 1, uuid: uuid))
    XCTAssertEqual(evidence(tally, capacity: full.count, uuid: uuid), full)
    XCTAssertNil(evidence(tally, uuid: uuid, arch: ""))
    XCTAssertNil(evidence(tally, uuid: uuid, arch: "a\tb"))
    XCTAssertNil(evidence(tally, uuid: uuid, build: "x\nfailed-cycles\t0"))
    XCTAssertNil(evidence(tally, release: "1 2", uuid: uuid))
    var buffer = [UInt8](repeating: 0, count: 512)
    let short = [UInt8](repeating: 1, count: 15)
    let token = Array("x".utf8)
    XCTAssertNil(
      buffer.withUnsafeMutableBufferPointer { out in
        short.withUnsafeBufferPointer { id in
          token.withUnsafeBufferPointer { t in
            tally.writeEvidence(into: out, release: t, collection: id, arch: t, build: t)
          }
        }
      })
  }

  /// A cycle touches its own alarm, the device order and one gate token; its
  /// cost must not depend on how many cycles the machine has already made.
  func testCycleCostDoesNotGrowWithCompletedCycles() {
    let machine = HostMachine()
    defer { machine.stop() }
    machine.inlineAlarm = true
    var platform = HostPlatform(machine: machine)
    var state = SystemPowerStateMachine(bootNow: machine.now)
    let batch: UInt64 = 20_000
    var times: [UInt64] = []
    withSuite(nodes: 3, dependencies: [.init(dependent: 0, provider: 1)], machine: machine) {
      sleep, locks, alarms in
      for _ in 0..<8 {
        let start = DispatchTime.now().uptimeNanoseconds
        let tally = runSuspendCycles(
          plan(cycles: batch), sleep: &sleep, locks: &locks, alarms: &alarms, state: &state,
          platform: &platform, process: 9, port: 4
        ) { _ in }
        times.append(DispatchTime.now().uptimeNanoseconds - start)
        XCTAssertEqual(tally.successful, batch)
      }
    }
    let early = times.prefix(4).min()!
    let late = times.suffix(4).min()!
    print("suspend cycle: \(Double(times.min()!) / Double(batch)) ns per cycle; batches \(times)")
    XCTAssertLessThanOrEqual(late, early * 3)
  }
}
