import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinSchedHosted
import TarwinTime
import XCTest

private final class HostedIdleAlarmFixture: @unchecked Sendable {
  let machine: HostedMachine
  let tables: HostedKernelSchedulerTables
  let alarm: HostedKernelIdleWakeAlarm
  let clockStorage: UnsafeMutablePointer<SystemClocks>

  private static func require<T>(_ value: T?, _ fact: String) -> T {
    guard let value else { preconditionFailure(fact) }
    return value
  }

  init() {
    let machine = Self.require(
      HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)),
      "the two-CPU idle-alarm machine is valid")
    let light = Self.require(
      HostedIdleState(
        entryLatency: 10, wakeLatency: 20, minResidency: 50,
        localTimerStops: false, losesContext: false),
      "the timer-retaining idle state is valid")
    let deep = Self.require(
      HostedIdleState(
        entryLatency: 10, wakeLatency: 20, minResidency: 50,
        localTimerStops: true, losesContext: false),
      "the timer-stopping idle state is valid")
    precondition(machine.installIdleStates([.architectural, light, deep], cpus: 0..<2))
    let boost = Self.require(
      FrequencyBoostPolicy(
        background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
        deadline: 0),
      "a zero frequency boost policy is valid")
    let latency = IdleLatencyPolicy(
      background: .max, utility: .max, normal: .max, initiated: .max,
      interactive: .max, deadline: .max)
    tables = Self.require(
      HostedKernelSchedulerTables(
        machine: machine, frequencyBoost: boost,
        idlePower: [[30, 10, 1], [30, 10, 1]], idleLatencyPolicy: latency),
      "the idle-alarm scheduler tables are valid")
    alarm = HostedKernelIdleWakeAlarm(machine: machine)
    clockStorage = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clockStorage.initialize(to: Self.require(
      SystemClocks(frequency: machine.counterFrequency, counter: machine.counter()),
      "the idle-alarm machine clock is valid"))
    self.machine = machine
  }

  deinit {
    clockStorage.deinitialize(count: 1)
    clockStorage.deallocate()
  }
}

private enum HostedIdleAlarmOwner: HostedKernelSchedulerOwner {
  static let fixture = HostedIdleAlarmFixture()

  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }
  static var idleWakeAlarm: HostedKernelIdleWakeAlarm? { fixture.alarm }
  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? { nil }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 0, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
  static func workIntervalThreadExited(_ thread: UInt64) {}
  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    nil
  }
  static func endCPUAccountingRun(_ run: CPUTimeRun, counter: UInt64) -> Bool { false }
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? { nil }
  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {
    fatalError("the idle-alarm fixture composes no direct waits")
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("idle-alarm scheduler fault \(fault)")
  }
}

private typealias HostedIdleAlarmPlatform = HostedKernelSchedulerPlatform<HostedIdleAlarmOwner>

final class HostedIdleWakeAlarmTests: XCTestCase {
  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<200 {
      if condition() { return true }
      usleep(100)
    }
    return false
  }

  private static func deepPlan(wakeAt: UInt64) -> IdleGovernorPlan {
    IdleGovernorPlan(
      state: 2, wakeAt: wakeAt, predictedIdleNS: 1_000,
      wakeLatencyToleranceNS: .max)
  }

  /// A deadline moved to the independent machine alarm wakes a CPU from the
  /// state whose stopped local comparator can no longer carry that deadline.
  /// The one machine alarm then follows the earliest registered CPU wake: a
  /// later sleeper entering with an earlier deadline takes the alarm, and its
  /// exit reprograms the wake still owed to the first sleeper.
  func testIndependentWakeAlarmWakesAndMultiplexesTimerStoppingIdle() throws {
    let fixture = HostedIdleAlarmOwner.fixture
    let machine = fixture.machine
    let single = try XCTUnwrap(machine.start(cpu: 0) {
      HostedIdleAlarmPlatform.waitForInterrupt(plan: Self.deepPlan(wakeAt: 1_000))
      HostedIdleAlarmPlatform.enableInterrupts()
    })

    XCTAssertTrue(waitUntil { machine.currentIdleState(cpu: 0) == 2 })
    machine.advanceCounter(by: 1_100)
    if !waitUntil({ machine.currentIdleState(cpu: 0) == nil }) {
      _ = machine.sendReschedule(to: 0)
      single.join()
      XCTFail("the independent alarm did not wake the timer-stopping idle state")
      return
    }
    single.join()
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 1)
    XCTAssertNil(fixture.alarm.earliestWake())

    let counterBase = machine.counter()
    let base = try XCTUnwrap(
      fixture.clockStorage.pointee.read(counter: counterBase)?.monotonic)
    let first = try XCTUnwrap(machine.start(cpu: 0) {
      HostedIdleAlarmPlatform.waitForInterrupt(plan: Self.deepPlan(wakeAt: base + 2_000))
      HostedIdleAlarmPlatform.enableInterrupts()
    })
    XCTAssertTrue(waitUntil { machine.currentIdleState(cpu: 0) == 2 })

    let second = try XCTUnwrap(machine.start(cpu: 1) {
      HostedIdleAlarmPlatform.waitForInterrupt(plan: Self.deepPlan(wakeAt: base + 1_000))
      HostedIdleAlarmPlatform.enableInterrupts()
    })
    XCTAssertTrue(waitUntil { machine.currentIdleState(cpu: 1) == 2 })
    XCTAssertEqual(fixture.alarm.earliestWake()?.cpu, 1)
    XCTAssertEqual(fixture.alarm.earliestWake()?.deadline, counterBase + 1_000)

    machine.advanceCounter(by: 1_100)
    if !waitUntil({ machine.currentIdleState(cpu: 1) == nil }) {
      _ = machine.sendReschedule(to: 0)
      _ = machine.sendReschedule(to: 1)
      first.join()
      second.join()
      XCTFail("the earlier second-CPU wake did not fire first")
      return
    }
    second.join()
    XCTAssertEqual(machine.currentIdleState(cpu: 0), 2, "the later first wake remains asleep")

    machine.advanceCounter(by: 1_000)
    if !waitUntil({ machine.currentIdleState(cpu: 0) == nil }) {
      _ = machine.sendReschedule(to: 0)
      first.join()
      XCTFail("the first CPU's later wake was not reprogrammed")
      return
    }
    first.join()
    XCTAssertEqual(machine.idleResidency(cpu: 0, state: 2)?.entries, 2)
    XCTAssertEqual(machine.idleResidency(cpu: 1, state: 2)?.entries, 1)
    XCTAssertNil(fixture.alarm.earliestWake())
  }

  /// Withdrawing a registration before its deadline removes it from the one
  /// alarm rather than leaving a stale wake to consume a later stay.
  func testWithdrawnIdleWakeDoesNotRetargetTheAlarm() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    let alarm = HostedKernelIdleWakeAlarm(machine: machine)
    XCTAssertTrue(alarm.enteringIdle(on: 0, wakeAt: 4_000))
    XCTAssertTrue(alarm.enteringIdle(on: 1, wakeAt: 2_000))
    XCTAssertEqual(alarm.earliestWake()?.cpu, 1)
    alarm.leftIdle(on: 1)
    XCTAssertEqual(alarm.earliestWake()?.cpu, 0)
    XCTAssertEqual(alarm.earliestWake()?.deadline, 4_000)
    alarm.leftIdle(on: 0)
    XCTAssertNil(alarm.earliestWake())
  }
}
