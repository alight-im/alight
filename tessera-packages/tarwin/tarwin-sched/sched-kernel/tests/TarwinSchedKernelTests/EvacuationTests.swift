import Foundation
import TarwinSched
@testable import TarwinSchedKernel
import TarwinTime
import XCTest

// Evacuation of a processor being taken offline (sections 12.6 and 12.8,
// TS-175): the threads the run queue can capture move to the surviving
// processors with their exact state, their sleep timers follow them with
// their exact deadlines, and what cannot move is exact evidence.
final class EvacuationTests: XCTestCase {
  private let cpus = 4
  private let residents = 2_048
  private var memory: UnsafeMutableRawBufferPointer?
  private var clocks: UnsafeMutablePointer<SystemClocks>?

  private func filled(
    threads limit: Int? = nil, cpus cpuCount: Int? = nil,
    threadsPerCPU: Int? = nil, timerSlots: Int? = nil, clusterWidth: Int = 0
  ) -> KernelScheduler<FlatPlatform> {
    typealias Scheduler = KernelScheduler<FlatPlatform>
    let population = limit ?? residents
    let processors = cpuCount ?? cpus
    let queueCapacity = threadsPerCPU ?? residents
    let timerCapacity = timerSlots ?? queueCapacity
    let records = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: population + 1)
    records.initialize(repeating: KernelSchedulerThread(), count: population + 1)
    FlatPlatform.state = FlatState(
      pending: [Bool](repeating: false, count: processors), records: records,
      threadLimit: population)
    let clocks = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Scheduler.storageBytes(
        cpus: processors, threadsPerCPU: queueCapacity, timerSlots: timerCapacity)!,
      alignment: 64)
    self.memory = memory
    self.clocks = clocks
    let described = (0..<processors).map { cpu in
      // One compact physical core per logical processor: the topology
      // storage represents at most eight hardware threads of one core, so
      // leaving every processor on the default core 0 is a machine the
      // composition rightly refuses past that width rather than a machine
      // the benchmark measures.
      KernelSchedulerCPU(
        cluster: clusterWidth == 0 ? 0 : UInt32(cpu / clusterWidth), features: .max,
        capacity: 1_000, energy: 1, efficiency: false, core: UInt32(cpu))
    }
    let scheduler = described.withUnsafeBufferPointer { described in
      Scheduler.compose(
        in: memory, cpus: described, clocks: UnsafePointer(clocks),
        threadsPerCPU: queueCapacity, timerSlots: timerCapacity, now: 0,
        machine: { _ in HostMachine() })
    }!
    FlatPlatform.state.scheduler = scheduler
    for thread in 1...UInt64(population) {
      XCTAssertTrue(scheduler.create(thread: thread, qos: SchedClass.normal))
    }
    return scheduler
  }

  override func tearDown() {
    FlatPlatform.state.records?.deallocate()
    FlatPlatform.state = FlatState()
    memory?.deallocate()
    clocks?.deallocate()
    memory = nil
    clocks = nil
  }

  /// Put `thread` to sleep to `deadline` on its resident processor, the way
  /// `sleep` leaves it: the timer armed in the processor's queue, the record
  /// holding the key, the deadline and the processor, the queue sleeping.
  @discardableResult
  private func sendToSleep(
    _ scheduler: borrowing KernelScheduler<FlatPlatform>, thread: UInt64, deadline: UInt64
  ) -> Int {
    let woken = scheduler.wake(thread)
    XCTAssertTrue(woken)
    FlatPlatform.drain()
    guard let cpu = scheduler.resident(of: thread) else {
      XCTFail("the thread is not resident")
      return -1
    }
    FlatPlatform.state.cpu = cpu
    let mask = scheduler.enter()
    let now = scheduler.time(at: FlatPlatform.counterTicks())
    guard
      let key = scheduler.timers(cpu).pointee.arm(
        deadline: deadline, at: now, tolerance: .strict, cookie: thread)
    else {
      XCTFail("the sleep timer did not arm")
      scheduler.leave(mask)
      return cpu
    }
    let monotonic = scheduler.monotonic()
    let blocked = scheduler.withRunQueue(cpu) { $0.blockRunning(now: monotonic) }
    XCTAssertNotNil(blocked ?? nil)
    let record = FlatPlatform.state.records! + Int(thread)
    record.pointee.sleepTimer = key
    record.pointee.sleepDeadline = deadline
    record.pointee.sleepCPU = cpu
    scheduler.settle(cpu)
    scheduler.leave(mask)
    return cpu
  }

  private func scanStorage(_ count: Int) -> UnsafeMutableBufferPointer<UInt64> {
    let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
    storage.initialize(repeating: 0)
    return storage
  }

  /// Drive the bounded passes as a hotplug path does: again until a pass
  /// migrates nothing and scans everything. The totals are the exact
  /// aggregation of every pass; `passes` counts the calls it took.
  private func evacuateFully(
    _ scheduler: borrowing KernelScheduler<FlatPlatform>, _ cpu: Int,
    storage: UnsafeMutableBufferPointer<UInt64>
  ) -> (report: KernelSchedulerEvacuation, passes: Int) {
    var total = KernelSchedulerEvacuation()
    var passes = 0
    while passes < 100_000 {
      guard let pass = scheduler.evacuateOffline(cpu, threads: storage) else {
        XCTFail("evacuation refused a valid processor")
        break
      }
      passes += 1
      total.migratedThreads += pass.migratedThreads
      total.migratedTimers += pass.migratedTimers
      total.remainingThreads = pass.remainingThreads
      total.remainingTimers = pass.remainingTimers
      total.scanIncomplete = pass.scanIncomplete
      if total.firstFailure == nil, pass.firstFailure != nil {
        total.firstFailureThread = pass.firstFailureThread
        total.firstFailure = pass.firstFailure
      }
      if total.firstTimerFailure == 0 { total.firstTimerFailure = pass.firstTimerFailure }
      if pass.migratedThreads == 0, pass.migratedTimers == 0 { break }
    }
    return (total, passes)
  }

  /// Ordered restoration is gated on the exact hotplug shape before the
  /// platform hook is allowed to replace a registration: an absent CPU and an
  /// already-online CPU mutate nothing, while a closed processor whose
  /// platform cannot form positive deep-center identity remains closed. A
  /// direct-comparator platform is exactly such a composition; deep-center
  /// hotplug restoration cannot be inferred from its legacy timer hook.
  func testOrderedRestorationGatesRegistrationAndPlacement() {
    let scheduler = filled(threads: 1)
    XCTAssertEqual(scheduler.restoreOfflineDeepDeadlineAndPlacement(-1), .invalidCPU)
    XCTAssertEqual(
      scheduler.restoreOfflineDeepDeadlineAndPlacement(cpus), .invalidCPU)
    XCTAssertEqual(scheduler.restoreOfflineDeepDeadlineAndPlacement(0), .processorOnline)
    XCTAssertEqual(scheduler.processorEnvironment(0)?.online, true)

    XCTAssertTrue(scheduler.setOnline(0, false))
    XCTAssertEqual(
      scheduler.restoreOfflineDeepDeadlineAndPlacement(0), .deepRegistrationUnavailable)
    XCTAssertEqual(scheduler.processorEnvironment(0)?.online, false)
  }

  /// Sleeping threads leave the offlined processor for the survivors with
  /// their state, and their timers follow them with the exact deadline and
  /// window they were armed with.
  func testEvacuationMigratesSleepingThreadsAndTheirTimersExactly() {
    let scheduler = filled(threads: 64)
    var homes: [Int: [UInt64]] = [:]
    for thread in 1...UInt64(64) {
      let deadline = scheduler.monotonic() + 3_600_000_000_000 + thread
      let cpu = sendToSleep(scheduler, thread: thread, deadline: deadline)
      homes[cpu, default: []].append(thread)
    }
    guard let cpu = homes.max(by: { $0.value.count < $1.value.count })?.key,
      let sleepers = homes[cpu], !sleepers.isEmpty
    else { return XCTFail("no sleeping threads") }
    let timerCount = scheduler.timers(cpu).pointee.count
    XCTAssertEqual(timerCount, sleepers.count)

    FlatPlatform.state.cpu = (cpu + 1) % cpus
    let storage = scanStorage(16)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, cpu, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, sleepers.count)
    XCTAssertEqual(evacuation.migratedTimers, timerCount)
    XCTAssertEqual(evacuation.remainingThreads, 0)
    XCTAssertEqual(evacuation.remainingTimers, 0)
    XCTAssertFalse(evacuation.scanIncomplete)
    XCTAssertNil(evacuation.firstFailure)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, 0)
    for thread in sleepers {
      // The thread is gone from the offlined processor and still asleep,
      // its timer now in the queue of the processor it is resident on.
      let resident = scheduler.resident(of: thread)!
      XCTAssertNotEqual(resident, cpu)
      XCTAssertEqual(
        scheduler.withRunQueue(resident) { $0.residence(of: thread) }, .sleeping)
      let record = FlatPlatform.state.records![Int(thread)]
      XCTAssertEqual(record.sleepCPU, resident)
      XCTAssertNotNil(record.sleepTimer)
    }
    // Every timer of every surviving queue is one of the evacuated
    // sleepers': nothing was duplicated and nothing was dropped.
    var migrated = 0
    for other in 0..<cpus where other != cpu {
      scheduler.timers(other).pointee.forEachActiveCookie { cookie in
        migrated += 1
        XCTAssertTrue(sleepers.contains(cookie))
      }
    }
    XCTAssertEqual(migrated, timerCount)
  }

  /// Cancelling a timer whose queue belongs to another processor tells
  /// exactly that processor to replan its tickless comparator. A second
  /// cancellation of the same key finds no live timer and sends nothing.
  func testRemoteSleepTimerCancellationReschedulesOnlyTheTimerOwner() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 500_000_000)
    let caller = (cpu + 1) % cpus
    FlatPlatform.state.cpu = caller
    guard let key = FlatPlatform.state.records![1].sleepTimer else {
      return XCTFail("the sleeper has no timer")
    }
    for index in FlatPlatform.state.pending.indices { FlatPlatform.state.pending[index] = false }

    let mask = scheduler.enter()
    XCTAssertEqual(
      scheduler.cancelArmedSleepTimer(key, on: cpu, from: caller), .cancelled)
    scheduler.leave(mask)
    XCTAssertEqual(FlatPlatform.state.pending, (0..<cpus).map { $0 == cpu })

    for index in FlatPlatform.state.pending.indices { FlatPlatform.state.pending[index] = false }
    let second = scheduler.enter()
    XCTAssertEqual(scheduler.cancelArmedSleepTimer(key, on: cpu, from: caller), .absent)
    scheduler.leave(second)
    XCTAssertEqual(FlatPlatform.state.pending, [Bool](repeating: false, count: cpus))
  }

  /// Withdrawing positive queue-owner evidence does not cancel by mistake:
  /// the live timer remains exact and no remote owner is asked to repair a
  /// mutation that never happened. Once valid evidence returns, the same
  /// cancellation takes effect and the owner is kicked exactly once.
  func testSleepTimerOwnershipMismatchRefusesCancellationBeforeMutation() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 500_000_000)
    let caller = (cpu + 1) % cpus
    FlatPlatform.state.cpu = caller
    guard let key = FlatPlatform.state.records![1].sleepTimer else {
      return XCTFail("the sleeper has no timer")
    }
    for index in FlatPlatform.state.pending.indices { FlatPlatform.state.pending[index] = false }
    let before = scheduler.timers(cpu).pointee.count
    XCTAssertTrue(
      FlatPlatform.sleepTimerQueueMutationOwned(on: cpu, queue: scheduler.timers(cpu).pointee))
    XCTAssertFalse(
      FlatPlatform.sleepTimerQueueMutationOwned(
        on: (cpu + 1) % cpus, queue: scheduler.timers(cpu).pointee))

    FlatPlatform.state.sleepTimerQueueOwnershipValid = false
    let refusedMask = scheduler.enter()
    XCTAssertEqual(
      scheduler.cancelArmedSleepTimer(key, on: cpu, from: caller), .ownershipRefused)
    scheduler.leave(refusedMask)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, before)
    XCTAssertEqual(FlatPlatform.state.records![1].sleepTimer, key)
    XCTAssertEqual(FlatPlatform.state.pending, [Bool](repeating: false, count: cpus))

    FlatPlatform.state.sleepTimerQueueOwnershipValid = true
    let acceptedMask = scheduler.enter()
    XCTAssertEqual(
      scheduler.cancelArmedSleepTimer(key, on: cpu, from: caller), .cancelled)
    scheduler.leave(acceptedMask)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, before - 1)
    XCTAssertEqual(FlatPlatform.state.pending, (0..<cpus).map { $0 == cpu })
  }


  /// Removal may be the object's last use of the record embedded in the
  /// thread. If owner evidence is absent, removal refuses before the run
  /// queue or ledger changes rather than leaving a live timer that would
  /// dereference that record later; restoring evidence lets the same removal
  /// take the timer back exactly.
  func testRemovalRefusesWhileSleepTimerOwnershipEvidenceIsAbsent() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 500_000_000)
    guard let key = FlatPlatform.state.records![1].sleepTimer else {
      return XCTFail("the sleeper has no timer")
    }
    let before = scheduler.timers(cpu).pointee.count
    XCTAssertEqual(before, 1)

    FlatPlatform.state.sleepTimerQueueOwnershipValid = false
    XCTAssertEqual(scheduler.remove(1), .rejected(.removalRejected))
    XCTAssertEqual(FlatPlatform.state.records![1].sleepTimer, key)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, before)
    XCTAssertEqual(scheduler.resident(of: 1), cpu)

    FlatPlatform.state.sleepTimerQueueOwnershipValid = true
    guard case .removed = scheduler.remove(1) else {
      XCTFail("removal with exact ownership evidence refused")
      return
    }
    XCTAssertNil(FlatPlatform.state.records![1].sleepTimer)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, before - 1)
  }

  /// Expiration draining is queue mutation too. Without positive owner
  /// evidence an interrupt leaves even an expired timer in place; once the
  /// exact owner evidence is present again the same bounded interrupt drains
  /// it and wakes its thread.
  func testExpirationDrainRefusesWithoutExactOwnershipEvidence() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 100)
    let before = scheduler.timers(cpu).pointee.count
    XCTAssertEqual(before, 1)
    FlatPlatform.state.cpu = cpu
    FlatPlatform.state.now += 1_000_000

    FlatPlatform.state.sleepTimerQueueOwnershipValid = false
    scheduler.interruptThreadWork()
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, before)

    FlatPlatform.state.sleepTimerQueueOwnershipValid = true
    scheduler.interruptThreadWork()
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, 0)
  }

  /// Migration mutates both the source and destination timer queues. If
  /// positive owner evidence is absent, evacuation leaves the armed queue
  /// exact instead of exporting memory behind the registration's back; when
  /// evidence is restored, the same bounded hotplug passes transfer the
  /// timer with its deadline and wake mark.
  func testEvacuationRefusesTimerMigrationWithoutExactOwnershipEvidence() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000)
    let timerCount = scheduler.timers(cpu).pointee.count
    XCTAssertGreaterThan(timerCount, 0)
    FlatPlatform.state.cpu = (cpu + 1) % cpus
    let storage = scanStorage(8)
    defer { storage.deallocate() }

    FlatPlatform.state.sleepTimerQueueOwnershipValid = false
    guard let refused = scheduler.evacuateOffline(cpu, threads: storage) else {
      return XCTFail("evacuation refused a valid processor")
    }
    XCTAssertEqual(refused.migratedTimers, 0)
    XCTAssertEqual(refused.remainingTimers, timerCount)
    XCTAssertEqual(refused.firstTimerFailure, 1)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, timerCount)

    FlatPlatform.state.sleepTimerQueueOwnershipValid = true
    let (evacuated, _) = evacuateFully(scheduler, cpu, storage: storage)
    XCTAssertEqual(evacuated.migratedTimers, timerCount)
    XCTAssertEqual(evacuated.remainingTimers, 0)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, 0)
  }

  /// A second evacuation pass over the scan storage of one continues
  /// exactly until nothing is left: storage of one thread migrates a whole
  /// processor's population in repeated passes inside one operation.
  func testEvacuationWithMinimalStorageCompletesInPasses() {
    let scheduler = filled(threads: 24)
    var target = -1
    var count = 0
    for thread in 1...UInt64(24) {
      let cpu = sendToSleep(scheduler, thread: thread, deadline: scheduler.monotonic() + 3_600_000_000_000)
      if target < 0 { target = cpu }
      if cpu == target { count += 1 }
    }
    guard count > 1 else { return XCTFail("the threads did not share a processor") }
    FlatPlatform.state.cpu = (target + 1) % cpus
    let storage = scanStorage(1)
    defer { storage.deallocate() }
    let (evacuation, passes) = evacuateFully(scheduler, target, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, count)
    XCTAssertEqual(evacuation.migratedTimers, count)
    XCTAssertEqual(scheduler.timers(target).pointee.count, 0)
    // Storage of one bounds every pass to a single thread and a single
    // timer (section 12.9): emptying the processor takes many passes where
    // an unbounded operation would take one.
    XCTAssertGreaterThan(passes, count)
  }

  /// The thread its processor is still running cannot be captured: it is
  /// exact evidence in the report, and the processor keeps it.
  func testEvacuationReportsTheRunningThreadAsUnmigrated() {
    let scheduler = filled()
    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    let cpu = scheduler.resident(of: 1)!
    var residentBefore = 0
    for thread in 1...UInt64(residents) where scheduler.resident(of: thread) == cpu {
      residentBefore += 1
    }
    FlatPlatform.state.cpu = (cpu + 1) % cpus
    let storage = scanStorage(8)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, cpu, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, residentBefore - 1)
    XCTAssertEqual(evacuation.remainingThreads, 1)
    XCTAssertEqual(evacuation.firstFailureThread, 1)
    XCTAssertEqual(evacuation.firstFailure, .notMigratable)
    XCTAssertEqual(scheduler.resident(of: 1), cpu)
    XCTAssertEqual(evacuation.migratedTimers, 0)
  }

  /// An immovable resident at the front of narrow scan storage must not
  /// hide migratable residents behind it forever. The hotplug pass is still
  /// bounded to one scanned thread and one migrated timer at a time, but the
  /// queue's rotating scan reaches the sleeper on a later pass while the
  /// running thread remains exact unmigrated evidence.
  func testEvacuationScanPassesAnImmovableResident() {
    let scheduler = filled(threads: 8)
    let cpu = 0
    for other in 1..<cpus { XCTAssertTrue(scheduler.setOnline(other, false)) }
    var sleepers: [UInt64] = []
    for thread in 2...UInt64(8) {
      let home = sendToSleep(
        scheduler, thread: thread, deadline: scheduler.monotonic() + 3_600_000_000_000)
      if home == cpu { sleepers.append(thread) }
    }
    XCTAssertEqual(sleepers.count, 7)
    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    XCTAssertEqual(scheduler.resident(of: 1), cpu)
    XCTAssertTrue(scheduler.setOnline(1, true))

    FlatPlatform.state.cpu = 1
    let storage = scanStorage(1)
    defer { storage.deallocate() }
    var migrated = 0
    var remaining = 0
    var firstRemaining = -1
    for _ in 0..<(2 * sleepers.count + 2) {
      guard let pass = scheduler.evacuateOffline(cpu, threads: storage) else {
        return XCTFail("evacuation refused a valid processor")
      }
      if firstRemaining < 0 { firstRemaining = pass.remainingThreads }
      migrated += pass.migratedThreads
      remaining = pass.remainingThreads
      if migrated == sleepers.count { break }
    }

    XCTAssertEqual(firstRemaining, sleepers.count + 1)
    XCTAssertEqual(migrated, sleepers.count)
    XCTAssertEqual(remaining, 1)
    XCTAssertEqual(scheduler.resident(of: 1), cpu)
    for thread in sleepers {
      XCTAssertNotEqual(scheduler.resident(of: thread), cpu)
    }
  }

  /// A thread that wakes after its migration runs on a surviving processor
  /// and its sleep ends at the deadline the timer was armed with, never
  /// early: migration preserved the instant exactly.
  func testMigratedSleepEndsAtItsOriginalDeadline() {
    let scheduler = filled(threads: 8)
    let deadline = scheduler.monotonic() + 500_000_000
    let cpu = sendToSleep(scheduler, thread: 1, deadline: deadline)
    FlatPlatform.state.cpu = (cpu + 1) % cpus
    let storage = scanStorage(4)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, cpu, storage: storage)
    XCTAssertGreaterThanOrEqual(evacuation.migratedThreads, 1)
    XCTAssertEqual(evacuation.migratedTimers, 1)
    let resident = scheduler.resident(of: 1)!
    XCTAssertNotEqual(resident, cpu)
    // The deadline arrives on the surviving processor's queue: draining
    // there at the deadline wakes the sleeper exactly once, never early.
    let before = scheduler.monotonic()
    XCTAssertLessThan(before, deadline)
    guard let expiration = scheduler.timers(resident).pointee.takeExpiration(
      at: scheduler.time(at: FlatPlatform.counterTicks()))
    else {
      // Not yet due: exact evidence that the deadline survived migration.
      guard let pending = scheduler.timers(resident).pointee.peekEarliestForMigration() else {
        return XCTFail("the migrated timer is gone")
      }
      XCTAssertEqual(pending.deadline, deadline)
      XCTAssertEqual(pending.windowEnd, deadline)
      XCTAssertEqual(pending.cookie, 1)
      return
    }
    XCTFail("the migrated timer is already due before its deadline (\(expiration))")
  }

  /// Evacuation cost is the scan of the one processor's residents plus one
  /// exact migration per thread, however many threads the machine holds:
  /// beside the thread limit's worth of other threads, emptying a populated
  /// processor through the narrowest scan storage repeats its passes.
  func testEvacuationBenchmarkBesideThreadLimit() {
    let scheduler = filled()
    var target = -1
    var count = 0
    for thread in 1...UInt64(residents) {
      let cpu = sendToSleep(scheduler, thread: thread, deadline: scheduler.monotonic() + 3_600_000_000_000)
      if target < 0 { target = cpu }
      if cpu == target { count += 1 }
    }
    FlatPlatform.state.cpu = (target + 1) % cpus
    let storage = scanStorage(1)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, target, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, count)
    XCTAssertEqual(evacuation.migratedTimers, count)
    XCTAssertEqual(evacuation.remainingThreads, 0)
    XCTAssertEqual(scheduler.timers(target).pointee.count, 0)
  }

  /// The worst hotplug shape at the section 32 machine ceiling: every
  /// resident and timer of one processor moves to the one survivor initially
  /// left in placement, the balancers wake behind it while it is still
  /// alone, and the machine is then reopened except the evacuated processor.
  /// The machine has thousands of processors, while the pass itself may
  /// touch only the evacuating queue, the migrated threads and the CPUs the
  /// placement board chooses. The compact pending-interrupt list keeps the
  /// host harness from hiding a regression behind a scan of the machine.
  /// The composition and evacuation evidence is exact; the two benchmark
  /// methods below measure their own operation over the same shape because
  /// XCTest records one set of metrics per method.
  private func evacuatedMachineAtCeiling() -> KernelScheduler<FlatPlatform> {
    let ceiling = SchedulerSMPCoordinator<HostMachine>.maximumCPUs
    let sleepers = 6
    let balancers = 48
    let population = sleepers + balancers
    let scheduler = filled(
      threads: population, cpus: ceiling, threadsPerCPU: 64, timerSlots: 16,
      clusterWidth: 4)
    let target = 0
    let survivor = 1

    // Put every thread on the target by making it the only CPU placement
    // may choose, then arm the sleepers there. The balancers stay suspended.
    for cpu in 1..<ceiling { XCTAssertTrue(scheduler.setOnline(cpu, false)) }
    for thread in 1...UInt64(sleepers) {
      XCTAssertEqual(
        sendToSleep(scheduler, thread: thread, deadline: scheduler.monotonic() + 3_600_000_000_000),
        target)
    }
    XCTAssertTrue(scheduler.setOnline(survivor, true))

    FlatPlatform.state.cpu = survivor
    let storage = scanStorage(2)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, target, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, population)
    XCTAssertEqual(evacuation.migratedTimers, sleepers)
    XCTAssertEqual(evacuation.remainingThreads, 0)
    XCTAssertEqual(evacuation.remainingTimers, 0)
    XCTAssertNil(evacuation.firstFailure)
    for thread in 1...UInt64(population) {
      XCTAssertEqual(scheduler.resident(of: thread), survivor)
    }

    // Wake the suspended balancers while the survivor is still the only
    // online CPU: cluster balancing below starts from the worst hotplug
    // shape, every runnable thread behind one CPU of a maximum-size machine.
    for thread in UInt64(sleepers + 1)...UInt64(population) {
      XCTAssertTrue(scheduler.wake(thread))
      FlatPlatform.drain()
      XCTAssertEqual(scheduler.resident(of: thread), survivor)
    }

    // Reopen the machine except the evacuated processor. The first cluster
    // has the survivor and two more CPUs, so periodic balancing must offer
    // the waiting work without consulting thousands of unrelated processors.
    for cpu in 2..<ceiling { XCTAssertTrue(scheduler.setOnline(cpu, true)) }
    XCTAssertTrue(scheduler.balance(cluster: 0))
    FlatPlatform.drain()
    return scheduler
  }

  func testPostEvacuationBalancingBenchmarkAtMachineCeiling() {
    let scheduler = evacuatedMachineAtCeiling()
    measure {
      for _ in 0..<2 {
        if scheduler.balance(cluster: 0) { FlatPlatform.drain() }
      }
    }
  }

  func testPostEvacuationWakeAndBlockBenchmarkAtMachineCeiling() {
    let scheduler = evacuatedMachineAtCeiling()
    // Wake/block is the hot path after hotplug: with the evacuated CPU
    // closed and the machine reopened, repeating it must remain placement
    // work, not a scan of the machine. Draining takes exactly the interrupts
    // the operations sent, through the compact pending list above. Thread 7
    // is the first balancer the shape above woke behind the survivor.
    let thread = UInt64(7)
    measure {
      for _ in 0..<8 {
        XCTAssertTrue(scheduler.block(thread))
        FlatPlatform.drain()
        XCTAssertTrue(scheduler.wake(thread))
        FlatPlatform.drain()
      }
    }
  }
}
