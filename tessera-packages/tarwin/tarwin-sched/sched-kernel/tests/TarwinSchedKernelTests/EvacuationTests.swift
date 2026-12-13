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
    FlatPlatform.state.cpuClusters = (0..<processors).map {
      clusterWidth == 0 ? 0 : UInt32($0 / clusterWidth)
    }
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

  /// Drive the bounded passes through the kernel's exact continuation rule.
  /// The totals are the aggregation of every pass; `passes` counts the calls
  /// it took before the processor was empty or stable waiting evidence.
  private func evacuateFully(
    _ scheduler: borrowing KernelScheduler<FlatPlatform>, _ cpu: Int,
    storage: UnsafeMutableBufferPointer<UInt64>
  ) -> (report: KernelSchedulerEvacuation, passes: Int) {
    guard let progress = scheduler.evacuateOfflineBounded(
      cpu, threads: storage, maximumPasses: 100_000)
    else {
      XCTFail("evacuation refused a valid processor")
      return (KernelSchedulerEvacuation(), 0)
    }
    XCTAssertFalse(
      progress.continuation == .scanRequired || progress.continuation == .timerDrainRequired,
      "the wide test budget ended while immediate evacuation progress remained")
    return (progress.evacuation, progress.passes)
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

  /// The continuation machine distinguishes work another immediate pass can
  /// reach from state hotplug must wait for. Empty queue counts complete only
  /// with the same complete-scan evidence shape center withdrawal requires;
  /// an incomplete final scan costs one more bounded pass over the empty
  /// queue rather than weakening that contract.
  func testEvacuationContinuationNamesImmediateAndWaitingProgress() {
    var pass = KernelSchedulerEvacuation()
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .complete)

    pass.remainingThreads = 2
    pass.scanIncomplete = true
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .scanRequired)
    pass.scanIncomplete = false
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .waitForResidentState)

    pass.remainingThreads = 0
    pass.remainingTimers = 3
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .waitForTimerState)
    pass.migratedTimers = 1
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .timerDrainRequired)

    pass.remainingTimers = 0
    pass.scanIncomplete = true
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .scanRequired)
    pass.scanIncomplete = false
    XCTAssertEqual(kernelSchedulerEvacuationContinuation(after: pass), .complete)

    var progress = KernelSchedulerEvacuationProgress(cpu: 0)
    XCTAssertEqual(progress.continuation, .scanRequired)
    XCTAssertFalse(progress.processorEmpty)
    var first = KernelSchedulerEvacuation()
    first.migratedThreads = 1
    first.remainingThreads = 4
    first.scanIncomplete = true
    first.firstFailureThread = 9
    first.firstFailure = .notMigratable
    first.firstTimerFailure = 9
    XCTAssertEqual(progress.absorbPass(first), .scanRequired)
    var second = KernelSchedulerEvacuation()
    second.migratedThreads = 3
    second.migratedTimers = 2
    second.remainingThreads = 1
    second.remainingTimers = 1
    // Timer progress remains immediate work even while one resident is
    // stable unmigrated evidence; the pass budget, not a spin, bounds it.
    XCTAssertEqual(progress.absorbPass(second), .timerDrainRequired)
    XCTAssertEqual(progress.passes, 2)
    XCTAssertEqual(progress.evacuation.migratedThreads, 4)
    XCTAssertEqual(progress.evacuation.migratedTimers, 2)
    XCTAssertEqual(progress.evacuation.remainingThreads, 1)
    XCTAssertFalse(progress.evacuation.scanIncomplete)
    XCTAssertEqual(progress.evacuation.firstFailureThread, 9)
    XCTAssertEqual(progress.evacuation.firstFailure, .notMigratable)
    XCTAssertEqual(progress.evacuation.firstTimerFailure, 9)
  }

  /// The bounded driver is itself bounded by the caller, not by the number
  /// of residents left behind. When a narrow scan needs more passes than the
  /// composition budgeted, the returned `.scanRequired` is exact continuation
  /// evidence and a later drive resumes at the rotating cursor.
  func testEvacuationBoundedPassBudgetLeavesExactContinuation() {
    let scheduler = filled(threads: 24)
    var target = -1
    var count = 0
    for thread in 1...UInt64(24) {
      let cpu = sendToSleep(
        scheduler, thread: thread, deadline: scheduler.monotonic() + 3_600_000_000_000)
      if target < 0 { target = cpu }
      if cpu == target { count += 1 }
    }
    guard count > 3 else { return XCTFail("the threads did not share a processor") }
    FlatPlatform.state.cpu = (target + 1) % cpus
    let storage = scanStorage(1)
    defer { storage.deallocate() }

    XCTAssertNil(scheduler.evacuateOfflineBounded(-1, threads: storage, maximumPasses: 2))
    XCTAssertNil(scheduler.evacuateOfflineBounded(cpus, threads: storage, maximumPasses: 2))
    XCTAssertNil(scheduler.evacuateOfflineBounded(target, threads: storage, maximumPasses: 0))

    var drive = KernelSchedulerEvacuationProgress(cpu: target)
    var wrongProcessor = KernelSchedulerEvacuationProgress(cpu: (target + 1) % cpus)
    XCTAssertFalse(scheduler.evacuateOfflineBounded(
      target, threads: storage, maximumPasses: 2, into: &wrongProcessor))
    XCTAssertTrue(scheduler.evacuateOfflineBounded(
      target, threads: storage, maximumPasses: 2, into: &drive))
    XCTAssertEqual(drive.passes, 2)
    XCTAssertEqual(drive.continuation, .scanRequired)
    XCTAssertEqual(drive.evacuation.migratedThreads, 2)
    XCTAssertEqual(drive.evacuation.remainingThreads, count - 2)

    XCTAssertTrue(scheduler.evacuateOfflineBounded(
      target, threads: storage, maximumPasses: 100_000, into: &drive))
    XCTAssertEqual(drive.continuation, .complete)
    XCTAssertTrue(drive.processorEmpty)
    XCTAssertGreaterThan(drive.passes, 2)
    XCTAssertEqual(drive.evacuation.migratedThreads, count)
    XCTAssertEqual(drive.evacuation.migratedTimers, count)
    XCTAssertEqual(drive.evacuation.remainingThreads, 0)
    XCTAssertEqual(drive.evacuation.remainingTimers, 0)
  }

  /// Timer migration refusal is stable waiting evidence, not a reason to
  /// spin passes inside the scheduler. After owner evidence returns, the same
  /// processor-bound drive resumes, keeps its refusal history and transfers
  /// the timer that was left behind.
  func testEvacuationDriveWaitsForTimerStateWithoutSpinning() {
    let scheduler = filled(threads: 8)
    let cpu = sendToSleep(
      scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000)
    FlatPlatform.state.cpu = (cpu + 1) % cpus
    let storage = scanStorage(8)
    defer { storage.deallocate() }

    FlatPlatform.state.sleepTimerQueueOwnershipValid = false
    var drive = KernelSchedulerEvacuationProgress(cpu: cpu)
    XCTAssertTrue(scheduler.evacuateOfflineBounded(
      cpu, threads: storage, maximumPasses: 8, into: &drive))
    XCTAssertEqual(drive.continuation, .waitForTimerState)
    XCTAssertEqual(drive.passes, 1)
    XCTAssertEqual(drive.evacuation.remainingThreads, 0)
    XCTAssertEqual(drive.evacuation.remainingTimers, 1)
    XCTAssertEqual(drive.evacuation.migratedTimers, 0)
    XCTAssertEqual(drive.evacuation.firstTimerFailure, 1)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, 1)

    FlatPlatform.state.sleepTimerQueueOwnershipValid = true
    XCTAssertTrue(scheduler.evacuateOfflineBounded(
      cpu, threads: storage, maximumPasses: 8, into: &drive))
    XCTAssertEqual(drive.continuation, .complete)
    XCTAssertEqual(drive.passes, 2)
    XCTAssertEqual(drive.evacuation.migratedTimers, 1)
    XCTAssertEqual(drive.evacuation.remainingTimers, 0)
    // The first refusal remains diagnostic history even though the resumed
    // drive later moved the timer and proved the processor empty.
    XCTAssertEqual(drive.evacuation.firstTimerFailure, 1)
    XCTAssertTrue(drive.processorEmpty)
    XCTAssertEqual(scheduler.timers(cpu).pointee.count, 0)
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
    guard let driven = scheduler.evacuateOfflineBounded(
      cpu, threads: storage, maximumPasses: 4 * sleepers.count + 4)
    else { return XCTFail("evacuation refused a valid processor") }

    XCTAssertEqual(driven.continuation, .waitForResidentState)
    XCTAssertEqual(driven.evacuation.migratedThreads, sleepers.count)
    XCTAssertEqual(driven.evacuation.migratedTimers, sleepers.count)
    XCTAssertEqual(driven.evacuation.remainingThreads, 1)
    XCTAssertEqual(driven.evacuation.remainingTimers, 0)
    XCTAssertFalse(driven.evacuation.scanIncomplete)
    XCTAssertEqual(driven.evacuation.firstFailureThread, 1)
    XCTAssertEqual(driven.evacuation.firstFailure, .notMigratable)
    XCTAssertEqual(scheduler.resident(of: 1), cpu)
    for thread in sleepers {
      XCTAssertNotEqual(scheduler.resident(of: thread), cpu)
    }
  }

  /// Sections 12.4, 12.7 and 12.8: when evacuation migrates a work-interval
  /// member across a frequency boundary, the destination's frequency input
  /// changes before the sleeping member ever runs there. The migration only
  /// arms the ordinary bounded pass; the destination's interrupt then asks
  /// for the interval's high floor while the member is still asleep.
  func testCrossClusterEvacuationSuppliesWorkIntervalFrequencyDemandBeforeWake() {
    let scheduler = filled(
      threads: 1, cpus: 3, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let low = UInt64(1_000_000_000)
    let high = UInt64(2_000_000_000)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: low, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: high, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertTrue(scheduler.setOnline(1, false))
    XCTAssertTrue(scheduler.setOnline(2, false))
    XCTAssertEqual(
      sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000), 0)
    XCTAssertTrue(scheduler.setOnline(1, true))
    XCTAssertTrue(scheduler.setOnline(2, true))
    FlatPlatform.drain()

    // Driver arrival activates the two domains under test. Then put the
    // fixture in the state a real machine reaches after both initial passes
    // have gone quiet; only the migration below may rearm frequency work.
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 1))
    let mask = scheduler.enter()
    for cpu in 0..<2 {
      let cluster = scheduler.clusterRecord(of: cpu)
      unsafe cluster.pointee.lastPassAt = 0
      unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
      unsafe cluster.pointee.carrier = -1
      unsafe cluster.pointee.frequencyDue = false
    }
    scheduler.leave(mask)
    FlatPlatform.drain()

    FlatPlatform.state.workIntervalMembers = [1]
    FlatPlatform.state.workIntervalDemandPpb = 1_000_000_000
    FlatPlatform.state.now += 20_000_000
    FlatPlatform.state.frequencyRequests = 0
    FlatPlatform.state.frequencyRequestLog.removeAll()

    FlatPlatform.state.cpu = 2
    let storage = scanStorage(1)
    defer { storage.deallocate() }
    let (evacuation, _) = evacuateFully(scheduler, 0, storage: storage)
    XCTAssertEqual(evacuation.migratedThreads, 1)
    XCTAssertEqual(evacuation.migratedTimers, 1)
    XCTAssertEqual(scheduler.resident(of: 1), 1)
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)

    FlatPlatform.drain()
    XCTAssertTrue(
      FlatPlatform.state.frequencyRequestLog.contains { $0.cluster == 1 && $0.hz == high })
  }

  /// The wake migration path supplies the same frequency evidence before the
  /// destination dispatches the member. With the source offline the wake must
  /// cross the frequency boundary; without the migration's own evidence the
  /// quiet destination would dispatch first and discover the input only from
  /// that switch.
  func testCrossClusterWakeSuppliesWorkIntervalFrequencyDemandBeforeDispatch() {
    let scheduler = filled(
      threads: 1, cpus: 3, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertTrue(scheduler.setOnline(1, false))
    XCTAssertTrue(scheduler.setOnline(2, false))
    XCTAssertEqual(
      sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000), 0)
    XCTAssertTrue(scheduler.setOnline(1, true))
    XCTAssertTrue(scheduler.setOnline(2, true))
    FlatPlatform.drain()

    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 1))
    let mask = scheduler.enter()
    for cpu in 0..<2 {
      let cluster = scheduler.clusterRecord(of: cpu)
      unsafe cluster.pointee.lastPassAt = 0
      unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
      unsafe cluster.pointee.carrier = -1
      unsafe cluster.pointee.frequencyDue = false
    }
    scheduler.leave(mask)
    XCTAssertTrue(scheduler.setOnline(0, false))
    FlatPlatform.drain()

    FlatPlatform.state.workIntervalMembers = [1]
    FlatPlatform.state.workIntervalDemandPpb = 1_000_000_000
    FlatPlatform.state.now += 20_000_000
    FlatPlatform.state.frequencyRequestLog.removeAll()

    FlatPlatform.state.cpu = 2
    XCTAssertTrue(scheduler.wake(1))
    XCTAssertEqual(scheduler.resident(of: 1), 1)
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)

    FlatPlatform.drain()
    XCTAssertTrue(
      FlatPlatform.state.frequencyRequestLog.contains { $0.cluster == 1 && $0.hz == 2_000_000_000 })
  }

  /// Sections 12.4 and 12.7: an interval object's own membership, window or
  /// history change is frequency evidence even while its only member sleeps.
  /// The boost hook does not run frequency work synchronously and no dispatch
  /// is needed to discover it: it arms the quiet cluster's bounded pass, and
  /// the next timer-carried pass observes the owner's high demand floor.
  func testWorkIntervalChangeArmsFrequencyDemandPassWithoutADispatch() {
    let scheduler = filled(
      threads: 1, cpus: 1, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let low = UInt64(1_000_000_000)
    let high = UInt64(2_000_000_000)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: low, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: high, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertEqual(
      sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000), 0)
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let mask = scheduler.enter()
    let cluster = scheduler.clusterRecord(of: 0)
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(mask)
    FlatPlatform.drain()

    let memberStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    memberStorage.initialize(repeating: 0)
    defer { memberStorage.deallocate() }
    guard var interval = WorkInterval(owner: 1, referenceCapacity: 1_000, members: memberStorage)
    else { return XCTFail("interval storage refused") }
    XCTAssertTrue(interval.join(1, by: 1))
    let start = UInt64(20_000_000)
    guard let first = interval.begin(by: 1, start: start, deadline: start + 1_000_000)
    else { return XCTFail("first interval begin refused") }
    XCTAssertTrue(interval.charge(1, epoch: first, from: start, to: start + 800_000, capacity: 1_000))
    XCTAssertTrue(interval.complete(by: 1, epoch: first, now: start + 1_000_000))
    guard interval.begin(by: 1, start: start + 1_000_000, deadline: start + 2_000_000) != nil
    else { return XCTFail("current interval begin refused") }

    FlatPlatform.state.now = start + 1_500_000
    FlatPlatform.state.workIntervalMembers = [1]
    FlatPlatform.state.workIntervalDemandPpb = 1_000_000_000
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.cpu = 0
    let now = scheduler.monotonic()
    XCTAssertTrue(scheduler.applyWorkIntervalBoosts(interval, now: now))
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)

    scheduler.timerInterrupt()
    scheduler.interruptThreadWork()
    XCTAssertTrue(
      FlatPlatform.state.frequencyRequestLog.contains { $0.cluster == 0 && $0.hz == high })

    // A member leaving the interval is the same kind of input change in the
    // other direction. With the cluster quiet at the high point and the
    // owner's demand withdrawn, clearing the departing member's boost arms
    // the pass that restores the low point.
    let reset = scheduler.enter()
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(reset)
    FlatPlatform.state.workIntervalMembers = []
    FlatPlatform.state.workIntervalDemandPpb = 0
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.now += 20_000_000
    XCTAssertTrue(scheduler.clearWorkIntervalBoost(1, now: scheduler.monotonic()))
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)

    scheduler.timerInterrupt()
    scheduler.interruptThreadWork()
    XCTAssertTrue(
      FlatPlatform.state.frequencyRequestLog.contains { $0.cluster == 0 && $0.hz == low })
  }

  /// Boost validation is all-or-nothing queue mutation, but it is not the
  /// frequency evidence boundary. When one member is unknown, the interval
  /// object has still changed and every valid member's cluster must owe the
  /// bounded pass even though no processor is told to select again.
  func testFailedWorkIntervalBoostValidationStillArmsFrequencyEvidence() {
    let scheduler = filled(
      threads: 1, cpus: 1, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertEqual(
      sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000), 0)
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let mask = scheduler.enter()
    let cluster = scheduler.clusterRecord(of: 0)
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(mask)
    FlatPlatform.drain()

    let memberStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    memberStorage.initialize(repeating: 0)
    defer { memberStorage.deallocate() }
    guard var interval = WorkInterval(owner: 1, referenceCapacity: 1_000, members: memberStorage)
    else { return XCTFail("interval storage refused") }
    XCTAssertTrue(interval.join(1, by: 1))
    XCTAssertTrue(interval.join(99, by: 1))
    let start = UInt64(20_000_000)
    guard let first = interval.begin(by: 1, start: start, deadline: start + 1_000_000)
    else { return XCTFail("first interval begin refused") }
    XCTAssertTrue(interval.charge(1, epoch: first, from: start, to: start + 800_000, capacity: 1_000))
    XCTAssertTrue(interval.complete(by: 1, epoch: first, now: start + 1_000_000))
    guard interval.begin(by: 1, start: start + 1_000_000, deadline: start + 2_000_000) != nil
    else { return XCTFail("current interval begin refused") }

    FlatPlatform.state.now = start + 1_500_000
    FlatPlatform.state.workIntervalMembers = [1]
    FlatPlatform.state.workIntervalDemandPpb = 1_000_000_000
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.cpu = 0
    XCTAssertFalse(scheduler.applyWorkIntervalBoosts(interval, now: scheduler.monotonic()))
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)
  }

  /// Reclassifying the thread that keeps running is frequency evidence even
  /// though the selection does not switch, whether it enters another QoS
  /// class or deadline class. A no-op reclassification leaves the quiet
  /// cluster unarmed: exact effective-class evidence, not the API call
  /// itself, is the input edge.
  func testReclassificationArmsFrequencyEvidenceOnlyWhenEffectiveClassChanges() {
    let scheduler = filled(
      threads: 1, cpus: 1, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.background) else {
      return XCTFail("initial reclassification refused")
    }
    FlatPlatform.drain()
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let mask = scheduler.enter()
    let cluster = scheduler.clusterRecord(of: 0)
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(mask)
    FlatPlatform.drain()
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.cpu = 0

    guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.interactive) else {
      return XCTFail("effective reclassification refused")
    }
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)

    let quiet = scheduler.enter()
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(quiet)
    guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.interactive) else {
      return XCTFail("no-op reclassification refused")
    }
    XCTAssertFalse(unsafe cluster.pointee.frequencyDue)

    guard case .reclassified = scheduler.reclassifyDeadline(
      1, budget: 1_000_000, period: 10_000_000, deadline: 10_000_000)
    else { return XCTFail("deadline reclassification refused") }
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)
  }

  /// Wait propagation can raise the class of the owner while no processor
  /// is allowed to switch: the owner of the wait holds its own lock inside
  /// the propagation operation. That effective-class edge is frequency
  /// evidence in its own right, so the quiet cluster owes the bounded pass.
  func testWaitPropagationArmsFrequencyEvidenceWithoutADispatch() {
    let scheduler = filled(
      threads: 2, cpus: 1, threadsPerCPU: 3, timerSlots: 2, clusterWidth: 1)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.background)
    else { return XCTFail("initial reclassification refused") }
    guard case .reclassified = scheduler.reclassify(2, qos: SchedClass.interactive)
    else { return XCTFail("waiter reclassification refused") }
    FlatPlatform.drain()
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let mask = scheduler.enter()
    let cluster = scheduler.clusterRecord(of: 0)
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(mask)
    FlatPlatform.drain()
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.cpu = 0

    scheduler.withPropagation { graph, own, inherit in
      XCTAssertNotNil(
        graph.begin(
          .mutex, waiter: 2, owner: 1,
          waiterClass: own(2)!, ownerClass: own(1)!))
      graph.forEachPropagationUpdate(from: 1, baseClass: own, body: inherit)
    }
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)
  }

  /// Removing a queued or sleeping thread withdraws its future utilization
  /// from the source cluster even though no dispatch belongs to the removal.
  /// The input change arms the ordinary bounded frequency pass rather than
  /// running frequency work inside the removal.
  func testRemovingSleepingThreadArmsFrequencyEvidenceWithoutADispatch() {
    let scheduler = filled(
      threads: 1, cpus: 1, threadsPerCPU: 2, timerSlots: 2, clusterWidth: 1)
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(
      at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500_000_000, energy: 1))
    points.initializeElement(
      at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 2))
    defer {
      FlatPlatform.state.points = nil
      points.deallocate()
    }
    FlatPlatform.state.points = points

    XCTAssertEqual(
      sendToSleep(scheduler, thread: 1, deadline: scheduler.monotonic() + 3_600_000_000_000), 0)
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let mask = scheduler.enter()
    let cluster = scheduler.clusterRecord(of: 0)
    unsafe cluster.pointee.lastPassAt = 0
    unsafe cluster.pointee.nextPassAt = KernelSchedulerCluster.never
    unsafe cluster.pointee.carrier = -1
    unsafe cluster.pointee.frequencyDue = false
    scheduler.leave(mask)
    FlatPlatform.drain()
    FlatPlatform.state.frequencyRequestLog.removeAll()
    FlatPlatform.state.cpu = 0

    guard case .removed = scheduler.remove(1) else {
      return XCTFail("sleeping thread removal refused")
    }
    XCTAssertTrue(FlatPlatform.state.frequencyRequestLog.isEmpty)
    XCTAssertTrue(unsafe cluster.pointee.frequencyDue)
    XCTAssertNotEqual(unsafe cluster.pointee.nextPassAt, KernelSchedulerCluster.never)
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
