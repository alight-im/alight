import Dispatch
import Foundation
import TarwinArchHostedMachine
import TarwinPower
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinSchedHosted
import TarwinTime
import TarwinTimeDeep
import TarwinThermal
import XCTest

/// Exercise frequency operations through the generic kernel-platform witness
/// table, exactly as `KernelScheduler` does. Calling a concrete owner's static
/// member directly would not prove that the refined hosted frequency-owner
/// implementation is the witness the scheduler receives.
private func kernelPlatformRequestFrequency<Platform: KernelSchedulerPlatform>(
  for _: Platform.Type, cluster: UInt32, hz: UInt64, now: UInt64
) -> UInt64? {
  Platform.requestFrequency(cluster: cluster, hz: hz, now: now)
}

private func kernelPlatformApplyPendingFrequency<Platform: KernelSchedulerPlatform>(
  for _: Platform.Type, on cpu: Int, report: (UInt64) -> Void
) {
  Platform.applyPendingFrequency(on: cpu, report: report)
}

private func kernelOwnerDeepTimerLane<Owner: HostedKernelSchedulerOwner>(
  for _: Owner.Type, on cpu: Int
) -> UnsafeMutablePointer<DeepTimerLane>? {
  Owner.deepTimerLane(on: cpu)
}

private func kernelOwnerDeepTimerSchedulerSource<Owner: HostedKernelSchedulerOwner>(
  for _: Owner.Type, on cpu: Int
) -> DeepDeadlineKey? {
  Owner.deepTimerSchedulerSource(on: cpu)
}

private func kernelOwnerEnergyRunBook<Owner: HostedKernelSchedulerOwner>(
  for _: Owner.Type, on cpu: Int
) -> SchedulerEnergyRunBook? {
  Owner.energyRunBook(on: cpu)
}

private func kernelOwnerEnergyModels<Owner: HostedKernelSchedulerOwner>(
  for _: Owner.Type
) -> SchedulerCPUEnergyAccountingModel? {
  Owner.energyModels()
}

private func kernelOwnerTargetMeter<Owner: HostedKernelSchedulerOwner>(
  for _: Owner.Type, on cpu: Int
) -> SchedulerTargetMeter? {
  Owner.targetMeter(on: cpu)
}

private struct HostedLaneTestHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() { programmed = nil }
}

struct HostedWorkIntervalSlice: Equatable {
  var thread: UInt64
  var fromCounter: UInt64
  var toCounter: UInt64
  var cpu: Int
  var capacity: UInt32
}

final class HostedWorkIntervalSliceLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [HostedWorkIntervalSlice] = []

  func append(_ slice: HostedWorkIntervalSlice) {
    lock.lock()
    storage.append(slice)
    lock.unlock()
  }

  func take() -> [HostedWorkIntervalSlice] {
    lock.lock()
    defer { lock.unlock() }
    let slices = storage
    storage.removeAll()
    return slices
  }
}

final class HostedKernelPlatformFixture: @unchecked Sendable {
  let machine: HostedMachine
  let tables: HostedKernelSchedulerTables
  let records: UnsafeMutableBufferPointer<KernelSchedulerThread>
  let workIntervalSlices = HostedWorkIntervalSliceLog()
  let targetMeters: HostedKernelTargetMeterComposition
  let timerLanes: HostedKernelTimerLanes
  let clockStorage: UnsafeMutablePointer<SystemClocks>
  let accountingLanes: UnsafeMutableBufferPointer<CPUTimeLane>
  let processClock: UnsafeMutablePointer<ProcessCPUTime>
  let threadClocks: UnsafeMutablePointer<ThreadCPUTime>
  let energy: HostedKernelEnergyComposition
  let cpuAccounting: HostedKernelCPUAccountingComposition
  let frequencyActuator: HostedKernelFrequencyActuator
  var energyRunBook: SchedulerEnergyRunBook { energy.runBook }
  private let energyLedgerLock = NSLock()
  private var openEnergyAccountStorage: [SchedulerEnergyAccount?] = [nil, nil]
  private let accountingAdvanceLock = NSLock()
  private var accountingBeginAdvanceStorage: UInt64 = 0
  private let realtimeLock = NSLock()
  private var realtimeUsedPpb: UInt64 = 0
  private var realtimeHeldByThread: [UInt64: UInt64] = [:]

  var realtimeUsed: UInt64 {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    return realtimeUsedPpb
  }

  func realtimePlacement(thread: UInt64) -> UInt64 {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    let held = realtimeHeldByThread[thread] ?? 0
    return realtimeUsedPpb >= held ? realtimeUsedPpb - held : 0
  }

  func transactRealtime(
    thread: UInt64, old: UInt64, new: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    guard realtimeHeldByThread[thread] ?? 0 == old, realtimeUsedPpb >= old else { return nil }
    let excluding = realtimeUsedPpb - old
    guard new <= 1_000_000_000 - min(excluding, 1_000_000_000) else { return nil }
    let result = mutation()
    if result.commit {
      realtimeHeldByThread[thread] = new == 0 ? nil : new
      realtimeUsedPpb = excluding + new
    }
    return result.outcome
  }

  func setAccountingBeginAdvance(_ advance: UInt64) {
    accountingAdvanceLock.lock()
    accountingBeginAdvanceStorage = advance
    accountingAdvanceLock.unlock()
  }

  func accountingBeginAdvance() -> UInt64 {
    accountingAdvanceLock.lock()
    defer { accountingAdvanceLock.unlock() }
    return accountingBeginAdvanceStorage
  }

  /// Open once, then reuse, one fixture process-energy account. The account
  /// models one kernel process object; keeping it open is intentional because
  /// process account lifetime is outside the scheduler boundary.
  func energyAccount(slot: Int) -> SchedulerEnergyAccount? {
    energyLedgerLock.lock()
    defer { energyLedgerLock.unlock() }
    guard openEnergyAccountStorage.indices.contains(slot) else { return nil }
    if let account = openEnergyAccountStorage[slot] { return account }
    let account = energy.withAccountOwner { $0.openProcess(at: slot) }
    openEnergyAccountStorage[slot] = account
    return account
  }

  func sampleEnergy(slot: Int, at now: UInt64) -> SchedulerEnergyUsageSample? {
    energyLedgerLock.lock()
    defer { energyLedgerLock.unlock() }
    guard openEnergyAccountStorage.indices.contains(slot),
      let account = openEnergyAccountStorage[slot]
    else { return nil }
    return energy.withAccountOwner { $0.sample(account, at: now) }
  }

  private static func require<T>(_ value: T?, _ fact: String) -> T {
    guard let value else { preconditionFailure(fact) }
    return value
  }

  init() {
    let machine = Self.require(
      HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)),
      "the fixed two-CPU hosted machine is valid")
    if HostedMachine.exceptionStacksSupported {
      precondition(machine.installExceptionStacks(shadowStacks: false))
    }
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
    precondition(machine.installPerformanceControls([
      HostedPerformanceControlDescription(
        cluster: 0, controls: [10, 20], coordination: .anyCPU)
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
    frequencyActuator = Self.require(
      HostedKernelFrequencyActuator(machine: machine, remoteDelayNanoseconds: 5),
      "the fixed machine's coordinated frequency actuator is valid")

    records = UnsafeMutableBufferPointer<KernelSchedulerThread>.allocate(capacity: 8)
    for index in records.indices {
      records.baseAddress!.advanced(by: index).initialize(to: KernelSchedulerThread())
    }

    targetMeters = Self.require(
      HostedKernelTargetMeterComposition.pin(machine: machine),
      "the fixed machine's target-meter composition is valid")

    timerLanes = Self.require(
      HostedKernelTimerLanes.pin(
        machine: machine, timerSlotsPerCPU: 4, centerSlotsPerCPU: 4, wakesSystem: true),
      "the fixed machine's deep timer lanes are valid")
    clockStorage = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clockStorage.initialize(to: Self.require(
      SystemClocks(frequency: machine.counterFrequency, counter: machine.counter()),
      "the fixed machine's clock is valid"))

    accountingLanes = UnsafeMutableBufferPointer<CPUTimeLane>.allocate(capacity: machine.cpuCount)
    accountingLanes.initialize(repeating: CPUTimeLane())
    processClock = UnsafeMutablePointer<ProcessCPUTime>.allocate(capacity: 1)
    processClock.initialize(
      to: ProcessCPUTime(id: 1, frequency: machine.counterFrequency, lanes: accountingLanes)!)
    threadClocks = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: records.count)
    for index in 1..<records.count {
      threadClocks.advanced(by: index).initialize(
        to: ThreadCPUTime(id: UInt64(index), process: 1)!)
    }
    cpuAccounting = Self.require(
      HostedKernelCPUAccountingComposition.pin(slotCapacity: records.count),
      "the fixed CPU-accounting composition is valid")
    for index in 1..<records.count {
      precondition(unsafe cpuAccounting.bind(
        thread: UInt64(index), process: 1,
        threadClock: threadClocks.advanced(by: index), processClock: processClock))
    }

    energy = Self.require(
      HostedKernelEnergyComposition.pin(
        id: 91, accountCapacity: 2, counterCapacity: 1, tables: tables),
      "the fixed process-energy composition is valid")
  }

  deinit {
    for index in 1..<records.count {
      threadClocks.advanced(by: index).deinitialize(count: 1)
    }
    threadClocks.deallocate()
    processClock.deinitialize(count: 1)
    processClock.deallocate()
    accountingLanes.deallocate()
    records.baseAddress!.deinitialize(count: records.count)
    records.deallocate()
    clockStorage.deinitialize(count: 1)
    clockStorage.deallocate()
  }
}

private enum HostedKernelPlatformOwner: HostedKernelFrequencyOwner, HostedKernelTargetMeterOwner,
  HostedKernelDeepTimerOwner, HostedKernelEnergyOwner, HostedKernelCPUAccountingOwner
{
  static let fixture = HostedKernelPlatformFixture()

  static var machine: HostedMachine { fixture.machine }
  static var schedulerTables: HostedKernelSchedulerTables { fixture.tables }

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread < UInt64(fixture.records.count) else { return nil }
    return fixture.records.baseAddress!.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0,
      jobUsedPpb: fixture.realtimePlacement(thread: thread),
      jobLimitPpb: 1_000_000_000, entitled: true)
  }

  static func transactDeadlineReservation(
    thread: UInt64, oldPpb: UInt64, newPpb: UInt64,
    mutation: () -> KernelDeadlineReservationMutationResult
  ) -> SchedulerDeadlineMutationOutcome? {
    fixture.transactRealtime(thread: thread, old: oldPpb, new: newPpb, mutation: mutation)
  }

  static func thermalCeilingHz(cluster: UInt32) -> UInt64 { .max }

  static var frequencyActuator: HostedKernelFrequencyActuator { fixture.frequencyActuator }

  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 { 0 }
  static func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {
    fixture.workIntervalSlices.append(HostedWorkIntervalSlice(
      thread: thread, fromCounter: fromCounter, toCounter: toCounter,
      cpu: cpu, capacity: capacity))
  }
  static func workIntervalThreadExited(_ thread: UInt64) {}

  static var cpuAccountingComposition: HostedKernelCPUAccountingComposition {
    fixture.cpuAccounting
  }

  // The accounting-open measurement hook is owner-specific test evidence, so
  // this owner overrides only begin. End uses the standard composition owner
  // implementation and both sides share the same pinned exact-match binding.
  static func beginCPUAccountingRun(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    let run = cpuAccountingComposition.withBinding { binding in
      binding.begin(thread: thread, cpu: cpu, counter: counter)
    }
    let advance = fixture.accountingBeginAdvance()
    if advance != 0 { _ = fixture.machine.advanceCounter(by: advance) }
    return run
  }

  static func preemptionWindowClosed(_ window: PreemptionWindow, on cpu: Int) {}
  static func timerObjectsWake(on cpu: Int, at now: SystemTime) -> TimerWakePlan { .none }
  static func fireTimerObjects(on cpu: Int, at now: SystemTime) {}
  static var timerLanes: HostedKernelTimerLanes { fixture.timerLanes }

  static func deepTimerClocks() -> UnsafePointer<SystemClocks>? {
    UnsafePointer(fixture.clockStorage)
  }

  static var targetMeterComposition: HostedKernelTargetMeterComposition {
    fixture.targetMeters
  }

  static func targetSharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { false }

  static var energyComposition: HostedKernelEnergyComposition { fixture.energy }

  static func energyAccount(thread: UInt64) -> SchedulerEnergyAccount? {
    switch thread {
    case 5: return fixture.energyAccount(slot: 1)
    case 7: return fixture.energyAccount(slot: 0)
    default: return nil
    }
  }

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

private final class HostedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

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
  /// The hosted CPU-accounting composition pins the exact-match directory and
  /// its power-of-two index. The platform fixture's thread clocks are live
  /// bindings in that directory rather than a hand-indexed lookup copied into
  /// the owner.
  func testHostedCPUAccountingCompositionPinsFixedDirectory() throws {
    XCTAssertNil(HostedKernelCPUAccountingComposition.pin(slotCapacity: 0))
    let composition = try XCTUnwrap(HostedKernelCPUAccountingComposition.pin(slotCapacity: 3))
    XCTAssertEqual(composition.slotCapacity, 3)
    XCTAssertEqual(composition.bucketCount, 4)
    XCTAssertEqual(composition.liveCount, 0)

    let fixture = HostedKernelPlatformOwner.fixture
    XCTAssertEqual(fixture.cpuAccounting.liveCount, fixture.records.count - 1)
    XCTAssertTrue(fixture.cpuAccounting.isBound(thread: 1))
    XCTAssertFalse(fixture.cpuAccounting.isBound(thread: 0))
    XCTAssertFalse(fixture.cpuAccounting.isBound(thread: UInt64(fixture.records.count)))
  }

  /// The pinned hosted directory is the live fixed binding, not only storage
  /// audit: registration validates clock identity, a run opens and closes
  /// exactly once, and an open run keeps its clock storage bound until the
  /// final close.
  func testHostedCPUAccountingCompositionRunsAndUnbinds() throws {
    let composition = try XCTUnwrap(HostedKernelCPUAccountingComposition.pin(slotCapacity: 2))
    let lanes = UnsafeMutableBufferPointer<CPUTimeLane>.allocate(capacity: 1)
    lanes.initialize(repeating: CPUTimeLane())
    let processClock = UnsafeMutablePointer<ProcessCPUTime>.allocate(capacity: 1)
    processClock.initialize(
      to: ProcessCPUTime(id: 77, frequency: 1_000_000_000, lanes: lanes)!)
    let threadClock = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: 1)
    threadClock.initialize(to: ThreadCPUTime(id: 10, process: 77)!)
    defer {
      threadClock.deinitialize(count: 1)
      threadClock.deallocate()
      processClock.deinitialize(count: 1)
      processClock.deallocate()
      lanes.deinitialize()
      lanes.deallocate()
    }

    XCTAssertTrue(unsafe composition.bind(
      thread: 10, process: 77, threadClock: threadClock, processClock: processClock))
    XCTAssertFalse(unsafe composition.bind(
      thread: 10, process: 77, threadClock: threadClock, processClock: processClock))
    XCTAssertTrue(composition.isBound(thread: 10))
    XCTAssertEqual(composition.liveCount, 1)

    let run = try XCTUnwrap(composition.withBinding { binding in
      binding.begin(thread: 10, cpu: 0, counter: 100)
    })
    XCTAssertNil(composition.withBinding { binding in
      binding.begin(thread: 10, cpu: 0, counter: 110)
    })
    XCTAssertFalse(composition.unbind(thread: 10))
    XCTAssertTrue(composition.withBinding { binding in
      binding.end(run, counter: 160)
    })
    XCTAssertFalse(composition.withBinding { binding in
      binding.end(run, counter: 170)
    })
    XCTAssertEqual(processClock.pointee.processNanoseconds { _ in 0 }, 60)
    XCTAssertTrue(composition.unbind(thread: 10))
    XCTAssertFalse(composition.isBound(thread: 10))
    XCTAssertEqual(composition.liveCount, 0)
  }

  /// Deep lane construction fails closed on geometry that cannot hold the
  /// lane queues and scheduler source, and valid lanes are per-CPU objects.
  func testHostedTimerLanesValidateTheirFixedGeometry() throws {
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 0, timerSlotsPerCPU: 1, centerSlotsPerCPU: 4, wakesSystem: true))
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 1, timerSlotsPerCPU: 0, centerSlotsPerCPU: 4, wakesSystem: true))
    XCTAssertNil(HostedKernelTimerLanes(
      cpuCount: 1, timerSlotsPerCPU: 1, centerSlotsPerCPU: 3, wakesSystem: true))

    let lanes = try XCTUnwrap(HostedKernelTimerLanes(
      cpuCount: 2, timerSlotsPerCPU: 1, centerSlotsPerCPU: 4, wakesSystem: true))
    XCTAssertNotNil(lanes.lane(on: 0))
    XCTAssertNotNil(lanes.lane(on: 1))
    XCTAssertNil(lanes.lane(on: 2))
    let source0 = try XCTUnwrap(lanes.schedulerSource(on: 0))
    let source1 = try XCTUnwrap(lanes.schedulerSource(on: 1))
    XCTAssertNil(lanes.schedulerSource(on: 2))
    let lane0 = try XCTUnwrap(lanes.lane(on: 0))
    let lane1 = try XCTUnwrap(lanes.lane(on: 1))
    XCTAssertEqual(
      lane0.pointee.deadlineSourceToken(source0),
      HostedKernelTimerLanes.schedulerToken(on: 0))
    XCTAssertEqual(
      lane1.pointee.deadlineSourceToken(source1),
      HostedKernelTimerLanes.schedulerToken(on: 1))
    XCTAssertNotEqual(source0, source1)
    XCTAssertEqual(lanes.schedulerBinding(on: 0)?.token, HostedKernelTimerLanes.schedulerToken(on: 0))
    XCTAssertEqual(lanes.schedulerBinding(on: 1)?.cpu, 1)
    XCTAssertNil(lanes.schedulerBinding(on: 2))
    XCTAssertEqual(lanes.sleepTimerBinding(on: 0)?.queueIdentity, 1)
    XCTAssertEqual(lanes.sleepTimerBinding(on: 1)?.queueIdentity, 2)
    XCTAssertNotNil(lanes.schedulerSources(on: 0))
    XCTAssertNotNil(lanes.schedulerSources(on: 1))
    XCTAssertNil(lanes.schedulerSources(on: 2))

    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let machineLanes = try XCTUnwrap(HostedKernelTimerLanes.pin(
      machine: machine, timerSlotsPerCPU: 1, centerSlotsPerCPU: 4, wakesSystem: true))
    XCTAssertEqual(machineLanes.cpuCount, machine.cpuCount)
    XCTAssertNotNil(machineLanes.lane(on: machine.cpuCount - 1))
    XCTAssertNil(machineLanes.lane(on: machine.cpuCount))
  }

  /// Scheduler sleep arm, foreign cancellation and split draining use the
  /// exact typed system-clock mutation boundary. Owner mutation repairs the
  /// hosted comparator with its projection; foreign cancellation carries
  /// center evidence rather than writing the other processor's compare.
  func testHostedSleepTimerMutationUsesTypedSystemClockComposition() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let clock = fixture.clockStorage.pointee
    var slots = Array(repeating: TimerSlot(), count: 2)
    try slots.withUnsafeMutableBufferPointer { storage in
      guard var queue = unsafe OneShotTimers(
        storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
      else {
        XCTFail("exact scheduler queue construction refused")
        return
      }
      let armedAt = machine.counter()
      let now = try XCTUnwrap(clock.read(counter: armedAt))
      var armed: TimerKey?
      try XCTUnwrap(machine.run(cpu: 0) {
        armed = HostedTestPlatform.armSleepTimerAndRepair(
          on: 0, queue: &queue, deadline: now.monotonic + 100,
          tolerance: .strict, slack: nil, cookie: 66,
          clock: clock, counter: armedAt)
      })
      XCTAssertNotNil(armed)
      XCTAssertEqual(queue.count, 1)
      let lane = try XCTUnwrap(fixture.timerLanes.lane(on: 0))
      let sleepKey = try XCTUnwrap(fixture.timerLanes.sleepTimerBinding(on: 0)?.key)
      let sample = try XCTUnwrap(clock.read(counter: machine.counter()))
      XCTAssertEqual(lane.pointee.nextDeadline(at: sample)?.source, sleepKey)

      var foreign: DeepTimerRemoteResult<Bool>?
      let armedKey = try XCTUnwrap(armed)
      try XCTUnwrap(machine.run(cpu: 1) {
        foreign = HostedTestPlatform.cancelSleepTimerAndRemoteNeed(
          on: 0, queue: &queue, armedKey,
          clock: clock, counter: machine.counter())
      })
      let foreignResult = try XCTUnwrap(foreign)
      XCTAssertEqual(foreignResult.mutation, true)
      _ = try XCTUnwrap(foreignResult.need)
      XCTAssertEqual(queue.count, 0)

      let rearmedAt = machine.counter()
      let rearmedNow = try XCTUnwrap(clock.read(counter: rearmedAt))
      try XCTUnwrap(machine.run(cpu: 0) {
        armed = HostedTestPlatform.armSleepTimerAndRepair(
          on: 0, queue: &queue, deadline: rearmedNow.monotonic + 40,
          tolerance: .strict, slack: nil, cookie: 67,
          clock: clock, counter: rearmedAt)
        XCTAssertTrue(machine.advanceCounter(by: 1_000))
      })
      var expiration = TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)
      var drained: Int?
      try XCTUnwrap(machine.run(cpu: 0) {
        drained = withUnsafeMutablePointer(to: &expiration) { pointer in
          let output = UnsafeMutableBufferPointer(start: pointer, count: 1)
          return HostedTestPlatform.drainSleepTimerExpirationsAndPublish(
            on: 0, queue: &queue, clock: clock, counter: machine.counter(), output: output)
        }
        _ = HostedTestPlatform.finishDeepTimerInterrupt(on: 0)
      })
      XCTAssertEqual(drained, 1)
      XCTAssertEqual(expiration.cookie, 67)
      XCTAssertEqual(queue.count, 0)
    }
  }

  /// Scheduler sleep migration uses the typed system-clock adapter in a
  /// hosted deep composition. Exact key/queue ownership is validated before
  /// export, the moved timer receives its destination key, both queue
  /// projections are center state before return and the destination owner's
  /// comparator need is the evidence sampled after publication.
  func testHostedSleepTimerMigrationUsesTypedSystemClockOwnership() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let clock = fixture.clockStorage.pointee
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        guard var source = unsafe OneShotTimers(
          storage: sourceStorage, identity: 1, domain: .monotonic, wakesSystem: false),
          var destination = unsafe OneShotTimers(
            storage: destinationStorage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact scheduler queue construction refused")
          return
        }
        let now = try XCTUnwrap(clock.read(counter: machine.counter()))
        let key = try XCTUnwrap(source.arm(
          deadline: now.monotonic + 100, at: now, tolerance: .strict, cookie: 77))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let remote = HostedTestPlatform.migrateSleepTimerQueueBatch(
          from: 0, to: 1, sourceQueue: &source, destinationQueue: &destination,
          clock: clock, counter: machine.counter(), output: entries)

        XCTAssertEqual(remote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.count, 1)
        XCTAssertEqual(entries[0].cookie, 77)
        XCTAssertEqual(entries[0].source.timer, key)
        XCTAssertNotEqual(entries[0].destination.timer, key)
        XCTAssertNotNil(remote.destinationNeed)
        let destinationLane = try XCTUnwrap(fixture.timerLanes.lane(on: 1))
        let sleepKey = try XCTUnwrap(fixture.timerLanes.sleepTimerBinding(on: 1)?.key)
        let sample = try XCTUnwrap(clock.read(counter: machine.counter()))
        XCTAssertEqual(destinationLane.pointee.nextDeadline(at: sample)?.source, sleepKey)

        let migratedKey = entries[0].destination.timer
        try XCTUnwrap(machine.run(cpu: 1) {
          let cleanup = HostedTestPlatform.cancelSleepTimerAndRemoteNeed(
            on: 1, queue: &destination, migratedKey,
            clock: clock, counter: machine.counter())
          XCTAssertEqual(cleanup?.mutation, true)
        })
        XCTAssertEqual(destination.count, 0)
      }
    }
  }

  /// A migration performed by the destination owner composes destructive
  /// export, projection publication and the architectural comparator repair
  /// as one serialized operation. The lane records the exact program before
  /// the operation returns, so the destination's post-repair evidence is
  /// quiet and the scheduler sends no self-interrupt for a comparator that
  /// is already exact; the foreign source owner keeps its kick evidence.
  func testHostedSleepTimerMigrationOnDestinationOwnerRepairsWithinTheOperation() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let clock = fixture.clockStorage.pointee
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        guard var source = unsafe OneShotTimers(
          storage: sourceStorage, identity: 1, domain: .monotonic, wakesSystem: false),
          var destination = unsafe OneShotTimers(
            storage: destinationStorage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact scheduler queue construction refused")
          return
        }
        let now = try XCTUnwrap(clock.read(counter: machine.counter()))
        let key = try XCTUnwrap(source.arm(
          deadline: now.monotonic + 100_000, at: now, tolerance: .strict, cookie: 78))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        var remote: DeepSystemClockMigrationRemote?
        try XCTUnwrap(machine.run(cpu: 1) {
          remote = HostedTestPlatform.migrateSleepTimerQueueBatch(
            from: 0, to: 1, sourceQueue: &source, destinationQueue: &destination,
            clock: clock, counter: machine.counter(), output: entries)
        })
        let ownerRemote = try XCTUnwrap(remote)
        XCTAssertEqual(
          ownerRemote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.count, 1)
        XCTAssertEqual(entries[0].cookie, 78)

        // The repair happened inside the migration operation: the lane's
        // program record is exact before return, and the destination
        // evidence sampled after it owes no kick. The source's evidence is
        // still computed for its foreign owner.
        let destinationLane = try XCTUnwrap(fixture.timerLanes.lane(on: 1))
        XCTAssertNotNil(destinationLane.pointee.programmedComparator)
        let destinationNeed = try XCTUnwrap(ownerRemote.destinationNeed)
        XCTAssertEqual(destinationNeed.action, DeepRemoteComparatorAction.none)
        XCTAssertFalse(destinationNeed.requiresKick)
        XCTAssertNotNil(ownerRemote.sourceNeed)

        let migratedKey = entries[0].destination.timer
        try XCTUnwrap(machine.run(cpu: 1) {
          let cleanup = HostedTestPlatform.cancelSleepTimerAndRemoteNeed(
            on: 1, queue: &destination, migratedKey,
            clock: clock, counter: machine.counter())
          XCTAssertEqual(cleanup?.mutation, true)
        })
        XCTAssertEqual(destination.count, 0)
      }
    }
  }

  /// A migration performed by the source owner retires the comparator belief
  /// for the deadline that just left its queue before returning. The hosted
  /// adapter routes the executing CPU's own architectural timer into the
  /// source-owner system-clock form, while the destination remains foreign
  /// hardware and receives only exact kick evidence.
  func testHostedSleepTimerMigrationOnSourceOwnerRepairsWithinTheOperation() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let clock = fixture.clockStorage.pointee
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        guard var source = unsafe OneShotTimers(
          storage: sourceStorage, identity: 1, domain: .monotonic, wakesSystem: false),
          var destination = unsafe OneShotTimers(
            storage: destinationStorage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact scheduler queue construction refused")
          return
        }
        let sourceLane = try XCTUnwrap(fixture.timerLanes.lane(on: 0))
        let destinationLane = try XCTUnwrap(fixture.timerLanes.lane(on: 1))
        let now = try XCTUnwrap(clock.read(counter: machine.counter()))
        let remainingDeadline = now.monotonic + 400_000
        var programmedWake: KernelSchedulerWakeResult?
        var expectedComparator: UInt64?
        try XCTUnwrap(machine.run(cpu: 0) {
          programmedWake = HostedTestPlatform.programWake(
            on: 0, schedulerWake: KernelSchedulerWakeSources(
              execution: .atMonotonic(remainingDeadline), sleepTimers: .none), at: now)
          expectedComparator = sourceLane.pointee.programmedComparator
          sourceLane.pointee.noteComparatorHardwareLost()
        })
        guard case .programmed = try XCTUnwrap(programmedWake) else {
          XCTFail("the source execution wake must reach its deep lane")
          return
        }
        let sourceComparator = try XCTUnwrap(expectedComparator)
        XCTAssertNil(sourceLane.pointee.programmedComparator)

        let key = try XCTUnwrap(source.arm(
          deadline: now.monotonic + 100_000, at: now, tolerance: .strict, cookie: 80))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        let destinationProgramBefore = destinationLane.pointee.programmedComparator
        var remote: DeepSystemClockMigrationRemote?
        try XCTUnwrap(machine.run(cpu: 0) {
          remote = HostedTestPlatform.migrateSleepTimerQueueBatch(
            from: 0, to: 1, sourceQueue: &source, destinationQueue: &destination,
            clock: clock, counter: machine.counter(), output: entries)
        })
        let ownerRemote = try XCTUnwrap(remote)
        XCTAssertEqual(
          ownerRemote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(source.count, 0)
        XCTAssertEqual(destination.count, 1)
        XCTAssertEqual(entries[0].cookie, 80)
        XCTAssertEqual(sourceLane.pointee.programmedComparator, sourceComparator)
        XCTAssertEqual(destinationLane.pointee.programmedComparator, destinationProgramBefore)
        XCTAssertEqual(ownerRemote.sourceNeed?.action, DeepRemoteComparatorAction.none)
        XCTAssertEqual(ownerRemote.sourceNeed?.requiresKick, false)
        XCTAssertNotNil(ownerRemote.destinationNeed)

        let migratedKey = entries[0].destination.timer
        try XCTUnwrap(machine.run(cpu: 1) {
          let cleanup = HostedTestPlatform.cancelSleepTimerAndRemoteNeed(
            on: 1, queue: &destination, migratedKey,
            clock: clock, counter: machine.counter())
          XCTAssertEqual(cleanup?.mutation, true)
        })
        try XCTUnwrap(machine.run(cpu: 0) {
          _ = HostedTestPlatform.programWake(
            on: 0, schedulerWake: KernelSchedulerWakeSources(
              execution: .none, sleepTimers: .none), at: now)
        })
        XCTAssertEqual(destination.count, 0)
      }
    }
  }

  /// A migration performed by neither owner keeps the foreign-evidence form:
  /// the destination lane's projection is center state before return, but no
  /// comparator is written by the migrating CPU and the destination evidence
  /// is the kick its owner owes.
  func testHostedSleepTimerMigrationFromThirdCPUKeepsForeignEvidence() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let clock = fixture.clockStorage.pointee
    var sourceSlots = Array(repeating: TimerSlot(), count: 2)
    var destinationSlots = Array(repeating: TimerSlot(), count: 2)
    try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
      try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
        guard var source = unsafe OneShotTimers(
          storage: sourceStorage, identity: 1, domain: .monotonic, wakesSystem: false),
          var destination = unsafe OneShotTimers(
            storage: destinationStorage, identity: 2, domain: .monotonic, wakesSystem: false)
        else {
          XCTFail("exact scheduler queue construction refused")
          return
        }
        let now = try XCTUnwrap(clock.read(counter: machine.counter()))
        let key = try XCTUnwrap(source.arm(
          deadline: now.monotonic + 100_000, at: now, tolerance: .strict, cookie: 79))
        let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 1)
        let uninitializedKey = DeepTimerKey(domain: .monotonic, timer: key)
        entries.initialize(repeating: DeepTimerMigrationEntry(
          domain: .monotonic, cookie: 0,
          source: uninitializedKey, destination: uninitializedKey))
        defer {
          entries.deinitialize()
          entries.deallocate()
        }

        // This host thread executes for no virtual CPU of the machine, so
        // the migration is foreign to both owners. Exact evidence: whatever
        // the lane believed about its comparator before the migration is
        // unchanged by it, because a foreign CPU never writes the owner's
        // hardware; the destination need is still published for that owner.
        let destinationLane = try XCTUnwrap(fixture.timerLanes.lane(on: 1))
        let programBefore = destinationLane.pointee.programmedComparator
        let remote = HostedTestPlatform.migrateSleepTimerQueueBatch(
          from: 0, to: 1, sourceQueue: &source, destinationQueue: &destination,
          clock: clock, counter: machine.counter(), output: entries)
        XCTAssertEqual(remote.batch, DeepTimerMigrationBatch(moved: 1, remaining: 0, refused: false))
        XCTAssertEqual(destinationLane.pointee.programmedComparator, programBefore)
        XCTAssertNotNil(remote.destinationNeed)

        let migratedKey = entries[0].destination.timer
        try XCTUnwrap(machine.run(cpu: 1) {
          let cleanup = HostedTestPlatform.cancelSleepTimerAndRemoteNeed(
            on: 1, queue: &destination, migratedKey,
            clock: clock, counter: machine.counter())
          XCTAssertEqual(cleanup?.mutation, true)
        })
        XCTAssertEqual(destination.count, 0)
      }
    }
  }

  /// Evacuated scheduler withdrawal is gated on exact empty-processor
  /// evidence, repairs or reports the lane comparator by ownership side, and
  /// restores a fresh identity-valid registration when the CPU returns.
  func testHostedTimerLanesWithdrawAndRestoreEvacuatedSchedulerSources() throws {
    let lanes = try XCTUnwrap(HostedKernelTimerLanes(
      cpuCount: 2, timerSlotsPerCPU: 1, centerSlotsPerCPU: 4, wakesSystem: true))
    let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
    var hardware0 = HostedLaneTestHardware()
    var hardware1 = HostedLaneTestHardware()
    for cpu in 0..<2 {
      let binding = try XCTUnwrap(lanes.schedulerBinding(on: cpu))
      let lane = try XCTUnwrap(lanes.lane(on: cpu))
      if cpu == 0 {
        XCTAssertEqual(
          programKernelSchedulerWake(
            lane: &lane.pointee, binding: binding, schedulerWake: .atMonotonic(100),
            clock: clock, hardware: &hardware0),
          .programmed(100))
      } else {
        XCTAssertEqual(
          programKernelSchedulerWake(
            lane: &lane.pointee, binding: binding, schedulerWake: .atMonotonic(200),
            clock: clock, hardware: &hardware1),
          .programmed(200))
      }
    }

    var occupiedEvacuation = KernelSchedulerEvacuation()
    occupiedEvacuation.remainingTimers = 1
    let occupiedLocal = try XCTUnwrap(lanes.withdrawEvacuatedScheduler(
      on: 0, evacuation: occupiedEvacuation, clock: clock, hardware: &hardware0))
    XCTAssertFalse(occupiedLocal.mutation)
    XCTAssertNil(occupiedLocal.comparator)
    XCTAssertNotNil(lanes.schedulerBinding(on: 0))
    let occupiedRemote = try XCTUnwrap(lanes.withdrawEvacuatedSchedulerFromRemote(
      on: 1, evacuation: occupiedEvacuation, clock: clock, counter: 0))
    XCTAssertFalse(occupiedRemote.mutation)
    XCTAssertNil(occupiedRemote.need)
    XCTAssertNotNil(lanes.schedulerBinding(on: 1))

    let emptyEvacuation = KernelSchedulerEvacuation()
    let local = try XCTUnwrap(lanes.withdrawEvacuatedScheduler(
      on: 0, evacuation: emptyEvacuation, clock: clock, hardware: &hardware0))
    XCTAssertTrue(local.mutation)
    XCTAssertEqual(local.comparator, .idle(cancelled: true, uncertain: false))
    XCTAssertNil(hardware0.programmed)
    XCTAssertNil(lanes.schedulerBinding(on: 0))
    let remote = try XCTUnwrap(lanes.withdrawEvacuatedSchedulerFromRemote(
      on: 1, evacuation: emptyEvacuation, clock: clock, counter: 0))
    XCTAssertTrue(remote.mutation)
    XCTAssertEqual(remote.need?.action, DeepRemoteComparatorAction.none)
    XCTAssertEqual(remote.need?.requiresKick, false)
    XCTAssertEqual(hardware1.programmed, 200)
    XCTAssertNil(lanes.schedulerBinding(on: 1))

    let restored0 = try XCTUnwrap(lanes.restoreScheduler(on: 0))
    let restored1 = try XCTUnwrap(lanes.restoreScheduler(on: 1))
    let lane1 = try XCTUnwrap(lanes.lane(on: 1))
    XCTAssertNil(lane1.pointee.programmedComparator)
    XCTAssertEqual(restored0.execution.cpu, 0)
    XCTAssertEqual(restored1.execution.cpu, 1)
    XCTAssertEqual(lanes.schedulerBinding(on: 0), restored0.execution)
    XCTAssertEqual(lanes.schedulerBinding(on: 1), restored1.execution)
    XCTAssertEqual(lanes.sleepTimerBinding(on: 0), restored0.sleepTimer)
    XCTAssertEqual(lanes.sleepTimerBinding(on: 1), restored1.sleepTimer)
    let lane0 = try XCTUnwrap(lanes.lane(on: 0))
    XCTAssertEqual(
      programKernelSchedulerWake(
        lane: &lane0.pointee, binding: restored0.execution,
        schedulerWake: .atMonotonic(300), clock: clock, hardware: &hardware0),
      .programmed(300))
    XCTAssertEqual(lane0.pointee.programmedComparator, 300)
    XCTAssertEqual(lanes.restoreScheduler(on: 0), restored0)
    XCTAssertNil(lane0.pointee.programmedComparator)
    XCTAssertNil(lanes.restoreScheduler(on: 2))
  }

  /// Timer-retention evidence is copied beside the governor's rows rather
  /// than rediscovered after the scheduler has chosen a state.
  func testHostedTablesPreserveIdleTimerStoppingEvidence() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 1_000)))
    let deep = try XCTUnwrap(HostedIdleState(
      entryLatency: 100, wakeLatency: 500, minResidency: 2_000,
      localTimerStops: true, losesContext: false))
    XCTAssertTrue(machine.installIdleStates([.architectural, deep], cpus: 0..<1))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let latency = IdleLatencyPolicy(
      background: .max, utility: .max, normal: .max, initiated: .max,
      interactive: .max, deadline: .max)
    let tables = try XCTUnwrap(HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost, idlePower: [[10, 1]], idleLatencyPolicy: latency))

    XCTAssertEqual(tables.idleStateStopsLocalTimer(on: 0, state: 0), false)
    XCTAssertEqual(tables.idleStateStopsLocalTimer(on: 0, state: 1), true)
    XCTAssertNil(tables.idleStateStopsLocalTimer(on: 0, state: 2))
    XCTAssertNil(tables.idleStateStopsLocalTimer(on: 1, state: 0))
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

    // The descriptions are not decorative: they compose the scheduler over
    // the hosted machine boundary whose meters and clocks are pinned here.
    let cpus = try XCTUnwrap(HostedKernelPlatformOwner.fixture.tables.kernelSchedulerCPUs(
      features: [.max, .max], efficiency: [false, false]))
    let bytes = try XCTUnwrap(KernelScheduler<HostedTestPlatform>.storageBytes(
      cpus: 2, threadsPerCPU: 8, timerSlots: 8))
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    defer { memory.deallocate() }
    let composed = cpus.withUnsafeBufferPointer { cpus in
      KernelScheduler<HostedTestPlatform>.compose(
        in: memory, cpus: cpus,
        clocks: UnsafePointer(HostedKernelPlatformOwner.fixture.clockStorage),
        threadsPerCPU: 8, timerSlots: 8,
        now: HostedKernelPlatformOwner.fixture.machine.counter(),
        machine: { cpu in HostedTestPlatform.machine(on: cpu) })
    }
    XCTAssertNotNil(composed)
  }

  /// The composed machine charges the scheduler's accounting subject to the
  /// owner-owned ThreadCpu and ProcessCpu objects at the exact execution
  /// boundary. The executing thread and charged subject differ under
  /// synchronous-IPC donation; only the subject's clock advances.
  func testHostedMachineBoundaryChargesExactCPUAccounts() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    var boundary = HostedTestPlatform.machine(on: 0)
    // The owner fixture is shared by independent platform-boundary tests:
    // process time is cumulative machine state, while this test's exact
    // evidence is the delta caused by its one open-close accounting slice.
    let processBefore = try XCTUnwrap(fixture.processClock.pointee.processNanoseconds(
      sample: { _ in machine.counter() }))

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      boundary.beginCPUAccounting(executing: 7, charging: 3)
      XCTAssertTrue(machine.advanceCounter(by: 42))
      boundary.endCPUAccounting(executing: 7, charging: 3)
    })

    XCTAssertFalse(boundary.machine.accountingFailed)
    XCTAssertEqual(machine.cpuTicks(ofThread: 3), 42)
    XCTAssertNil(machine.cpuTicks(ofThread: 7))
    XCTAssertEqual(
      fixture.processClock.pointee.threadNanoseconds(
        fixture.threadClocks[3], sample: { _ in machine.counter() }), 42)
    XCTAssertEqual(
      fixture.processClock.pointee.threadNanoseconds(
        fixture.threadClocks[7], sample: { _ in machine.counter() }), 0)
    let processAfter = try XCTUnwrap(fixture.processClock.pointee.processNanoseconds(
      sample: { _ in machine.counter() }))
    XCTAssertEqual(processAfter - processBefore, 42)
    XCTAssertEqual(fixture.machine.frameFaultCount, 0)
  }

  /// The composed machine gives the WorkInterval owner the same exact
  /// execution slice as the CPU clock: one counter pair, the executing worker
  /// rather than the donated charging subject, and the CPU's topology
  /// capacity rather than a cluster-frequency unit.
  func testHostedMachineBoundaryComposesExactWorkIntervalAccounting() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    var boundary = HostedTestPlatform.machine(on: 1)
    _ = fixture.workIntervalSlices.take()

    var opened = UInt64(0)
    var closed = UInt64(0)
    try XCTUnwrap(machine.run(cpu: 1) {
      opened = machine.counter()
      boundary.beginCPUAccounting(executing: 7, charging: 3)
      XCTAssertTrue(machine.advanceCounter(by: 42))
      closed = machine.counter()
      boundary.endCPUAccounting(executing: 7, charging: 3)
      XCTAssertEqual(closed, opened + 42)
    })

    XCTAssertFalse(boundary.machine.accountingFailed)
    XCTAssertEqual(fixture.workIntervalSlices.take(), [
      HostedWorkIntervalSlice(
        thread: 7, fromCounter: opened, toCounter: closed,
        cpu: 1, capacity: fixture.tables.capacityModels[1].capacityPpb)
    ])
  }

  /// Section 12.11 switch cost ends after the incoming thread's accounting
  /// run is open, not merely after its frame is restored. The fixture's
  /// accounting open advances the machine counter as measurable accounting
  /// work; a correctly nested hosted machine charges that work to the switch
  /// measurement rather than dropping it from the target evidence.
  func testHostedTargetMeasurementIncludesIncomingCPUAccountingOpen() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    var boundary = HostedTestPlatform.machine(on: 0)
    let meter = try XCTUnwrap(HostedTestPlatform.targetMeter(on: 0))
    let beforeCount = meter.switchBetweenProcesses.count
    let beforeSum = meter.switchBetweenProcesses.sum

    try XCTUnwrap(machine.run(cpu: 0) {
      fixture.setAccountingBeginAdvance(75)
      defer { fixture.setAccountingBeginAdvance(0) }
      boundary.schedulerEvent(.contextSwitch(
        cpu: 0, from: 1, fromRunnable: true, to: 2, charging: 2,
        at: machine.counter()))
      boundary.beginCPUAccounting(executing: 2, charging: 2)
      boundary.endCPUAccounting(executing: 2, charging: 2)
    })

    XCTAssertFalse(boundary.machine.accountingFailed)
    XCTAssertEqual(meter.switchBetweenProcesses.count, beforeCount + 1)
    XCTAssertEqual(meter.switchBetweenProcesses.sum, beforeSum + 75)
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

  /// The standard boot-owner compositions answer the platform hooks with the
  /// exact pinned objects the fixture owns. CPU range refusal is centralized
  /// in the compositions rather than copied into the owner.
  func testBootOwnerCompositionsAnswerStandardSchedulerHooks() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    XCTAssertEqual(
      kernelOwnerDeepTimerLane(for: HostedKernelPlatformOwner.self, on: 0),
      fixture.timerLanes.lane(on: 0))
    XCTAssertNil(
      kernelOwnerDeepTimerLane(for: HostedKernelPlatformOwner.self, on: fixture.machine.cpuCount))
    XCTAssertEqual(
      kernelOwnerDeepTimerSchedulerSource(for: HostedKernelPlatformOwner.self, on: 0),
      fixture.timerLanes.schedulerSource(on: 0))
    XCTAssertNotNil(kernelOwnerEnergyRunBook(for: HostedKernelPlatformOwner.self, on: 0))
    XCTAssertNil(
      kernelOwnerEnergyRunBook(for: HostedKernelPlatformOwner.self, on: fixture.machine.cpuCount))
    XCTAssertNotNil(kernelOwnerEnergyModels(for: HostedKernelPlatformOwner.self))
    XCTAssertNotNil(kernelOwnerTargetMeter(for: HostedKernelPlatformOwner.self, on: 0))
    XCTAssertNil(
      kernelOwnerTargetMeter(for: HostedKernelPlatformOwner.self, on: fixture.machine.cpuCount))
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
        on: 0, schedulerWake: KernelSchedulerWakeSources(
          execution: .atMonotonic(schedulerDeadline), sleepTimers: .none), at: armedTime)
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
      withdrawn = HostedTestPlatform.programWake(on: 0, schedulerWake: KernelSchedulerWakeSources(execution: .none, sleepTimers: .none), at: armedTime)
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

  /// A frequency hook reaches the owner actuator, while exact accepted-write
  /// evidence remains pending until the owning CPU's serialized pass drains
  /// it. Draining reports every certified control point once, in write order.
  func testHostedPlatformRequestsMachineFrequency() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let askedAt = machine.counter()
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      let effectiveAt = try XCTUnwrap(
        kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 0, hz: 1_200, now: askedAt))
      XCTAssertEqual(effectiveAt, askedAt + 40)
      XCTAssertEqual(machine.frequency(ofCPU: 0), 600)
      XCTAssertEqual(
        HostedKernelPlatformOwner.energyFrequencyHz(on: 0), 1_200,
        "energy evidence is the accepted control point rather than delivered ramp state")

      var first: [UInt64] = []
      kernelPlatformApplyPendingFrequency(for: HostedTestPlatform.self, on: 0) { first.append($0) }
      XCTAssertEqual(first, [1_200])

      XCTAssertTrue(machine.advanceCounter(by: 40))
      XCTAssertEqual(machine.frequency(ofCPU: 0), 1_200)
      XCTAssertNotNil(kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 0, hz: 600, now: machine.counter()))
      XCTAssertNotNil(kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 0, hz: 1_200, now: machine.counter()))
      var catchUp: [UInt64] = []
      kernelPlatformApplyPendingFrequency(for: HostedTestPlatform.self, on: 0) { catchUp.append($0) }
      XCTAssertEqual(catchUp, [600, 1_200])
      XCTAssertTrue(machine.advanceCounter(by: 40))
    })
    XCTAssertNil(kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 2, hz: 1_200, now: askedAt))
  }

  /// Preemption work is only requested on the exception stack and runs after
  /// the outermost exit, on the interrupted thread's own stack.
  func testHostedPlatformThreadWorkLeavesTheExceptionStack() throws {
    try XCTSkipUnless(HostedMachine.exceptionStacksSupported)
    let machine = HostedKernelPlatformOwner.fixture.machine
    let requested = HostedFlag()
    let ran = HostedFlag()
    machine.setInterruptHandler { interrupt in
      guard interrupt.source == .reschedule else { return }
      XCTAssertTrue(machine.isOnExceptionStack)
      HostedTestPlatform.requestThreadWork()
      requested.set()
    }
    machine.setThreadWorkHandler { frame in
      XCTAssertNil(frame)
      XCTAssertFalse(machine.isOnExceptionStack)
      XCTAssertTrue(machine.takeThreadWork())
      ran.set()
    }
    defer {
      machine.setInterruptHandler(nil)
      machine.setThreadWorkHandler(nil)
    }

    var threadWorkRuns: UInt64 = 0
    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertTrue(machine.sendReschedule(to: 0))
      machine.restoreInterrupts(0)
      threadWorkRuns = machine.threadWorkRunCount
    })

    XCTAssertTrue(requested.isSet)
    XCTAssertTrue(ran.isSet)
    XCTAssertEqual(threadWorkRuns, 1)
  }

  /// Hosted frequency evidence becomes one exact heterogeneous machine
  /// model: capacities are machine-wide, frequency energy is per unit of
  /// machine-reference work, and processor descriptions carry the machine's
  /// cluster and core topology through unchanged.
  func testHostedTablesComposeHeterogeneousMachineExactly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3, counter: .manual(start: 0)))
    let small = try [
      XCTUnwrap(HostedOperatingPoint(hz: 600, capacity: 300, powerMicrowatts: 30_000)),
      XCTUnwrap(HostedOperatingPoint(hz: 1_000, capacity: 500, powerMicrowatts: 60_000)),
    ]
    let big = try [
      XCTUnwrap(HostedOperatingPoint(hz: 1_000, capacity: 1_000, powerMicrowatts: 200_000)),
      XCTUnwrap(HostedOperatingPoint(hz: 2_000, capacity: 2_000, powerMicrowatts: 600_000)),
    ]
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(cpus: 0..<2, points: small, transitionLatency: 0),
      HostedClusterDescription(cpus: 2..<3, points: big, transitionLatency: 0),
    ]))
    XCTAssertTrue(machine.installCores([0, 0, 1]))
    XCTAssertTrue(machine.installIdleStates([.architectural], cpus: 0..<3))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let latency = IdleLatencyPolicy(
      background: .max, utility: .max, normal: .max, initiated: .max,
      interactive: .max, deadline: .max)
    let tables = try XCTUnwrap(HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost, idlePower: [[1], [1], [1]],
      idleLatencyPolicy: latency))

    XCTAssertEqual(tables.capacityModels[0].capacityPpb, 250_000_000)
    XCTAssertEqual(tables.capacityModels[1].capacityPpb, 250_000_000)
    XCTAssertEqual(tables.capacityModels[2].capacityPpb, 1_000_000_000)
    XCTAssertEqual(tables.staticEnergyModels[0].efficientCapacityPpb, 150_000_000)
    XCTAssertEqual(tables.staticEnergyModels[0].energyMicrowattsPerReferenceCPU, 200_000)
    XCTAssertEqual(tables.staticEnergyModels[2].efficientCapacityPpb, 500_000_000)
    XCTAssertEqual(tables.staticEnergyModels[2].energyMicrowattsPerReferenceCPU, 400_000)

    let smallDomain = try XCTUnwrap(tables.frequencyDomain(cluster: 0))
    XCTAssertEqual(smallDomain.points[0].capacity, 600_000_000)
    XCTAssertEqual(smallDomain.points[0].energy, 200_000)
    XCTAssertEqual(smallDomain.points[1].capacity, 1_000_000_000)
    XCTAssertEqual(smallDomain.points[1].energy, 240_000)
    let bigDomain = try XCTUnwrap(tables.frequencyDomain(cluster: 1))
    XCTAssertEqual(bigDomain.points[0].capacity, 500_000_000)
    XCTAssertEqual(bigDomain.points[0].energy, 400_000)
    XCTAssertEqual(bigDomain.points[1].capacity, 1_000_000_000)
    XCTAssertEqual(bigDomain.points[1].energy, 600_000)

    let cpus = try XCTUnwrap(tables.kernelSchedulerCPUs(
      features: [3, 3, 7], efficiency: [true, true, false]))
    XCTAssertEqual(cpus[0].cluster, 0)
    XCTAssertEqual(cpus[0].capacity, 250_000_000)
    XCTAssertEqual(cpus[0].energy, 200_000)
    XCTAssertTrue(cpus[0].efficiency)
    XCTAssertEqual(cpus[0].core, 0)
    XCTAssertEqual(cpus[1].core, 0)
    XCTAssertEqual(cpus[2].cluster, 1)
    XCTAssertEqual(cpus[2].capacity, 1_000_000_000)
    XCTAssertEqual(cpus[2].energy, 400_000)
    XCTAssertFalse(cpus[2].efficiency)
    XCTAssertEqual(cpus[2].core, 1)
    XCTAssertEqual(cpus[0].energyPlacementClass, cpus[1].energyPlacementClass)
    XCTAssertNotEqual(cpus[0].energyPlacementClass, 0)
    XCTAssertNotEqual(cpus[0].energyPlacementClass, cpus[2].energyPlacementClass)

    let exactSmall = try XCTUnwrap(tables.wakeEvaluationTable?.wakeEvaluation(
      cpu: 0, demandPpb: 100_000_000, thermalCeilingHz: .max))
    XCTAssertEqual(exactSmall, SchedulerWakeEnergyEvaluation(
      meetsDemand: true, machineCapacityPpb: 150_000_000, energyCost: 200_000))
    let exactBig = try XCTUnwrap(tables.wakeEvaluationTable?.wakeEvaluation(
      cpu: 2, demandPpb: 400_000_000, thermalCeilingHz: .max))
    XCTAssertEqual(exactBig, SchedulerWakeEnergyEvaluation(
      meetsDemand: true, machineCapacityPpb: 500_000_000, energyCost: 400_000))
    XCTAssertNil(tables.kernelSchedulerCPUs(features: [3], efficiency: [true, true, false]))
  }

  /// A hosted machine that exposes no frequency clusters is still a valid
  /// scheduling machine: its virtual CPUs are homogeneous machine-reference
  /// CPUs, boot gets exact topology descriptions, and the frequency governor
  /// simply has no domain to actuate. Only a partially described frequency
  /// machine is contradictory firmware evidence.
  func testHostedTablesComposeMachineWithoutFrequencyClusters() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    XCTAssertTrue(machine.installIdleStates([.architectural], cpus: 0..<2))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let tables = try XCTUnwrap(HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost, idlePower: [[1], [1]],
      idleLatencyPolicy: IdleLatencyPolicy(
        background: .max, utility: .max, normal: .max, initiated: .max,
        interactive: .max, deadline: .max)))

    XCTAssertEqual(tables.capacityModels.map(\.capacityPpb), [1_000_000_000, 1_000_000_000])
    XCTAssertEqual(tables.capacityModels.map(\.nominalCapacityPpb), [1_000_000_000, 1_000_000_000])
    XCTAssertEqual(tables.staticEnergyModels.map(\.energyMicrowattsPerReferenceCPU), [0, 0])
    XCTAssertNil(tables.frequencyDomain(cluster: 0))
    XCTAssertEqual(tables.topologyCapacity(ofCPU: 0), 1_000_000_000)
    XCTAssertEqual(tables.topologyCapacity(ofCPU: 1), 1_000_000_000)

    let cpus = try XCTUnwrap(tables.kernelSchedulerCPUs(
      features: [3, 3], efficiency: [false, false]))
    XCTAssertEqual(cpus.map(\.cluster), [0, 0])
    XCTAssertEqual(cpus.map(\.capacity), [1_000_000_000, 1_000_000_000])
    XCTAssertEqual(cpus.map(\.energy), [0, 0])
    XCTAssertEqual(cpus.map(\.core), [0, 1])
  }

  /// Equal-capacity operating points remain separate frequency choices: the
  /// governor can pick the one with the lower exact energy cost instead of
  /// the table conversion rejecting or collapsing hosted firmware evidence.
  func testHostedFrequencyModelKeepsEqualCapacityEnergyChoices() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let points = try [
      XCTUnwrap(HostedOperatingPoint(hz: 600, capacity: 300, powerMicrowatts: 30_000)),
      XCTUnwrap(HostedOperatingPoint(hz: 800, capacity: 300, powerMicrowatts: 20_000)),
      XCTUnwrap(HostedOperatingPoint(hz: 1_000, capacity: 600, powerMicrowatts: 90_000)),
    ]
    XCTAssertTrue(machine.installClusters([
      HostedClusterDescription(cpus: 0..<1, points: points, transitionLatency: 0)
    ]))
    XCTAssertTrue(machine.installIdleStates([.architectural], cpus: 0..<1))
    let boost = try XCTUnwrap(FrequencyBoostPolicy(
      background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0))
    let tables = try XCTUnwrap(HostedKernelSchedulerTables(
      machine: machine, frequencyBoost: boost, idlePower: [[1]],
      idleLatencyPolicy: IdleLatencyPolicy(
        background: .max, utility: .max, normal: .max, initiated: .max,
        interactive: .max, deadline: .max)))

    let domain = try XCTUnwrap(tables.frequencyDomain(cluster: 0))
    XCTAssertEqual(domain.points[0].capacity, 500_000_000)
    XCTAssertEqual(domain.points[1].capacity, 500_000_000)
    XCTAssertEqual(domain.points[0].energy, 60_000)
    XCTAssertEqual(domain.points[1].energy, 40_000)
    XCTAssertEqual(
      selectFrequency(domain.points, demandPpb: 500_000_000, thermalCeilingHz: .max), 1)
  }

  /// Boot composition is one validated operation: the composition pins the
  /// scheduler storage itself, derives exactly the hosted machine's processor
  /// descriptions, and refuses shape mismatches before boot can build a half
  /// machine. The composed scheduler is operational on a real hosted CPU
  /// rather than merely non-nil.
  func testHostedBootCompositionOwnsStorageAndValidatesMachineShape() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
    let fixture = HostedKernelPlatformOwner.fixture
    let clocks = UnsafePointer(fixture.clockStorage)

    XCTAssertNil(Composition(
      threadsPerCPU: 0, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))
    XCTAssertNil(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 0, features: [.max, .max],
      efficiency: [false, false], clocks: clocks))
    XCTAssertNil(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max],
      efficiency: [false, false], clocks: clocks))
    XCTAssertNil(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, features: [.max, .max],
      efficiency: [false], clocks: clocks))
    XCTAssertNil(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 0,
      features: [.max, .max], efficiency: [false, false], clocks: clocks))

    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false], clocks: clocks))
    XCTAssertEqual(composition.scheduler.cpuCount, 2)
    XCTAssertNotNil(composition.scheduler.processorCounts(0))
    XCTAssertNotNil(composition.scheduler.processorCounts(1))
    XCTAssertNil(composition.scheduler.processorCounts(2))

    let resident = try XCTUnwrap(fixture.machine.run(cpu: 0) {
      XCTAssertTrue(composition.scheduler.create(thread: 7, qos: SchedClass.interactive))
      XCTAssertTrue(composition.scheduler.create(thread: 6, qos: SchedClass.utility))
      return try XCTUnwrap(composition.scheduler.resident(of: 7))
    })
    XCTAssertEqual(resident, 0)

    // The composition carries the bounded scan storage hotplug needs. With a
    // one-thread pass budget, two residents require exactly two passes, after
    // which their scheduler records name the surviving CPU.
    let evacuated = try XCTUnwrap(fixture.machine.run(cpu: 1) {
      let first = try XCTUnwrap(composition.evacuateOffline(0))
      var drive = KernelSchedulerEvacuationProgress(cpu: 0)
      XCTAssertEqual(drive.absorbPass(first), .scanRequired)
      XCTAssertNil(composition.evacuateOfflineBounded(0, maximumPasses: 0))
      XCTAssertFalse(composition.evacuateOfflineBounded(1, maximumPasses: 1, into: &drive))
      XCTAssertTrue(composition.evacuateOfflineBounded(0, maximumPasses: 1, into: &drive))
      let firstResident = try XCTUnwrap(composition.scheduler.resident(of: 6))
      let secondResident = try XCTUnwrap(composition.scheduler.resident(of: 7))
      return (first, drive, firstResident, secondResident)
    })
    XCTAssertEqual(evacuated.0.migratedThreads, 1)
    XCTAssertEqual(evacuated.0.remainingThreads, 1)
    XCTAssertNil(evacuated.0.firstFailure)
    XCTAssertEqual(evacuated.1.passes, 2)
    XCTAssertEqual(evacuated.1.continuation, .complete)
    XCTAssertTrue(evacuated.1.processorEmpty)
    XCTAssertEqual(evacuated.1.evacuation.migratedThreads, 2)
    XCTAssertEqual(evacuated.1.evacuation.remainingThreads, 0)
    XCTAssertEqual(evacuated.1.evacuation.remainingTimers, 0)
    XCTAssertFalse(evacuated.1.evacuation.scanIncomplete)
    XCTAssertNil(evacuated.1.evacuation.firstFailure)
    XCTAssertEqual(evacuated.2, 1)
    XCTAssertEqual(evacuated.3, 1)

    let deep = try XCTUnwrap(fixture.machine.run(cpu: 1) {
      let occupied = try XCTUnwrap(
        composition.withdrawEvacuatedOfflineDeepDeadline(0, evacuation: evacuated.0))
      let withdrawn = try XCTUnwrap(
        composition.withdrawEvacuatedOfflineDeepDeadline(0, evacuation: evacuated.1.evacuation))
      let restored = try XCTUnwrap(composition.restoreOfflineDeepDeadline(0))
      return (occupied, withdrawn, restored)
    })
    XCTAssertFalse(deep.0.mutation)
    guard case .remote(let remote) = deep.1 else {
      return XCTFail("withdrawing CPU0 from CPU1 is the remote form")
    }
    XCTAssertTrue(remote.mutation)
    XCTAssertEqual(remote.need?.action, DeepRemoteComparatorAction.none)
    XCTAssertEqual(deep.2.execution.cpu, 0)
    XCTAssertEqual(fixture.timerLanes.schedulerBinding(on: 0), deep.2.execution)
    XCTAssertEqual(fixture.timerLanes.sleepTimerBinding(on: 0), deep.2.sleepTimer)
  }

  /// Boot composition also pins the deep-timer remote-call queues. A post
  /// made while the owner is offline is not cancellation or corruption: once
  /// that CPU is running, the retry observes the same pinned call, sends the
  /// drain it still needs, and retires it only after the owner itself has
  /// disarmed the architectural comparator and the lane's comparator belief.
  func testHostedBootCompositionQuiescesDeepComparatorThroughRemoteCall() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false],
      clocks: UnsafePointer(fixture.clockStorage)))

    XCTAssertFalse(composition.quiesceDeepTimerComparator(on: -1))
    XCTAssertFalse(composition.quiesceDeepTimerComparator(on: machine.cpuCount))
    XCTAssertEqual(composition.deepTimerQuiescenceOutcome(on: -1), .unavailable)
    XCTAssertEqual(composition.deepTimerQuiescenceOutcome(on: machine.cpuCount), .unavailable)
    let restorationGates = try XCTUnwrap(machine.run(cpu: 1) {
      (
        composition.restoreOfflineDeepDeadlineAndPlacement(-1),
        composition.restoreOfflineDeepDeadlineAndPlacement(machine.cpuCount),
        composition.restoreOfflineDeepDeadlineAndPlacement(0)
      )
    })
    XCTAssertEqual(restorationGates.0, .invalidCPU)
    XCTAssertEqual(restorationGates.1, .invalidCPU)
    // While placement is already open the ordered return operation is not a
    // registration refresh: it must not replace the live generation or close
    // and reopen the processor behind a caller that missed hotplug evidence.
    XCTAssertEqual(restorationGates.2, .processorOnline)
    XCTAssertNotNil(fixture.timerLanes.schedulerBinding(on: 0))
    var incomplete = KernelSchedulerEvacuation()
    incomplete.scanIncomplete = true
    guard
      case .evacuationIncomplete = composition.quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
        0, evacuation: incomplete)
    else { return XCTFail("incomplete evacuation must stop before owner quiescence") }
    let unscannedProgress = KernelSchedulerEvacuationProgress(cpu: 0)
    guard
      case .evacuationIncomplete = composition.quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
        0, progress: unscannedProgress)
    else { return XCTFail("an untouched evacuation drive is not empty-processor evidence") }
    var foreignProgress = KernelSchedulerEvacuationProgress(cpu: 1)
    foreignProgress.absorbPass(KernelSchedulerEvacuation())
    XCTAssertTrue(foreignProgress.processorEmpty)
    guard
      case .evacuationIncomplete = composition.quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
        0, progress: foreignProgress)
    else { return XCTFail("empty evidence for another processor must stop withdrawal") }
    // CPU0 is offline here. The machine's refusal is exact transport
    // evidence, while the pinned operation remains queued for the later
    // owner-local drain rather than being silently rearmed or forgotten.
    // This fixture's counter is manual, so its hotplug timekeeper is part of
    // the machine model: advance it only for this bounded refusal wait, then
    // stop before the deterministic timer assertions below.
    do {
      let stopTimekeeper = HostedFlag()
      let timekeeper = DispatchGroup()
      timekeeper.enter()
      DispatchQueue.global().async {
        while !stopTimekeeper.isSet {
          _ = machine.advanceCounter(by: 1_000_000)
          Thread.sleep(forTimeInterval: 0.001)
        }
        timekeeper.leave()
      }
      defer {
        stopTimekeeper.set()
        XCTAssertEqual(timekeeper.wait(timeout: .now() + .seconds(2)), .success)
      }
      XCTAssertEqual(composition.deepTimerQuiescenceOutcome(on: 0), .transportRefused)
      guard
        case .quiescenceRefused = composition.quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
          0, evacuation: KernelSchedulerEvacuation())
      else { return XCTFail("an offline owner must stop before center withdrawal") }
    }

    let ready = HostedFlag()
    let done = HostedFlag()
    let target = try XCTUnwrap(machine.start(cpu: 0) {
      machine.restoreInterrupts(0)
      let counter = machine.counter()
      guard let time = fixture.clockStorage.pointee.read(counter: counter) else {
        XCTFail("the fixture clock must read the machine counter")
        ready.set()
        return
      }
      let wake = KernelSchedulerWakeSources(
        execution: .atMonotonic(time.monotonic + 100_000_000), sleepTimers: .none)
      let programmed = HostedTestPlatform.programWake(on: 0, schedulerWake: wake, at: time)
      guard case .programmed = programmed else {
        XCTFail("the target scheduler wake must reach its deep lane")
        ready.set()
        return
      }
      ready.set()
      while !done.isSet { machine.waitForInterrupt() }
    })
    defer {
      done.set()
      _ = machine.sendReschedule(to: 0)
      target.join()
    }

    var waits = 0
    while !ready.isSet, waits < 10_000 {
      Thread.sleep(forTimeInterval: 0.0001)
      waits += 1
    }
    XCTAssertTrue(ready.isSet)
    let lane = try XCTUnwrap(fixture.timerLanes.lane(on: 0))
    XCTAssertNotNil(lane.pointee.programmedComparator)

    XCTAssertTrue(composition.quiesceDeepTimerComparator(on: 0))
    XCTAssertNil(lane.pointee.programmedComparator)
    // Retirement makes the same pinned call reusable; quiescence is an
    // idempotent owner-local operation, not a one-shot generation token.
    XCTAssertTrue(composition.quiesceDeepTimerComparator(on: 0))
    XCTAssertNil(lane.pointee.programmedComparator)

    // Rearm the lane on its owner before the composed sequence. The
    // withdrawal evidence below can then be `.none` only because the
    // sequence's own first stage really retired this second comparator;
    // a withdrawal that skipped owner quiescence would carry a kick or
    // reprogramming need instead.
    let reprogrammed = HostedFlag()
    XCTAssertEqual(
      machine.remoteCall(on: [0], wait: true) { target in
        guard target == 0 else { return }
        let counter = machine.counter()
        guard let time = fixture.clockStorage.pointee.read(counter: counter) else { return }
        guard
          case .programmed = HostedTestPlatform.programWake(
            on: 0,
            schedulerWake: KernelSchedulerWakeSources(
              execution: .atMonotonic(time.monotonic + 100_000_000), sleepTimers: .none),
            at: time)
        else { return }
        reprogrammed.set()
      }, 1)
    XCTAssertTrue(reprogrammed.isSet)
    XCTAssertNotNil(lane.pointee.programmedComparator)

    // The composition-level hotplug sequence carries that positive remote
    // retirement into the center withdrawal. Running the controller on CPU1
    // makes this the foreign form: CPU0's comparator has already been proven
    // owner-quiesced, so the remote evidence must not ask for another kick.
    // The progress form also proves the empty report belongs to CPU0.
    var completedProgress = KernelSchedulerEvacuationProgress(cpu: 0)
    completedProgress.absorbPass(KernelSchedulerEvacuation())
    let combined = try XCTUnwrap(machine.run(cpu: 1) {
      composition.quiesceAndWithdrawEvacuatedOfflineDeepDeadline(
        0, progress: completedProgress)
    })
    guard case .withdrawn(let withdrawal) = combined else {
      return XCTFail("positive quiescence must permit the center withdrawal")
    }
    guard case .remote(let remote) = withdrawal else {
      return XCTFail("withdrawing CPU0 from CPU1 is the remote form")
    }
    XCTAssertTrue(remote.mutation)
    XCTAssertEqual(remote.need?.action, DeepRemoteComparatorAction.none)
    XCTAssertNil(fixture.timerLanes.schedulerBinding(on: 0))

    // Ordered restoration is host-composed rather than a pair of independent
    // calls: evacuation closes placement, the replacement center generation is
    // registered underneath that closed gate, and only success reopens the
    // processor. The registration and placement answers are then one exact
    // hotplug result rather than evidence assembled from separate orderings.
    let returnEvacuation = try XCTUnwrap(machine.run(cpu: 1) {
      try XCTUnwrap(composition.evacuateOffline(0))
    })
    XCTAssertTrue(kernelSchedulerEvacuationEmptiedProcessor(returnEvacuation))
    XCTAssertFalse(try XCTUnwrap(machine.run(cpu: 1) {
      try XCTUnwrap(composition.scheduler.processorEnvironment(0)).online
    }))
    let restoration = try XCTUnwrap(machine.run(cpu: 1) {
      composition.restoreOfflineDeepDeadlineAndPlacement(0)
    })
    guard case .restored(let restored) = restoration else {
      return XCTFail("closed placement with no lane fault must restore the returning CPU")
    }
    XCTAssertEqual(fixture.timerLanes.schedulerBinding(on: 0), restored.execution)
    XCTAssertEqual(fixture.timerLanes.sleepTimerBinding(on: 0), restored.sleepTimer)
    XCTAssertTrue(try XCTUnwrap(machine.run(cpu: 1) {
      try XCTUnwrap(composition.scheduler.processorEnvironment(0)).online
    }))
    XCTAssertEqual(
      try XCTUnwrap(machine.run(cpu: 1) {
        composition.restoreOfflineDeepDeadlineAndPlacement(0)
      }), .processorOnline)
  }

  /// The hosted machine's frequency topology is fixed when the scheduler is
  /// composed, so boot composition is the driver-arrival event. No external
  /// `reviewFrequency` is needed: once a real processor has work, the first
  /// timer-carried cluster pass runs and its hardware write is exact hosted
  /// frequency evidence.
  func testHostedBootCompositionStartsFrequencyGovernanceWithoutReview() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
    let fixture = HostedKernelPlatformOwner.fixture
    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false], clocks: clocks))

    _ = try XCTUnwrap(fixture.machine.run(cpu: 0) {
      XCTAssertTrue(composition.scheduler.create(thread: 2, qos: SchedClass.normal))
      XCTAssertTrue(composition.scheduler.wake(2))
      XCTAssertTrue(fixture.machine.advanceCounter(
        by: composition.scheduler.policy.clusterPeriodNS + 1))
      composition.scheduler.timerInterrupt()
      composition.scheduler.interruptThreadWork()
      // Once dispatch evidence exists this host control flow is acting as the
      // selected thread. Park it before returning so its exact CPU-time run
      // closes; the shared machine fixture must not carry that open lane into
      // unrelated accounting-boundary tests.
      defer { XCTAssertTrue(composition.scheduler.park()) }
      let counts = try XCTUnwrap(composition.scheduler.clusterCounts(of: 0))
      XCTAssertGreaterThan(counts.frequencyPasses, 0)
      XCTAssertGreaterThan(counts.frequency.acceptedRequests, 0)
    })
  }

  /// The hosted bridge does not merely convert numbers: it is the power
  /// evaluation boundary into the kernel scheduler. A nominally cool but
  /// incomplete evaluation must reach that scheduler as Critical, with the
  /// critical ladder's runtime caps, rather than as the stale band the value
  /// happens to carry.
  func testIncompleteEvaluationReachesTheKernelBridgeAsCritical() throws {
    typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
    let fixture = HostedKernelPlatformOwner.fixture
    let clocks = UnsafePointer(fixture.clockStorage)
    let composition = try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false], clocks: clocks))
    let limits = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 1_200, fairHz: 900, seriousHz: 600, criticalHz: 300,
      windowNs: 1_000, utilityBackgroundNs: 250, userInitiatedNs: 500))
    let evaluation = ThermalZoneEvaluation(
      band: .nominal, zoneCount: 1, skinZoneCount: 0, staleCount: 1, complete: false)

    let step = try XCTUnwrap(fixture.machine.run(cpu: 0) {
      try XCTUnwrap(composition.scheduler.applyHostedThermalPressure(
        cluster: 0, evaluation: evaluation, limits: limits))
    })
    XCTAssertEqual(step.reaction.measuredLevel, .critical)
    XCTAssertEqual(step.reaction.level, .critical)
    XCTAssertEqual(step.reaction.throttlePolicy?.backgroundCapPpb, 250_000_000)
    XCTAssertEqual(step.reaction.throttlePolicy?.utilityCapPpb, 250_000_000)
    XCTAssertEqual(step.reaction.throttlePolicy?.initiatedCapPpb, 500_000_000)
  }

  /// The composed hosted machine installs the scheduler-native process-energy
  /// run book inside the same execution boundary as CPU-time accounting. A
  /// thread bound to a generationed process account is charged across a
  /// settle and an exact accepted-frequency boundary, and the book unbinds
  /// exactly when the execution run closes.
  func testHostedMachineBoundaryComposesProcessEnergyAccounting() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    XCTAssertNotNil(fixture.energyAccount(slot: 1))
    var boundary = HostedTestPlatform.machine(on: 0)

    // Other platform tests legitimately exercise frequency transitions on
    // this shared machine. Return the cluster to its slow point before the
    // measured interval so the two rates below are the behavior under test.
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 0, hz: 600, now: machine.counter()))
      kernelPlatformApplyPendingFrequency(for: HostedTestPlatform.self, on: 0) { _ in }
    })
    XCTAssertTrue(machine.advanceCounter(by: 40))
    XCTAssertEqual(machine.frequency(ofCPU: 0), 600)
    var settledRuntime = UInt64(0)

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      boundary.beginCPUAccounting(executing: 5, charging: 5)
      XCTAssertEqual(fixture.energyRunBook.boundAccountSlot(cpu: 0), 1)
      XCTAssertTrue(machine.advanceCounter(by: 10_000_000))

      guard let effectiveAt = kernelPlatformRequestFrequency(
        for: HostedTestPlatform.self, cluster: 0, hz: 1_200, now: machine.counter())
      else {
        XCTFail("the fixed fast operating point is accepted")
        return
      }
      kernelPlatformApplyPendingFrequency(for: HostedTestPlatform.self, on: 0) { hz in
        boundary.frequencyWriteAccepted(cpu: 0, hz: hz)
      }
      XCTAssertTrue(machine.advanceCounter(by: 40))
      XCTAssertGreaterThanOrEqual(machine.counter(), effectiveAt)
      XCTAssertEqual(fixture.energyRunBook.boundAccountSlot(cpu: 0), 1)

      XCTAssertTrue(machine.advanceCounter(by: 4_000_000))
      boundary.settleEnergy()
      XCTAssertEqual(fixture.energyRunBook.boundAccountSlot(cpu: 0), 1)
      let settledSample = try XCTUnwrap(fixture.sampleEnergy(slot: 1, at: machine.counter()))
      XCTAssertFalse(settledSample.unavailable)
      settledRuntime = settledSample.usage.runtimeNs

      XCTAssertTrue(machine.advanceCounter(by: 6_000_000))
      boundary.endCPUAccounting(executing: 5, charging: 5)
      XCTAssertNil(fixture.energyRunBook.boundAccountSlot(cpu: 0))
    })

    XCTAssertFalse(boundary.machine.accountingFailed)
    XCTAssertFalse(boundary.machine.machine.energyAccountingFailed)
    XCTAssertEqual(settledRuntime, 14_000_040)
    let sample = try XCTUnwrap(fixture.sampleEnergy(slot: 1, at: machine.counter()))
    XCTAssertFalse(sample.unavailable)
    XCTAssertEqual(sample.usage.runtimeNs, 20_000_040)
    XCTAssertEqual(sample.usage.unmodelledNs, 0)
    XCTAssertEqual(sample.usage.cpuMicrojoules, 9)
    // The accepted write crossed exactly ten whole milliseconds after
    // dispatch: the extra forty nanoseconds at 600 microwatts are the only
    // sub-microjoule remainder, rather than silently staying at the
    // pre-transition point through the delivery wait.
    XCTAssertEqual(sample.usage.cpuFemtojoules, 24_000)

    _ = try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertNotNil(kernelPlatformRequestFrequency(for: HostedTestPlatform.self, cluster: 0, hz: 600, now: machine.counter()))
      kernelPlatformApplyPendingFrequency(for: HostedTestPlatform.self, on: 0) { _ in }
    })
    XCTAssertTrue(machine.advanceCounter(by: 40))
  }
}

// The machine-wide thermal composition (sections 12.7 rule 1 and 26.4 rule
// 1): zone reports become one serialized evaluation-and-reaction transition
// across every governed cluster of the composed hosted kernel, unchanged
// evaluations cost no frequency pass, refused sensor evidence evaluates
// nothing, and lost input fails closed rather than looking cool.
final class HostedThermalCompositionTests: XCTestCase {
  private typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
  private let owner: UInt64 = 41

  private func limits() throws -> ClusterThermalLimits {
    try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 1_200, fairHz: 900, seriousHz: 600, criticalHz: 300,
      windowNs: 10_000_000, utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))
  }

  private func thermal() throws -> HostedKernelThermalComposition {
    try XCTUnwrap(HostedKernelThermalComposition.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [try limits()]))
  }

  private func scheduler() throws -> Composition {
    let fixture = HostedKernelPlatformOwner.fixture
    return try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false],
      clocks: UnsafePointer(fixture.clockStorage)))
  }

  private func registerZone(
    _ thermal: HostedKernelThermalComposition, _ composition: Composition
  ) throws -> UInt64 {
    let machine = HostedKernelPlatformOwner.fixture.machine
    return try XCTUnwrap(machine.run(cpu: 0) {
      let id = thermal.registerZone(
        scheduler: composition.scheduler, owner: owner, origin: .firmwareTable,
        role: .platform, fair: 70_000, serious: 85_000, critical: 95_000,
        staleAfter: 50_000_000)
      XCTAssertNotEqual(id, 0)
      return id
    })
  }

  /// A heating report takes the machine to the band the zone certifies, a
  /// repeated report in the same band costs nothing, recovery restores the
  /// loosest rung, and losing the input fails closed to Critical rather
  /// than keeping a cool machine's enforcement.
  func testZoneReportsDriveTheComposedMachinesReaction() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try thermal()
    let zone = try registerZone(thermal, composition)

    // Cool: the first evaluation is enforced because nothing was enforced
    // before; the measured pressure is Nominal and no runtime cap exists.
    let cool = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertTrue(cool.applied)
    XCTAssertEqual(cool.evaluation.band, .nominal)
    XCTAssertEqual(cool.clusters.count, 1)
    XCTAssertEqual(cool.clusters.first?.cluster, 0)
    XCTAssertEqual(cool.clusters.first?.step?.reaction.measuredLevel, .nominal)
    XCTAssertNil(cool.clusters.first?.step?.reaction.throttlePolicy?.backgroundCapPpb)

    // The same band again: the evaluation already enforced is the selected
    // one, so no cluster runs a frequency pass.
    let unchanged = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 62_000, now: machine.counter())
    } ?? nil)
    XCTAssertFalse(unchanged.applied)
    XCTAssertTrue(unchanged.clusters.isEmpty)

    // Into the serious band: the measured pressure is serious and the
    // enforcement carries at least the serious rung's runtime caps; exact
    // escalation beyond the measured rung is the frequency hardware's
    // evidence, which the kernel reaction already covers.
    machine.advanceCounter(by: 1_000)
    let hot = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 88_000, now: machine.counter())
    } ?? nil)
    XCTAssertTrue(hot.applied)
    XCTAssertEqual(hot.evaluation.band, .serious)
    let measured = try XCTUnwrap(hot.clusters.first?.step?.reaction.measuredLevel)
    XCTAssertEqual(measured, .serious)
    XCTAssertEqual(
      hot.clusters.first?.step?.reaction.throttlePolicy?.utilityCapPpb, 100_000_000)

    // Cooling recovers through the same serialization.
    machine.advanceCounter(by: 1_000)
    let recovered = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 50_000, now: machine.counter())
    } ?? nil)
    XCTAssertTrue(recovered.applied)
    XCTAssertEqual(recovered.evaluation.band, .nominal)
    XCTAssertEqual(recovered.clusters.first?.step?.reaction.measuredLevel, .nominal)

    // The input is lost: incomplete evidence is Critical, never the cool
    // band the stale value carried.
    machine.advanceCounter(by: 1_000)
    let lost = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.invalidateSample(
        scheduler: composition.scheduler, owner: owner, id: zone, now: machine.counter())
    } ?? nil)
    XCTAssertTrue(lost.applied)
    XCTAssertFalse(lost.evaluation.complete)
    XCTAssertEqual(lost.clusters.first?.step?.reaction.measuredLevel, .critical)
    XCTAssertEqual(
      lost.clusters.first?.step?.reaction.throttlePolicy?.initiatedCapPpb, 500_000_000)
  }

  /// Evidence the registry refuses — a foreign owner, a dead zone handle,
  /// boot time moving backwards — changes nothing and evaluates nothing.
  func testRefusedSensorEvidenceEvaluatesNothing() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try thermal()
    let zone = try registerZone(thermal, composition)

    XCTAssertNil(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner + 1, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertNil(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone + 100,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    let accepted = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter() + 1_000)
    } ?? nil)
    XCTAssertTrue(accepted.applied)
    // A reordered older report is refused: fresh input cannot be made stale.
    XCTAssertNil(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 90_000, now: machine.counter())
    } ?? nil)
    XCTAssertNil(machine.run(cpu: 0) {
      thermal.invalidateSample(
        scheduler: composition.scheduler, owner: owner + 1, id: zone, now: machine.counter())
    } ?? nil)
  }

  /// The power service's refresh re-enforces an unchanged evaluation only
  /// when forced; staleness alone moves the evaluation when the freshness
  /// window passes without any event.
  func testRefreshPointsAndStaleness() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try thermal()
    let zone = try registerZone(thermal, composition)

    let accepted = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertTrue(accepted.applied)

    let plain = machine.run(cpu: 0) {
      thermal.reevaluate(scheduler: composition.scheduler, now: machine.counter())
    }
    XCTAssertFalse(plain?.applied ?? true)
    let forced = machine.run(cpu: 0) {
      thermal.reevaluate(scheduler: composition.scheduler, now: machine.counter(), force: true)
    }
    XCTAssertEqual(forced?.applied, true)
    XCTAssertEqual(forced?.clusters.count, 1)

    // Let the freshness window pass with no report: the sample is stale,
    // the evaluation incomplete, and enforcement fails closed.
    machine.advanceCounter(by: 60_000_000)
    let stale = machine.run(cpu: 0) {
      thermal.reevaluate(scheduler: composition.scheduler, now: machine.counter())
    }
    XCTAssertEqual(stale?.applied, true)
    XCTAssertEqual(stale?.evaluation.complete, false)
    XCTAssertEqual(stale?.clusters.first?.step?.reaction.measuredLevel, .critical)
  }

  /// Owner teardown removes exactly that authority's zones, and a machine
  /// left with no zones evaluates as incomplete input rather than as an
  /// unconstrained cool machine.
  func testDropOwnerFailsClosed() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try thermal()
    let zone = try registerZone(thermal, composition)
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(thermal.zoneCount, 1)

    machine.advanceCounter(by: 1_000)
    let dropped = machine.run(cpu: 0) {
      thermal.dropOwner(scheduler: composition.scheduler, owner: owner, now: machine.counter())
    }
    XCTAssertEqual(thermal.zoneCount, 0)
    XCTAssertEqual(dropped?.applied, true)
    XCTAssertEqual(dropped?.evaluation.complete, false)
    XCTAssertEqual(dropped?.clusters.first?.step?.reaction.measuredLevel, .critical)
  }

  /// Malformed boot geometry is a pin refusal, never a partially enforced
  /// machine: empty geometry, a full-tableless registry, a non-power-of-two
  /// owner table, and certified limits whose allowances do not form the
  /// ordered reaction ladder.
  func testPinRefusesMalformedGeometry() throws {
    XCTAssertNil(HostedKernelThermalComposition.pin(
      zoneCapacity: 0, ownerBucketCount: 4, handheld: false, clusterLimits: [try limits()]))
    XCTAssertNil(HostedKernelThermalComposition.pin(
      zoneCapacity: 4, ownerBucketCount: 3, handheld: false, clusterLimits: [try limits()]))
    XCTAssertNil(HostedKernelThermalComposition.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false, clusterLimits: []))
    let disordered = try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 1_200, fairHz: 900, seriousHz: 600, criticalHz: 300,
      windowNs: 10_000_000, utilityBackgroundNs: 6_000_000, userInitiatedNs: 5_000_000))
    XCTAssertNil(HostedKernelThermalComposition.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false, clusterLimits: [disordered]))
    // A cluster with no certified geometry is valid boot evidence: it is
    // simply not pressure-governed.
    let partial = try XCTUnwrap(HostedKernelThermalComposition.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [nil, try limits()]))
    XCTAssertEqual(partial.governedClusters, [1])
  }
}

// The two-phase thermal propagation composition: one zone evaluation programs
// the certified frequency ceiling of every governed cluster before the
// scheduler receives class caps and placement evidence. The tests use the
// platform fixture's real coordinated performance-request actuator rather
// than a frequency-model stub, so acceptance, rounding, refusal and exact
// boundary drainage are machine evidence.
final class HostedThermalPropagationTests: XCTestCase {
  private typealias Composition = HostedKernelSchedulerComposition<HostedKernelPlatformOwner>
  private let owner: UInt64 = 91

  private func limits() throws -> ClusterThermalLimits {
    try XCTUnwrap(ClusterThermalLimits(
      nominalHz: 1_200, fairHz: 900, seriousHz: 600, criticalHz: 300,
      windowNs: 10_000_000, utilityBackgroundNs: 1_000_000, userInitiatedNs: 5_000_000))
  }

  private func propagation() throws -> HostedKernelThermalPropagation {
    let fixture = HostedKernelPlatformOwner.fixture
    return try XCTUnwrap(HostedKernelThermalPropagation.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [try limits()], frequencyActuator: fixture.frequencyActuator,
      now: fixture.machine.counter()))
  }

  private func scheduler() throws -> Composition {
    let fixture = HostedKernelPlatformOwner.fixture
    return try XCTUnwrap(Composition(
      threadsPerCPU: 8, timerSlotsPerCPU: 8, evacuationThreadsPerPass: 1,
      features: [.max, .max], efficiency: [false, false],
      clocks: UnsafePointer(fixture.clockStorage)))
  }

  private func frequencyCeiling(
    _ thermal: HostedKernelThermalPropagation, _ composition: Composition, cluster: UInt32
  ) -> UInt64? {
    let machine = HostedKernelPlatformOwner.fixture.machine
    return machine.run(cpu: 0) {
      thermal.frequencyCeilingHz(scheduler: composition.scheduler, cluster: cluster)
    } ?? nil
  }

  private func registerZone(
    _ thermal: HostedKernelThermalPropagation, _ composition: Composition
  ) throws -> UInt64 {
    let machine = HostedKernelPlatformOwner.fixture.machine
    return try XCTUnwrap(machine.run(cpu: 0) {
      let id = thermal.registerZone(
        scheduler: composition.scheduler, owner: owner, origin: .firmwareTable,
        role: .platform, fair: 70_000, serious: 85_000, critical: 95_000,
        staleAfter: 50_000_000)
      XCTAssertNotEqual(id, 0)
      return id
    })
  }

  /// A complete Nominal report programs the certified 1,200 control point,
  /// is positive frequency evidence in the shared-write cluster, publishes
  /// placement headroom only through the propagated decision, and drains the
  /// calling CPU's exact write boundary before the scheduler serialization
  /// releases it.
  func testNominalPropagationEnforcesFrequencyThenHeadroomAndDrainsBoundary() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)

    let application = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(application.evaluation.band, .nominal)
    XCTAssertTrue(application.evaluation.complete)
    XCTAssertEqual(application.round.targets, 1)
    XCTAssertEqual(application.round.programmed, 1)
    XCTAssertEqual(application.round.frequencyEnforced, 1)
    XCTAssertEqual(application.round.escalated, 0)
    XCTAssertEqual(application.round.actuatorRefusals, 0)
    XCTAssertEqual(application.round.headroom, 1)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 1), 20)

    let target = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.propagationTarget(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertEqual(target.latest?.measuredBand, .nominal)
    XCTAssertEqual(target.latest?.enforcedBand, .nominal)
    XCTAssertEqual(target.latest?.ceilingHz, 1_200)
    XCTAssertEqual(target.latest?.frequencyEnforced, true)
    XCTAssertEqual(target.latest?.thermalHeadroom, true)
    XCTAssertNil(target.latest?.throttle.backgroundCapPpb)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 1_200)

    XCTAssertEqual(machine.run(cpu: 0) {
      composition.scheduler.processorEnvironment(0)?.thermalHeadroom
    } ?? nil, true)
    XCTAssertEqual(machine.run(cpu: 1) {
      composition.scheduler.processorEnvironment(1)?.thermalHeadroom
    } ?? nil, true)

    var leftUndrained: [UInt64] = []
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      fixture.frequencyActuator.applyPendingFrequency(on: 0) { leftUndrained.append($0) }
    })
    XCTAssertEqual(leftUndrained, [], "the propagation drain consumed the exact write boundary")
  }

  /// A continuous Fair ceiling that falls between certified points is always
  /// rounded down. The committed application keeps the continuous 900 MHz
  /// ceiling for audit while the actuator and enforcement evidence use the
  /// certified 600 MHz point; it is never rounded up to 1,200.
  func testFairCeilingRoundsDownToTheCertifiedControlPoint() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)

    let application = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 75_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(application.evaluation.band, .fair)
    XCTAssertEqual(application.round.frequencyEnforced, 1)
    XCTAssertEqual(application.round.escalated, 0)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)

    let target = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.propagationTarget(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertEqual(target.latest?.measuredBand, .fair)
    XCTAssertEqual(target.latest?.enforcedBand, .fair)
    XCTAssertEqual(target.latest?.ceilingHz, 900)
    XCTAssertEqual(target.latest?.frequencyEnforced, true)
    XCTAssertEqual(target.latest?.thermalHeadroom, false)
    XCTAssertNil(target.latest?.throttle.utilityCapPpb)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 900)
  }

  /// Critical input whose continuous ceiling has no certified control point
  /// writes nothing and admits no frequency. The measured and enforced bands
  /// are both Critical, so there is no further escalation, but the class half
  /// still installs the Critical scheduler caps and placement has no
  /// headroom.
  func testUnsatisfiableCriticalCeilingFailsClosedWithoutInventingAFrequency() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)
    let controlBefore = machine.performanceRequest(ofCPU: 0)

    let application = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.invalidateSample(
        scheduler: composition.scheduler, owner: owner, id: zone, now: machine.counter())
    } ?? nil)
    XCTAssertFalse(application.evaluation.complete)
    XCTAssertEqual(application.round.programmed, 1)
    XCTAssertEqual(application.round.actuatorRefusals, 1)
    XCTAssertEqual(application.round.frequencyEnforced, 0)
    XCTAssertEqual(application.round.escalated, 0)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), controlBefore)

    let target = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.propagationTarget(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertEqual(target.latest?.measuredBand, .critical)
    XCTAssertEqual(target.latest?.enforcedBand, .critical)
    XCTAssertEqual(target.latest?.ceilingHz, 0)
    XCTAssertEqual(target.latest?.actuatorAccepted, false)
    XCTAssertEqual(target.latest?.frequencyEnforced, false)
    XCTAssertEqual(target.latest?.thermalHeadroom, false)
    XCTAssertEqual(target.latest?.throttle.initiatedCapPpb, 500_000_000)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 0)
    XCTAssertEqual(machine.run(cpu: 0) {
      composition.scheduler.processorEnvironment(0)?.thermalHeadroom
    } ?? nil, false)
  }

  /// A refused Fair frequency write is not merely a failed optimization:
  /// the propagation escalates the scheduler half to Serious because the
  /// frequency-first protection could not be kept. Once hardware accepts
  /// again, the next evaluation is positive evidence and the same serialized
  /// mechanism removes both the escalation and its class caps. Nominal is
  /// deliberately not used here: it has no lower frequency step, so its
  /// enforcement failure cannot be repaired by class escalation.
  func testRefusedFrequencyEvidenceEscalatesAndRecoveryRestoresFair() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)
    // Tests in this suite share the fixture's machine-lifetime actuator, as
    // kernel compositions do. Prime this test's governor and hardware at the
    // Nominal point so the refused Fair write below is always a real write
    // rather than depending on the frequency an earlier test left behind.
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertTrue(machine.setPerformanceRequestsRefused(true, cpu: 0))
    defer { XCTAssertTrue(machine.setPerformanceRequestsRefused(false, cpu: 0)) }
    let controlBefore = machine.performanceRequest(ofCPU: 0)

    let refused = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 70_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(refused.evaluation.band, .fair)
    XCTAssertEqual(refused.round.actuatorRefusals, 1)
    XCTAssertEqual(refused.round.escalated, 1)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), controlBefore)
    let refusedTarget = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.propagationTarget(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertEqual(refusedTarget.latest?.measuredBand, .fair)
    XCTAssertEqual(refusedTarget.latest?.enforcedBand, .serious)
    XCTAssertEqual(refusedTarget.latest?.frequencyEnforced, false)
    XCTAssertEqual(refusedTarget.latest?.throttle.utilityCapPpb, 100_000_000)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 0)

    XCTAssertTrue(machine.setPerformanceRequestsRefused(false, cpu: 0))
    machine.advanceCounter(by: 1_000)
    let recovered = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.reevaluate(scheduler: composition.scheduler, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(recovered.round.sequence, refused.round.sequence + 1)
    XCTAssertEqual(recovered.round.frequencyEnforced, 1)
    XCTAssertEqual(recovered.round.escalated, 0)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    let recoveredTarget = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.propagationTarget(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertEqual(recoveredTarget.latest?.measuredBand, .fair)
    XCTAssertEqual(recoveredTarget.latest?.enforcedBand, .fair)
    XCTAssertEqual(recoveredTarget.latest?.frequencyEnforced, true)
    XCTAssertEqual(recoveredTarget.latest?.thermalHeadroom, false)
    XCTAssertNil(recoveredTarget.latest?.throttle.utilityCapPpb)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 900)

    let refresh = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.refreshFrequencyEvidence(scheduler: composition.scheduler, cluster: 0)
    } ?? nil)
    XCTAssertFalse(refresh.changed)
    XCTAssertEqual(refresh.decision.thermalHeadroom, false)
  }

  /// Refused sensor authority evidence and malformed boot geometry change
  /// nothing: the composition does not evaluate a foreign owner's report,
  /// and malformed fixed geometry is a pin refusal rather than a partially
  /// registered machine.
  func testPropagationRefusesMalformedInputAndGeometry() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)

    XCTAssertNil(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner + 1, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertNil(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone + 100,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)

    XCTAssertNil(HostedKernelThermalPropagation.pin(
      zoneCapacity: 0, ownerBucketCount: 4, handheld: false,
      clusterLimits: [try limits()], frequencyActuator: fixture.frequencyActuator,
      now: machine.counter()))
    XCTAssertNil(HostedKernelThermalPropagation.pin(
      zoneCapacity: 4, ownerBucketCount: 3, handheld: false,
      clusterLimits: [try limits()], frequencyActuator: fixture.frequencyActuator,
      now: machine.counter()))
    XCTAssertNil(HostedKernelThermalPropagation.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [], frequencyActuator: fixture.frequencyActuator,
      now: machine.counter()))
    XCTAssertNil(HostedKernelThermalPropagation.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [nil, try limits()], frequencyActuator: fixture.frequencyActuator,
      now: machine.counter()),
      "an entry beyond the actuator's compact-cluster table is an orphan")
    let ungoverned = try XCTUnwrap(HostedKernelThermalPropagation.pin(
      zoneCapacity: 4, ownerBucketCount: 4, handheld: false,
      clusterLimits: [nil], frequencyActuator: fixture.frequencyActuator,
      now: machine.counter()))
    XCTAssertEqual(ungoverned.governedClusters, [])
    XCTAssertNil(frequencyCeiling(ungoverned, composition, cluster: 0))
  }

  /// Policy and firmware ceilings use the same shared frequency composition
  /// as thermal propagation. A service ceiling is rounded down before it is
  /// stored, firmware keeps its continuous constraint while the actuator
  /// rounds down, unsatisfiable or lost firmware evidence fails closed, and
  /// clearing both inputs programs the thermal maximum again.
  func testPolicyAndFirmwareCeilingsUseSharedCertifiedRounding() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let zone = try registerZone(thermal, composition)

    // Establish the Nominal thermal band first; before an evaluation the
    // governor correctly starts fail-closed Critical.
    _ = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.recordTemperature(
        scheduler: composition.scheduler, owner: owner, id: zone,
        millidegrees: 60_000, now: machine.counter())
    } ?? nil)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)

    let policy = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.powerFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, hertz: 1_000, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(policy, .applied)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 600,
      "the service ceiling was rounded down before the governor stored it")

    let clearedPolicy = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.powerFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, hertz: 0, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(clearedPolicy, .applied)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 1_200)

    let firmware = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.firmwareFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, hertz: 900, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(firmware, .applied)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 900,
      "firmware keeps the continuous ceiling even though the write is certified at 600")

    let unsatisfiable = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.firmwareFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, hertz: 300, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(unsatisfiable, .unsatisfiable)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10, "nothing uncertified was written")
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 0)

    let clearedFirmware = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.firmwareFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, hertz: 0, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setFirmwareCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(clearedFirmware, .applied)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 1_200)

    let lost = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.invalidateFirmwareFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 0, now: machine.counter()
      ) { governor, programMaximum in
        governor.invalidateFirmwareCeiling(programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(lost, .unsatisfiable)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 20, "lost input writes no replacement")
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 0)

    let unknown = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.powerFrequencyCeiling(
        scheduler: composition.scheduler, cluster: 1, hertz: 1_000, now: machine.counter()
      ) { governor, ceiling, programMaximum in
        governor.setPolicyCeiling(ceiling, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(unknown, .noSuchCluster)
  }
  /// The machine hooks a power thermal space calls have the same exact
  /// frequency boundary as the package's own two-phase driver: frequency is
  /// programmed and drained first, positive evidence is judged from the
  /// committed application, and enforcement then installs only the scheduler
  /// half without selecting another frequency.
  func testPowerThermalMachineHooksProgramJudgeAndEnforceExactly() throws {
    let fixture = HostedKernelPlatformOwner.fixture
    let machine = fixture.machine
    let composition = try scheduler()
    let thermal = try propagation()
    let limits = try limits()
    let evaluation = ThermalZoneEvaluation(
      band: .fair, zoneCount: 1, skinZoneCount: 0, staleCount: 0, complete: true)

    let application = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.powerThermalProgramFrequency(
        scheduler: composition.scheduler, cluster: 0, evaluation: evaluation,
        now: machine.counter()
      ) { governor, programMaximum in
        ThermalClusterPressure.program(
          evaluation: evaluation, governor: &governor, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(application.measuredBand, .fair)
    XCTAssertEqual(application.ceilingHz, 900)
    XCTAssertTrue(application.actuatorAccepted)
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10)

    let kept = try XCTUnwrap(machine.run(cpu: 0) {
      thermal.powerThermalFrequencyKept(
        scheduler: composition.scheduler, cluster: 0, application: application)
    } ?? nil)
    XCTAssertTrue(kept)
    let decision = ThermalClusterPressure.decision(
      for: application, limits: limits, ceilingKept: kept)
    XCTAssertEqual(decision.enforcedBand, .fair)
    XCTAssertTrue(decision.frequencyEnforced)
    XCTAssertFalse(decision.escalated)

    machine.run(cpu: 0) {
      thermal.powerThermalEnforce(
        scheduler: composition.scheduler, cluster: 0, decision: decision)
    }
    XCTAssertEqual(machine.performanceRequest(ofCPU: 0), 10,
      "enforcement did not run a second frequency pass")
    XCTAssertEqual(machine.run(cpu: 0) {
      composition.scheduler.processorEnvironment(0)?.thermalHeadroom
    } ?? nil, false)
    XCTAssertNil(decision.throttle.utilityCapPpb)
    XCTAssertEqual(frequencyCeiling(thermal, composition, cluster: 0), 900)

    XCTAssertNil(machine.run(cpu: 0) {
      thermal.powerThermalProgramFrequency(
        scheduler: composition.scheduler, cluster: 1, evaluation: evaluation,
        now: machine.counter()
      ) { governor, programMaximum in
        ThermalClusterPressure.program(
          evaluation: evaluation, governor: &governor, programMaximum: programMaximum)
      }
    } ?? nil)
    XCTAssertEqual(machine.run(cpu: 0) {
      thermal.powerThermalFrequencyKept(
        scheduler: composition.scheduler, cluster: 1, application: application)
    } ?? nil, false)
  }

}
