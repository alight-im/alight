import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedKernel
import TarwinSchedHosted
import TarwinTime
import TarwinTimeDeep
import XCTest

private final class HostedKernelPlatformFixture: @unchecked Sendable {
  let machine: HostedMachine
  let tables: HostedKernelSchedulerTables
  let records: UnsafeMutableBufferPointer<KernelSchedulerThread>
  let targetStorage: UnsafeMutableBufferPointer<UInt64>
  let targetMeters: [SchedulerTargetMeter]
  let timerLanes: HostedKernelTimerLanes
  let clockStorage: UnsafeMutablePointer<SystemClocks>

  private static func require<T>(_ value: T?, _ fact: String) -> T {
    guard let value else { preconditionFailure(fact) }
    return value
  }

  init() {
    let machine = Self.require(
      HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)),
      "the fixed two-CPU hosted machine is valid")
    let points = [
      Self.require(
        HostedOperatingPoint(hz: 600, capacity: 100, powerMicrowatts: 300),
        "the slow operating point is valid"),
      Self.require(
        HostedOperatingPoint(hz: 1_200, capacity: 200, powerMicrowatts: 600),
        "the fast operating point is valid"),
    ]
    precondition(machine.installClusters([
      HostedClusterDescription(cpus: 0..<2, points: points, transitionLatency: 40)
    ]))
    let light = Self.require(
      HostedIdleState(
        entryLatency: 20, wakeLatency: 80, minResidency: 200,
        localTimerStops: false, losesContext: false),
      "the light idle state is valid")
    precondition(machine.installIdleStates([.architectural, light], cpus: 0..<2))
    let boost = Self.require(
      FrequencyBoostPolicy(
        background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0,
        deadline: 0),
      "a zero boost policy is valid")
    let latency = IdleLatencyPolicy(
      background: .max, utility: 1_000, normal: 500, initiated: 250,
      interactive: 100, deadline: 0)
    tables = Self.require(
      HostedKernelSchedulerTables(
        machine: machine, frequencyBoost: boost,
        idlePower: [[20, 5], [20, 5]], idleLatencyPolicy: latency),
      "the fixed machine tables are valid")
    self.machine = machine

    records = UnsafeMutableBufferPointer<KernelSchedulerThread>.allocate(capacity: 8)
    for index in records.indices {
      records.baseAddress!.advanced(by: index).initialize(to: KernelSchedulerThread())
    }

    targetStorage = .allocate(capacity: 2 * SchedulerTargetMeter.storageWords)
    var meters: [SchedulerTargetMeter] = []
    for cpu in 0..<2 {
      let start = targetStorage.baseAddress!.advanced(by: cpu * SchedulerTargetMeter.storageWords)
      meters.append(Self.require(
        SchedulerTargetMeter(storage: UnsafeMutableBufferPointer(
          start: start, count: SchedulerTargetMeter.storageWords)),
        "one fixed CPU's target-meter storage is valid"))
    }
    targetMeters = meters

    timerLanes = Self.require(
      HostedKernelTimerLanes(
        cpuCount: 2, timerSlotsPerCPU: 4, centerSlotsPerCPU: 4, wakesSystem: true),
      "the fixed machine's deep timer lanes are valid")
    clockStorage = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clockStorage.initialize(to: Self.require(
      SystemClocks(frequency: machine.counterFrequency, counter: machine.counter()),
      "the fixed machine's clock is valid"))
  }

  deinit {
    records.baseAddress!.deinitialize(count: records.count)
    records.deallocate()
    targetStorage.baseAddress!.deinitialize(count: targetStorage.count)
    targetStorage.deallocate()
    clockStorage.deinitialize(count: 1)
    clockStorage.deallocate()
  }
}

private enum HostedKernelPlatformOwner: HostedKernelSchedulerOwner {
  static let fixture = HostedKernelPlatformFixture()

  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress!.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalThreadExited(_ thread: UInt64) {}
  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static func deepTimerLane(on cpu: Int) -> UnsafeMutablePointer<DeepTimerLane>? {
    fixture.timerLanes.lane(on: cpu)
  }

  static func deepTimerSchedulerSource(on cpu: Int) -> DeepDeadlineKey? {
    fixture.timerLanes.schedulerSource(on: cpu)
  }

  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < fixture.targetMeters.count else { return nil }
    return fixture.targetMeters[cpu]
  }

  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static func directWaitExpired<Platform: KernelSchedulerPlatform>(
    _ thread: UInt64, on queue: inout KernelDirectCPU<Platform>
  ) {
    fatalError("the platform fixture composes no direct waits")
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("hosted scheduler fault \(fault)")
  }
}

private typealias HostedTestPlatform = HostedKernelSchedulerPlatform<HostedKernelPlatformOwner>

private final class HostedInterruptLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [HostedInterruptSource] = []

  func append(_ source: HostedInterruptSource) {
    lock.lock()
    storage.append(source)
    lock.unlock()
  }

  var sources: [HostedInterruptSource] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

final class HostedKernelPlatformTests: XCTestCase {
  /// Deep lane construction fails closed on geometry that cannot hold the
  /// lane queues and scheduler source, and valid lanes are per-CPU objects.
  func testHostedTimerLanesValidateTheirFixedGeometry() throws {
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 0, timerSlotsPerCPU: 1, centerSlotsPerCPU: 3, wakesSystem: true))
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 1, timerSlotsPerCPU: 0, centerSlotsPerCPU: 3, wakesSystem: true))
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 1, timerSlotsPerCPU: 1, centerSlotsPerCPU: 2, wakesSystem: true))

    let lanes = try XCTUnwrap(HostedKernelTimerLanes(
      cpuCount: 2, timerSlotsPerCPU: 1, centerSlotsPerCPU: 3, wakesSystem: true))
    XCTAssertNotNil(lanes.lane(on: 0))
    XCTAssertNotNil(lanes.lane(on: 1))
    XCTAssertNil(lanes.lane(on: 2))
    XCTAssertNotNil(lanes.schedulerSource(on: 0))
    XCTAssertNotNil(lanes.schedulerSource(on: 1))
    XCTAssertNil(lanes.schedulerSource(on: 2))
  }

  /// Boot can compose the kernel scheduler against the hosted machine and
  /// borrow stable frequency and idle tables built from its hardware facts.
  func testHostedTablesPinMachineFactsForTheKernelScheduler() throws {
    XCTAssertNotNil(KernelScheduler<HostedTestPlatform>.storageBytes(
      cpus: 2, threadsPerCPU: 8, timerSlots: 8))

    // The composed machine is not only the register machine: its section
    // 12.11 measure reaches the same pinned meter the platform reports.
    var metered = HostedTestPlatform.machine(on: 0)
    let runningAt = HostedKernelPlatformOwner.fixture.machine.counter()
    metered.schedulerMeasure(.wakeToRunning(
      cpu: 0, thread: 1, qos: SchedClass.interactive,
      wokenAt: runningAt - 10, selectedAt: runningAt - 4))
    let meter = try XCTUnwrap(HostedTestPlatform.targetMeter(on: 0))
    XCTAssertEqual(meter.interactiveWake.count, 1)
    XCTAssertEqual(meter.interactiveWake.sum, 10)

    let domain = try XCTUnwrap(HostedTestPlatform.frequencyDomain(cluster: 0))
    XCTAssertEqual(domain.points.count, 2)
    XCTAssertEqual(domain.points[0].hz, 600)
    XCTAssertEqual(domain.points[0].capacity, 500_000_000)
    XCTAssertEqual(domain.points[1].hz, 1_200)
    XCTAssertEqual(domain.points[1].capacity, 1_000_000_000)
    XCTAssertNil(HostedTestPlatform.frequencyDomain(cluster: 2))

    let states = HostedTestPlatform.idleStates(on: 1)
    XCTAssertEqual(states.count, 2)
    XCTAssertEqual(states[0].power, 20)
    XCTAssertEqual(states[1].power, 5)
    XCTAssertEqual(states[1].entryLatency, 20)
    XCTAssertEqual(states[1].exitLatency, 60)
    XCTAssertEqual(states[1].targetResidency, 200)
    XCTAssertEqual(HostedTestPlatform.idleStates(on: 2).count, 0)
    XCTAssertEqual(
      HostedTestPlatform.idleLatencyPolicy,
      HostedKernelPlatformOwner.fixture.tables.idleLatencyPolicy)
  }

  /// Platform hooks act on the virtual CPU's real comparator, interrupt
  /// mask and inter-processor interrupt rather than a host-only stand-in.
  func testHostedPlatformUsesMachineInterruptHardware() throws {
    let machine = HostedKernelPlatformOwner.fixture.machine
    let delivered = HostedInterruptLog()
    machine.setInterruptHandler { interrupt in
      delivered.append(interrupt.source)
    }
    defer { machine.setInterruptHandler(nil) }

    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertEqual(HostedTestPlatform.currentCPU(), 0)
      XCTAssertEqual(HostedTestPlatform.counterTicks(), machine.counter())
      XCTAssertEqual(HostedTestPlatform.maskInterrupts(), 1)
      HostedTestPlatform.restoreInterrupts(0)
      XCTAssertTrue(HostedTestPlatform.setDeadline(machine.counter() + 20))
      machine.advanceCounter(by: 20)
      machine.pollInterrupts()
      XCTAssertTrue(HostedTestPlatform.setDeadline(nil))
      XCTAssertTrue(HostedTestPlatform.sendReschedule(to: 1))
    })

    XCTAssertEqual(delivered.sources, [.timer])
  }

  /// A lane timer object and the scheduler's own wake share one architectural
  /// comparator through the deadline center. The earlier timer-object window
  /// wins the compare even though the platform was asked to publish only the
  /// scheduler source.
  func testDeepTimerLaneCoalescesTimerObjectsIntoTheMachineComparator() throws {
    let machine = HostedKernelPlatformOwner.fixture.machine
    let lanes = HostedKernelPlatformOwner.fixture.timerLanes
    let lane = try XCTUnwrap(lanes.lane(on: 0))
    let clocks = HostedKernelPlatformOwner.fixture.clockStorage
    let counterAtArm = machine.counter()
    let clock = clocks.pointee
    let armedTime = try XCTUnwrap(clock.read(counter: counterAtArm))
    let objectDeadline = armedTime.monotonic + 80
    let schedulerDeadline = armedTime.monotonic + 150
    let key = try XCTUnwrap(lane.pointee.arm(
      on: .monotonic, deadline: objectDeadline, clock: clock, counter: counterAtArm,
      tolerance: .strict, cookie: 91))

    let delivered = HostedInterruptLog()
    machine.setInterruptHandler { interrupt in
      delivered.append(interrupt.source)
    }
    defer { machine.setInterruptHandler(nil) }

    var output = Array(
      repeating: DeepTimerExpiration(
        domain: .monotonic,
        expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
      count: 1)
    var programmed: KernelSchedulerWakeResult?
    var earlySources: [HostedInterruptSource] = []
    var begin: KernelSchedulerComparatorInterruptBegin?
    var end: KernelSchedulerComparatorInterruptEnd?
    var withdrawn: KernelSchedulerWakeResult?
    try XCTUnwrap(machine.run(cpu: 0) {
      programmed = HostedTestPlatform.programWake(
        on: 0, schedulerWake: .atMonotonic(schedulerDeadline), at: armedTime)
      HostedTestPlatform.restoreInterrupts(0)

      XCTAssertTrue(machine.advanceCounter(by: 79))
      machine.pollInterrupts()
      earlySources = delivered.sources
      XCTAssertTrue(machine.advanceCounter(by: 1))
      machine.pollInterrupts()

      begin = output.withUnsafeMutableBufferPointer { buffer in
        HostedTestPlatform.beginDeepTimerInterrupt(on: 0, into: buffer)
      }
      end = HostedTestPlatform.finishDeepTimerInterrupt(on: 0)
      withdrawn = HostedTestPlatform.programWake(on: 0, schedulerWake: .none, at: armedTime)
    })

    XCTAssertEqual(programmed, .programmed(objectDeadline))
    XCTAssertEqual(earlySources, [])
    XCTAssertEqual(delivered.sources, [.timer])
    XCTAssertEqual(begin?.schedulerWorkDue, false)
    XCTAssertEqual(begin?.batch.deadline?.source, lane.pointee.laneQueueSource(.monotonic))
    XCTAssertEqual(output[0].expiration.cookie, 91)
    XCTAssertEqual(end?.wake, .programmed(schedulerDeadline))
    XCTAssertEqual(withdrawn, .programmed(nil))
    XCTAssertFalse(lane.pointee.cancel(key, clock: clock, counter: machine.counter()))
  }

  /// A frequency hook reaches the cluster actuator and observes the same
  /// transition latency the hosted hardware applies.
  func testHostedPlatformRequestsMachineFrequency() throws {
    let machine = HostedKernelPlatformOwner.fixture.machine
    let askedAt = machine.counter()
    let effectiveAt = try XCTUnwrap(
      HostedTestPlatform.requestFrequency(cluster: 0, hz: 1_200, now: askedAt))
    XCTAssertEqual(effectiveAt, askedAt + 40)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 600)
    machine.advanceCounter(by: 40)
    XCTAssertEqual(machine.frequency(ofCPU: 0), 1_200)
    XCTAssertNil(HostedTestPlatform.requestFrequency(cluster: 2, hz: 1_200, now: askedAt))
  }
}
