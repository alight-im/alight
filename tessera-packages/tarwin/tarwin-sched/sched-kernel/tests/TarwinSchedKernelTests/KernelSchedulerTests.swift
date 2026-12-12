import Foundation
import Synchronization
import TarwinSched
import TarwinSchedEnergy
import TarwinSchedKernel
import TarwinTime
import XCTest

/// Fixed storage a test lends to one WorkInterval object for the object's
/// lifetime.
private final class WorkIntervalMemberStorage: @unchecked Sendable {
  let buffer: UnsafeMutableBufferPointer<UInt64>

  init(capacity: Int) {
    buffer = .allocate(capacity: capacity)
    buffer.initialize(repeating: 0)
  }

  deinit { buffer.deallocate() }
}

/// The thermal ladder used by the kernel-composed pressure tests. Its
/// frequency rungs fall between the fixture's operating points where exact
/// point equality would not prove that the ceiling itself is enforced.
private func pressureTestLadder() -> ThermalResponseLadder? {
  ThermalResponseLadder(
    nominal: ThermalResponseStep(frequencyCeilingPpb: 1_000_000_000),
    fair: ThermalResponseStep(
      frequencyCeilingPpb: 800_000_000, backgroundCapPpb: 500_000_000),
    serious: ThermalResponseStep(
      frequencyCeilingPpb: 500_000_000, backgroundCapPpb: 250_000_000,
      utilityCapPpb: 500_000_000),
    critical: ThermalResponseStep(
      frequencyCeilingPpb: 250_000_000, backgroundCapPpb: 100_000_000,
      utilityCapPpb: 250_000_000, initiatedCapPpb: 500_000_000))
}

private func pressureTestPoints() -> [FrequencyPoint] {
  [
    FrequencyPoint(hz: 500_000_000, capacity: 300_000_000, energy: 20),
    FrequencyPoint(hz: 1_000_000_000, capacity: 600_000_000, energy: 45),
    FrequencyPoint(hz: 2_000_000_000, capacity: 1_000_000_000, energy: 100),
  ]
}

/// A minimal platform that relies on the protocol's default deadline
/// transaction. The default is safety-critical: without an implementation
/// backed by the job object, realtime admission must fail closed rather than
/// consume unaccounted cluster bandwidth.
private enum NoDeadlineTransactionPlatform: KernelSchedulerPlatform {
  typealias Machine = HostMachine

  nonisolated(unsafe) static var now: UInt64 = 0
  nonisolated(unsafe) static var recordStorage: UnsafeMutablePointer<KernelSchedulerThread>?

  static func counterTicks() -> UInt64 {
    now += 1_000
    return now
  }
  static func maskInterrupts() -> UInt64 { 0 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { 0 }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool { true }
  static func spinHint() {}
  static func waitForInterrupt() {}
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread == 1, let recordStorage else { return nil }
    return recordStorage
  }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0,
      jobLimitPpb: 1_000_000_000, entitled: true)
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("scheduler fault \(fault)")
  }
}

final class KernelSchedulerTests: XCTestCase {
  private let millisecond: UInt64 = 1_000_000

  /// Section 12.8: runnable threads end up one to a processor while there
  /// are processors without one.
  func testRunnableThreadsSpreadOverTheProcessors() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let spread = Atomic<Bool>(false)
    world.boot { world in
      for thread in 2...4 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          _ = world.spin { stop.load(ordering: .relaxed) }
        }
      }
      let found = world.spin {
        Set((1...4).map { world.scheduler.resident(of: $0)! }).count == 4
      }
      spread.store(found, ordering: .relaxed)
      stop.store(true, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertTrue(spread.load(ordering: .relaxed))
  }

  /// Architecture-private idle wake evidence is published before the
  /// reschedule interrupt that remains the architectural fallback. x64 uses
  /// that ordering for MONITOR/MWAIT: the wake word can end the wait early,
  /// but a CPU in HLT or a firmware-less state still receives the interrupt.
  func testRemoteWakePublishesThreadWorkBeforeRescheduleInterrupt() {
    let world = HostWorld(cpus: 2)
    let ran = Atomic<Bool>(false)
    let events = Mutex<[(cpu: Int, event: HostRescheduleEvent)]>([])
    world.boot { world in
      XCTAssertTrue(world.spawnSuspended(2, qos: SchedClass.normal) { world in
        ran.store(true, ordering: .relaxed)
        world.done.signal()
      })
      let publishedBefore = world.rescheduleEvents.count
      XCTAssertTrue(world.scheduler.wake(2))
      let log = world.rescheduleEvents
      events.withLock { $0 = Array(log.dropFirst(publishedBefore)) }
    }
    XCTAssertTrue(world.finish())
    XCTAssertTrue(ran.load(ordering: .relaxed))
    let suffix = events.withLock { $0 }
    let publishedBeforeInterrupt = suffix.indices.contains { index in
      guard suffix[index].event == .workPublished, index + 1 < suffix.count
      else { return false }
      return suffix[index + 1].cpu == suffix[index].cpu
        && suffix[index + 1].event == .interruptSent
    }
    XCTAssertTrue(publishedBeforeInterrupt)
  }

  /// Section 12.4 composed into the kernel's wake placement: an overdue
  /// interval member uses the interval's demand floor, so a wake chooses the
  /// faster high-power core even though the member's independent demand would
  /// fit the cheaper core.
  func testWorkIntervalWakeChoosesCoreFromKernelComposition() {
    let world = HostWorld(
      cpus: 2, capacities: [2_000, 500], energies: [10, 1])
    let storage = WorkIntervalMemberStorage(capacity: 1)
    let woke = Mutex<Bool>(false)
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertTrue(world.spawnSuspended(2, qos: SchedClass.normal) { world in
        world.done.signal()
      })
      guard var interval = WorkInterval(
        owner: 1, referenceCapacity: 1_000, members: storage.buffer)
      else {
        XCTFail("interval storage refused")
        world.done.signal()
        return
      }
      XCTAssertTrue(interval.join(2, by: 1))
      let start = scheduler.monotonic()
      guard interval.begin(by: 1, start: start, deadline: start + 1_000) != nil else {
        XCTFail("interval begin refused")
        world.done.signal()
        return
      }
      while scheduler.monotonic() <= start + 1_000 { world.poll() }
      woke.withLock { $0 = scheduler.wake(2, workInterval: interval) }
    }
    XCTAssertTrue(world.finish())
    XCTAssertTrue(woke.withLock { $0 })
    let entries = world.contextSwitches.filter { $0.to == 2 }
    XCTAssertEqual(entries.first?.cpu, 0)
  }

  /// Interval-aware wake composition fails closed on membership evidence:
  /// passing an interval that does not contain the thread neither wakes nor
  /// migrates it, and the unchanged thread remains wakeable by the ordinary
  /// operation afterwards.
  func testWorkIntervalWakeRejectsNonmemberWithoutPublishingAWake() {
    let world = HostWorld(cpus: 2, capacities: [2_000, 500], energies: [10, 1])
    let storage = WorkIntervalMemberStorage(capacity: 1)
    let outcomes = Mutex<(intervalWake: Bool, ordinaryWake: Bool)?>(nil)
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertTrue(world.spawnSuspended(2, qos: SchedClass.normal) { world in
        world.done.signal()
      })
      guard var interval = WorkInterval(
        owner: 1, referenceCapacity: 1_000, members: storage.buffer)
      else {
        XCTFail("interval storage refused")
        world.done.signal()
        return
      }
      XCTAssertTrue(interval.join(3, by: 1))
      let intervalWake = scheduler.wake(2, workInterval: interval)
      let switchedAfterRejection = world.contextSwitches.contains { $0.to == 2 }
      let ordinaryWake = scheduler.wake(2)
      outcomes.withLock { $0 = (intervalWake, ordinaryWake) }
      XCTAssertFalse(switchedAfterRejection)
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(outcomes.withLock { $0 }?.intervalWake, false)
    XCTAssertEqual(outcomes.withLock { $0 }?.ordinaryWake, true)
    XCTAssertTrue(world.contextSwitches.contains { $0.to == 2 })
  }

  /// The kernel frequency composition reads the owner record it already
  /// maintains for migration. The result is exact for the resident cluster
  /// and zero for the other cluster without probing every CPU in either
  /// frequency domain for membership.
  func testWorkIntervalFrequencyDemandUsesKernelOwnerResidency() {
    let world = HostWorld(
      cpus: 2, clusters: [0, 1], capacities: [1_000, 1_000], energies: [1, 1])
    let storage = WorkIntervalMemberStorage(capacity: 1)
    let stop = Atomic<Bool>(false)
    world.boot { world in
      let scheduler = world.scheduler!
      defer {
        stop.store(true, ordering: .relaxed)
        world.done.signal()
      }
      XCTAssertTrue(world.spawnSuspended(2, qos: SchedClass.normal) { world in
        _ = world.spin { stop.load(ordering: .relaxed) }
      })
      XCTAssertTrue(scheduler.wake(2))
      guard let resident = scheduler.resident(of: 2) else {
        XCTFail("woken thread has no resident processor")
        return
      }
      guard var interval = WorkInterval(
        owner: 1, referenceCapacity: 1_000, members: storage.buffer)
      else {
        XCTFail("interval storage refused")
        return
      }
      XCTAssertTrue(interval.join(2, by: 1))
      let start = scheduler.monotonic()
      guard let first = interval.begin(by: 1, start: start, deadline: start + 100) else {
        XCTFail("first interval begin refused")
        return
      }
      XCTAssertTrue(interval.charge(2, epoch: first, from: start, to: start + 80, capacity: 1_000))
      XCTAssertTrue(interval.complete(by: 1, epoch: first, now: start + 100))
      guard let current = interval.begin(by: 1, start: start + 100, deadline: start + 200) else {
        XCTFail("current interval begin refused")
        return
      }
      XCTAssertTrue(interval.charge(2, epoch: current, from: start + 100, to: start + 140, capacity: 1_000))

      let now = start + 150
      let expected = interval.frequencyDemandPpb(2, now: now)
      XCTAssertNotEqual(expected, 0)
      let residentCluster = world.cpuClusters[resident]
      let otherCluster = residentCluster == 0 ? UInt32(1) : UInt32(0)
      let mask = scheduler.enter()
      let residentDemand = scheduler.workIntervalFrequencyDemandLocked(
        cluster: residentCluster, interval: interval, now: now)
      let otherDemand = scheduler.workIntervalFrequencyDemandLocked(
        cluster: otherCluster, interval: interval, now: now)
      let maximum = scheduler.maximumWorkIntervalFrequencyDemandLocked(
        cluster: residentCluster, at: now
      ) { visit in
        visit(interval)
      }
      scheduler.leave(mask)
      XCTAssertEqual(residentDemand, expected)
      XCTAssertEqual(otherDemand, 0)
      XCTAssertEqual(maximum, expected)
    }
    XCTAssertTrue(world.finish())
  }

  /// Section 12.2: a local reclassification still dispatches the caller's own
  /// heart. The coordinator mutates queue state only; without this local
  /// dispatch the normal thread below would never run before the result was
  /// recorded.
  func testLocalReclassificationDispatchesTheOwningProcessor() {
    let world = HostWorld(cpus: 1)
    let ran = Atomic<Bool>(false)
    let result = Mutex<(SchedulerDeadlineMutationOutcome, Bool)?>(nil)
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertTrue(world.spawn(2, qos: SchedClass.normal) { _ in
        ran.store(true, ordering: .relaxed)
      })
      let outcome = scheduler.reclassify(1, qos: SchedClass.background)
      result.withLock { $0 = (outcome, ran.load(ordering: .relaxed)) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0 }?.0, .reclassified(cpu: 0))
    XCTAssertEqual(result.withLock { $0 }?.1, true)
  }

  /// Section 26.5's coordinated-frequency boundary: the owning CPU applies
  /// a pending hardware write at the start of a scheduler pass and its
  /// machine receives the certified control point, not a frequency re-read.
  /// Consuming the write does not manufacture another boundary on later
  /// passes.
  func testPendingFrequencyWriteIsAppliedOnceAtSchedulerPass() {
    let world = HostWorld(cpus: 1)
    let hz = UInt64(1_800_000_000)
    world.boot { world in
      world.setPendingFrequencyWrite(on: 0, hz: hz)
      // An invalid creation still enters the scheduler before it examines
      // the thread record, making it a precise pass-boundary probe that
      // changes no runnable-thread state.
      XCTAssertFalse(world.scheduler.create(thread: 99, qos: SchedClass.normal))
      XCTAssertFalse(world.scheduler.create(thread: 99, qos: SchedClass.normal))
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(world.exactFrequencyWrites.count, 1)
    XCTAssertEqual(world.exactFrequencyWrites.first?.cpu, 0)
    XCTAssertEqual(world.exactFrequencyWrites.first?.hz, hz)
  }

  /// A coordinated catch-up pass can cross several accepted writes before a
  /// thread runs again. Every certified boundary reaches the owning CPU's
  /// machine in hardware order; collapsing the catch-up to only the newest
  /// frequency would skip the exact section 26.5 interval transitions.
  func testPendingFrequencyCatchUpReportsEveryBoundaryInOrder() {
    let world = HostWorld(cpus: 1)
    world.boot { world in
      world.setPendingFrequencyWrite(on: 0, hz: 900_000_000)
      world.setPendingFrequencyWrite(on: 0, hz: 1_400_000_000)
      world.setPendingFrequencyWrite(on: 0, hz: 1_100_000_000)
      XCTAssertFalse(world.scheduler.create(thread: 99, qos: SchedClass.normal))
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(world.exactFrequencyWrites.map(\.cpu), [0, 0, 0])
    XCTAssertEqual(
      world.exactFrequencyWrites.map(\.hz),
      [900_000_000, 1_400_000_000, 1_100_000_000])
  }

  /// Section 25.8 composed into section 17.2: on a vulnerable physical core,
  /// a second job is not placed on the idle sibling while the first runs,
  /// does not displace it on its own hardware thread, and runs once the
  /// first leaves the core.
  func testVulnerableCoreRunsOneJobAcrossSiblings() {
    let world = HostWorld(
      cpus: 2, cores: [0, 0], vulnerableToSiblingLeak: [true, true],
      jobs: [1: 7, 2: 9])
    let held = Mutex<(resident: Int?, running: UInt64, siblingEnforces: Bool)?>(nil)
    let started = Atomic<Bool>(false)
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertTrue(world.spawn(2, qos: SchedClass.normal) { world in
        started.store(true, ordering: .relaxed)
        world.done.signal()
      })
      scheduler.withRunQueue(0) { queue in
        held.withLock {
          $0 = (scheduler.resident(of: 2), queue.running, queue.enforcesCoreIsolation)
        }
      }
      scheduler.park()
    }
    XCTAssertTrue(world.finish(seconds: 5))
    XCTAssertTrue(started.load(ordering: .relaxed))
    let seen = held.withLock { $0 }
    XCTAssertEqual(seen?.resident, 0)
    XCTAssertEqual(seen?.running, 1, "the conflicting job must not displace the running job")
    XCTAssertEqual(seen?.siblingEnforces, true)
  }

  /// Section 17.2: a sleep ends at its deadline, never before it, with a
  /// stated tolerance and with the class's.
  func testSleepEndsAtItsDeadlineAndNotBefore() {
    let world = HostWorld(cpus: 2)
    let ends = Mutex<[(KernelSleepEnd, Bool)]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      var deadline = scheduler.monotonic() + 20 * millisecond
      var end = scheduler.sleep(until: deadline, tolerance: .strict)
      ends.withLock { $0.append((end, scheduler.monotonic() >= deadline)) }
      deadline = scheduler.monotonic() + 20 * millisecond
      end = scheduler.sleep(until: deadline)
      ends.withLock { $0.append((end, scheduler.monotonic() >= deadline)) }
      // A deadline already past is no sleep at all.
      end = scheduler.sleep(until: scheduler.monotonic(), tolerance: .strict)
      ends.withLock { $0.append((end, true)) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = ends.withLock { $0 }
    XCTAssertEqual(seen.count, 3)
    for (end, notEarly) in seen {
      XCTAssertEqual(end, .deadline)
      XCTAssertTrue(notEarly)
    }
  }

  /// Section 12.11 with section 17.2: a timer that fires late is measured
  /// from the deadline it owed the sleeper, not from the late interrupt.
  func testSleepTimerWakeIsMeasuredFromItsDeadline() {
    let world = HostWorld(cpus: 2)
    struct Seen {
      var end: KernelSleepEnd?
      var deadline: UInt64 = 0
      var measures: [SchedulerMeasure] = []
    }
    let result = Mutex<Seen?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        _ = scheduler.sleep(
          until: scheduler.monotonic() + 2 * millisecond, tolerance: .strict)
        // The machine loses time while thread 1 is asleep, as a stopped or
        // stolen CPU does. Its timer interrupt is therefore drained long
        // after the deadline it owed the sleeper.
        world.loseTime(30 * millisecond)
      }
      world.clearSchedulerMeasures()
      let deadline = scheduler.monotonic() + 20 * millisecond
      let end = scheduler.sleep(until: deadline, tolerance: .strict)
      result.withLock {
        $0 = Seen(end: end, deadline: deadline, measures: world.schedulerMeasures)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    guard let seen = result.withLock({ $0 }) else {
      XCTFail("the sleeping thread did not run")
      return
    }
    XCTAssertEqual(seen.end, .deadline)
    let wakes = seen.measures.compactMap { measure -> UInt64? in
      guard case .wakeToRunning(_, 1, SchedClass.interactive, let wokenAt, _) = measure
      else { return nil }
      return wokenAt
    }
    XCTAssertEqual(wakes, [seen.deadline])
  }

  /// A thread woken before its deadline takes its timer back: the timer
  /// does not end a later sleep early.
  func testEarlyWakeCancelsTheSleepTimer() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<(first: KernelSleepEnd?, second: KernelSleepEnd?, notEarly: Bool)>(
      (nil, nil, false))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        let first = scheduler.sleep(
          until: scheduler.monotonic() + 60 * millisecond, tolerance: .strict)
        // Past the first deadline: its timer would end this one early.
        let deadline = scheduler.monotonic() + 150 * millisecond
        let second = scheduler.sleep(until: deadline, tolerance: .strict)
        result.withLock { $0 = (first, second, scheduler.monotonic() >= deadline) }
        world.done.signal()
      }
      // Thread 2 is asleep once a wake finds it waiting.
      _ = world.spin { scheduler.wake(2) }
      scheduler.park()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen.first, .woken)
    XCTAssertEqual(seen.second, .deadline)
    XCTAssertTrue(seen.notEarly)
  }

  /// Sections 12.7 rule 2 and 17.2 rule 3: with every thread asleep no
  /// processor takes a timer interrupt until the one that ends the sleep.
  func testNoTimerInterruptWhileNothingIsDue() {
    let world = HostWorld(cpus: 4)
    let interrupts = Atomic<UInt64>(.max)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      let before = world.timerInterrupts
      _ = scheduler.sleep(until: scheduler.monotonic() + 300 * millisecond, tolerance: .strict)
      interrupts.store(world.timerInterrupts - before, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(interrupts.load(ordering: .relaxed), 1)
  }

  /// Section 12.3: a cluster admits deadline reservations up to what it can
  /// honor, refuses the next, and admits again once one is removed.
  func testDeadlineAdmissionIsBoundedAndReleasedOnRemoval() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<(admitted: Int, refusedAgain: Bool, afterRemoval: Bool)>((0, false, false))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      func admit(_ thread: UInt64) -> Bool {
        if case .admitted = scheduler.createDeadline(
          thread: thread, budget: 3 * millisecond, period: 10 * millisecond,
          deadline: 10 * millisecond)
        {
          return true
        }
        return false
      }
      var thread: UInt64 = 2
      while thread < 40, admit(thread) { thread += 1 }
      let admitted = Int(thread) - 2
      let refusedAgain = !admit(thread)
      var afterRemoval = false
      if admitted > 0, case .removed = scheduler.remove(2) { afterRemoval = admit(thread) }
      result.withLock { $0 = (admitted, refusedAgain, afterRemoval) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertGreaterThan(seen.admitted, 0)
    XCTAssertLessThan(seen.admitted, 38)
    XCTAssertTrue(seen.refusedAgain)
    XCTAssertTrue(seen.afterRemoval)
  }

  /// A platform that does not implement the cross-owner transaction cannot
  /// admit realtime work at all. This is the fail-closed half of section
  /// 12.3 rule 3: scheduler capacity alone is never authority to reserve
  /// deadline bandwidth outside the job ledger.
  func testDeadlineAdmissionFailsClosedWithoutAJobReservationTransaction() {
    typealias Scheduler = KernelScheduler<NoDeadlineTransactionPlatform>
    let record = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: 1)
    record.initialize(to: KernelSchedulerThread())
    let clocks = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let byteCount = Scheduler.storageBytes(cpus: 1, threadsPerCPU: 2, timerSlots: 1)!
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 64)
    NoDeadlineTransactionPlatform.now = 0
    NoDeadlineTransactionPlatform.recordStorage = record
    defer {
      NoDeadlineTransactionPlatform.recordStorage = nil
      memory.deallocate()
      clocks.deallocate()
      record.deallocate()
    }

    let cpus = [KernelSchedulerCPU(
      cluster: 0, features: 0, capacity: 1_000, energy: 1, efficiency: false)]
    let scheduler = cpus.withUnsafeBufferPointer { cpus in
      Scheduler.compose(
        in: memory, cpus: cpus, clocks: UnsafePointer(clocks), threadsPerCPU: 2,
        timerSlots: 1, now: 0, machine: { _ in HostMachine() })
    }
    XCTAssertNotNil(scheduler)
    let outcome = scheduler?.createDeadline(
      thread: 1, budget: millisecond, period: 10 * millisecond,
      deadline: 10 * millisecond)
    XCTAssertEqual(outcome, .rejected(.admissionRejected))
    XCTAssertNil(scheduler?.resident(of: 1))
  }

  /// Section 12.3 rule 3: the scheduler admission and the job object's
  /// aggregate reservation commit as one transaction, replacement nets the
  /// old charge and revocation repays it exactly.
  func testDeadlineJobReservationCommitsReplacementAndRevocationExactly() {
    let world = HostWorld(cpus: 1)
    let result = Mutex<(first: UInt64, replaced: UInt64, released: UInt64, commits: Int)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      guard case .admitted = scheduler.createDeadline(
        thread: 2, budget: 4 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      else {
        world.done.signal()
        return
      }
      let first = world.realtimeUsed(job: 1)
      guard case .reclassified = scheduler.reclassifyDeadline(
        2, budget: 2 * millisecond, period: 10 * millisecond, deadline: 10 * millisecond)
      else {
        world.done.signal()
        return
      }
      let replaced = world.realtimeUsed(job: 1)
      guard case .reclassified = scheduler.reclassify(2, qos: SchedClass.normal) else {
        world.done.signal()
        return
      }
      let released = world.realtimeUsed(job: 1)
      result.withLock {
        $0 = (first, replaced, released, world.realtimeCommitLog.count)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.first, 400_000_000)
    XCTAssertEqual(seen?.replaced, 200_000_000)
    XCTAssertEqual(seen?.released, 0)
    XCTAssertEqual(seen?.commits, 3)
  }

  /// The job cap is enforced independently of cluster utilization: capacity
  /// the cluster could honor is refused when it would pass the job's cap, and
  /// the atomic refusal neither charges the job nor disturbs the reservation
  /// already admitted inside the cap.
  func testDeadlineJobCapRefusalIsAtomicAndIndependentOfClusterCapacity() {
    let world = HostWorld(cpus: 2, jobs: [2: 7, 3: 7], jobLimits: [7: 500_000_000])
    let result = Mutex<(used: UInt64, replacedRefused: Bool, commits: Int)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      guard case .admitted = scheduler.createDeadline(
        thread: 2, budget: 4 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      else {
        world.done.signal()
        return
      }
      let admittedRefused = scheduler.createDeadline(
        thread: 3, budget: 2 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      let replacementRefused = scheduler.reclassifyDeadline(
        2, budget: 6 * millisecond, period: 10 * millisecond, deadline: 10 * millisecond)
      result.withLock {
        $0 = (
          world.realtimeUsed(job: 7),
          admittedRefused == .rejected(.admissionRejected)
            && replacementRefused == .rejected(.admissionRejected),
          world.realtimeCommitLog.count
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.used, 400_000_000)
    XCTAssertEqual(seen?.replacedRefused, true)
    XCTAssertEqual(seen?.commits, 1)
  }

  /// A parent's cap bounds the aggregate of its descendant jobs, not each
  /// child independently: two child admissions that would fit their own caps
  /// are still one atomic job-tree reservation ledger.
  func testDeadlineJobReservationCapAggregatesAcrossDescendantJobs() {
    let world = HostWorld(
      cpus: 2, jobs: [2: 7, 3: 8], jobParents: [7: 5, 8: 5],
      jobLimits: [5: 550_000_000, 7: 400_000_000, 8: 400_000_000])
    let result = Mutex<(parent: UInt64, sibling: UInt64, refused: Bool)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      guard case .admitted = scheduler.createDeadline(
        thread: 2, budget: 4 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      else {
        world.done.signal()
        return
      }
      let siblingOutcome = scheduler.createDeadline(
        thread: 3, budget: 2 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      result.withLock {
        $0 = (
          world.realtimeUsed(job: 5), world.realtimeUsed(job: 8),
          siblingOutcome == .rejected(.admissionRejected)
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.parent, 400_000_000)
    XCTAssertEqual(seen?.sibling, 0)
    XCTAssertEqual(seen?.refused, true)
  }

  /// A scheduler-side admission refusal commits no job-side charge; teardown
  /// of the admitted thread later releases exactly the charge it made.
  func testDeadlineJobReservationRefusalAndRemovalAreExact() {
    let world = HostWorld(cpus: 1)
    let result = Mutex<(afterRefusal: UInt64, afterRemoval: UInt64, commits: Int)?>(nil)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      guard case .admitted = scheduler.createDeadline(
        thread: 2, budget: 8 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      else {
        world.done.signal()
        return
      }
      if case .admitted = scheduler.createDeadline(
        thread: 3, budget: 2 * millisecond, period: 10 * millisecond,
        deadline: 10 * millisecond)
      {
        // The cluster's 90% admission bound must reject this second 20%.
        world.done.signal()
        return
      }
      let afterRefusal = world.realtimeUsed(job: 1)
      guard case .removed = scheduler.remove(2) else {
        world.done.signal()
        return
      }
      let afterRemoval = world.realtimeUsed(job: 1)
      result.withLock {
        $0 = (afterRefusal, afterRemoval, world.realtimeCommitLog.count)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertEqual(seen?.afterRefusal, 800_000_000)
    XCTAssertEqual(seen?.afterRemoval, 0)
    XCTAssertEqual(seen?.commits, 2)
  }

  /// A blocked thread is off its processor when `block` returns and gets no
  /// processor time until it is woken.
  func testBlockedThreadDoesNotRunUntilWoken() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let work = Atomic<UInt64>(0)
    let result = Mutex<[Bool]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        _ = world.spin {
          work.add(1, ordering: .relaxed)
          return stop.load(ordering: .relaxed)
        }
      }
      var checks = [world.spin { work.load(ordering: .relaxed) > 0 }]
      checks.append(scheduler.block(2))
      let workThen = work.load(ordering: .relaxed)
      let serviceThen = scheduler.serviceTime(2)
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      checks.append(work.load(ordering: .relaxed) == workThen)
      checks.append(serviceThen != nil && scheduler.serviceTime(2) == serviceThen)
      checks.append(scheduler.wake(2))
      checks.append(world.spin { work.load(ordering: .relaxed) > workThen })
      stop.store(true, ordering: .relaxed)
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0 }, [true, true, true, true, true, true])
  }

  /// Sections 11.1 and 12.2: the scheduler's job-freeze veto stops a
  /// running thread from receiving more processor time until thaw releases
  /// exactly that veto. The operation is idempotent and refuses a thread
  /// the scheduler does not hold.
  func testUserReturnStopFreezesRunningThreadUntilReleased() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let work = Atomic<UInt64>(0)
    let result = Mutex<[Bool]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.normal) { world in
        _ = world.spin {
          work.add(1, ordering: .relaxed)
          return stop.load(ordering: .relaxed)
        }
      }
      var checks = [world.spin { work.load(ordering: .relaxed) > 0 }]
      checks.append(scheduler.isStoppedAtUserReturn(2) == false)
      checks.append(scheduler.stopAtUserReturn(2))
      checks.append(scheduler.stopAtUserReturn(2))
      checks.append(scheduler.isStoppedAtUserReturn(2) == true)
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      let frozenWork = work.load(ordering: .relaxed)
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      checks.append(work.load(ordering: .relaxed) == frozenWork)
      checks.append(scheduler.releaseFromUserReturnStop(2))
      checks.append(scheduler.isStoppedAtUserReturn(2) == false)
      checks.append(world.spin { work.load(ordering: .relaxed) > frozenWork })
      stop.store(true, ordering: .relaxed)
      let unknown = UInt64(world.threadLimit) + 1
      checks.append(!scheduler.stopAtUserReturn(unknown))
      checks.append(scheduler.isStoppedAtUserReturn(unknown) == nil)
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0.count }, 11)
    XCTAssertTrue(result.withLock { $0.allSatisfy { $0 } })
  }

  /// A wake does not launder a frozen thread back into execution: the
  /// thread may become runnable in the run queue, but the independent
  /// user-return veto keeps it off every processor until thaw.
  func testWokenThreadStaysFrozenUntilUserReturnStopIsReleased() {
    let world = HostWorld(cpus: 2)
    let stop = Atomic<Bool>(false)
    let work = Atomic<UInt64>(0)
    let result = Mutex<[Bool]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      var checks = [
        world.spawnSuspended(2, qos: SchedClass.normal) { world in
          work.add(1, ordering: .relaxed)
          _ = world.spin { stop.load(ordering: .relaxed) }
        },
      ]
      checks.append(scheduler.stopAtUserReturn(2))
      checks.append(scheduler.wake(2))
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      checks.append(work.load(ordering: .relaxed) == 0)
      checks.append(scheduler.releaseFromUserReturnStop(2))
      checks.append(world.spin { work.load(ordering: .relaxed) != 0 })
      stop.store(true, ordering: .relaxed)
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0.count }, 6)
    XCTAssertTrue(result.withLock { $0.allSatisfy { $0 } })
  }

  /// A processor taken out of placement gets no woken thread.
  func testOfflineProcessorReceivesNoWokenThread() {
    let world = HostWorld(cpus: 4)
    let stop = Atomic<Bool>(false)
    let running = Atomic<Int>(0)
    let result = Mutex<[Int]>([])
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      precondition(scheduler.setOnline(2, false) && scheduler.setOnline(3, false))
      for thread in 2...7 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          running.add(1, ordering: .relaxed)
          _ = world.spin { stop.load(ordering: .relaxed) }
        }
      }
      _ = world.spin { running.load(ordering: .relaxed) == 6 }
      _ = scheduler.sleep(until: scheduler.monotonic() + 30 * millisecond, tolerance: .strict)
      let residents = (2...7).map { scheduler.resident(of: $0)! }
      stop.store(true, ordering: .relaxed)
      result.withLock { $0 = residents }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let residents = result.withLock { $0 }
    XCTAssertEqual(residents.count, 6)
    XCTAssertTrue(residents.allSatisfy { $0 == 0 || $0 == 1 }, "\(residents)")
  }

  /// A removed thread is gone from the scheduler: it cannot be woken and
  /// has no service time.
  func testRemovedThreadIsGone() {
    let world = HostWorld(cpus: 2)
    let result = Mutex<[Bool]>([])
    world.boot { world in
      let scheduler = world.scheduler!
      var checks = [scheduler.create(thread: 2, qos: SchedClass.background)]
      checks.append(scheduler.serviceTime(2) != nil)
      if case .removed = scheduler.remove(2) { checks.append(true) } else { checks.append(false) }
      checks.append(!scheduler.wake(2))
      checks.append(scheduler.serviceTime(2) == nil)
      checks.append(scheduler.resident(of: 2) == nil)
      // A thread with no record is refused, not created.
      checks.append(!scheduler.create(thread: UInt64(world.threadLimit) + 1, qos: SchedClass.normal))
      result.withLock { $0 = checks }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(result.withLock { $0 }, [true, true, true, true, true, true, true])
  }

  /// Section 12.4: applying an interval that is about to miss raises its
  /// Background member above the Normal incumbent at once, and completing
  /// the interval clears that boost instead of leaving the member latched
  /// at UserInteractive.
  func testWorkIntervalBoostPreemptsAndCompletionClearsIt() {
    final class MemberStorage: @unchecked Sendable {
      let buffer: UnsafeMutableBufferPointer<UInt64>
      init() {
        buffer = .allocate(capacity: 1)
        buffer.initialize(repeating: 0)
      }
      deinit { buffer.deallocate() }
    }

    let world = HostWorld(cpus: 1)
    let storage = MemberStorage()
    let events = Mutex<[String]>([])
    let outcomes = Mutex<(applied: Bool, cleared: Bool)>((false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.background) { world in
        events.withLock { $0.append("background-first") }
        scheduler.park()
        events.withLock { $0.append("background-second") }
        scheduler.park()
        events.withLock { $0.append("background-third") }
        _ = scheduler.wake(1)
      }
      world.spawn(3, qos: SchedClass.normal) { world in
        events.withLock { $0.append("normal-first") }
        guard var interval = WorkInterval(
          owner: 1, referenceCapacity: 100, members: storage.buffer)
        else { fatalError("interval storage refused") }
        precondition(interval.join(2, by: 1))
        let base = scheduler.monotonic()
        guard let first = interval.begin(by: 1, start: base, deadline: base + 100) else {
          fatalError("first interval refused")
        }
        precondition(interval.charge(2, epoch: first, from: base, to: base + 40, capacity: 100))
        precondition(interval.complete(by: 1, epoch: first, now: base + 40))
        guard let epoch = interval.begin(by: 1, start: base + 100, deadline: base + 200) else {
          fatalError("second interval refused")
        }
        while scheduler.monotonic() < base + 200 { world.poll() }
        precondition(world.spin(until: {
          events.withLock { $0.contains("background-first") }
        }))
        // The member is runnable but still Background, so waking it does not
        // preempt this Normal thread. Applying the interval's boost does:
        // the operation settles before returning, and the member runs first.
        precondition(scheduler.wake(2))
        events.withLock { $0.append("woke-before-boost") }
        let boostNow = scheduler.monotonic()
        precondition(interval.boostNeeded(2, now: boostNow))
        let applied = scheduler.applyWorkIntervalBoosts(interval, now: boostNow)
        events.withLock { $0.append("normal-after-boost") }

        let completedAt = scheduler.monotonic()
        precondition(interval.complete(by: 1, epoch: epoch, now: completedAt))
        precondition(!interval.boostNeeded(2, now: completedAt))
        let cleared = scheduler.applyWorkIntervalBoosts(interval, now: completedAt)
        outcomes.withLock { $0 = (applied, cleared) }

        // With the boost cleared, waking the Background member does not
        // preempt this Normal thread. If it were still boosted, `wake` would
        // switch to it before returning here.
        let woke = scheduler.wake(2)
        events.withLock { $0.append("wake-\(woke)") }
        events.withLock { $0.append("normal-after-wake") }
        scheduler.park()
        events.withLock { $0.append("normal-end") }
        world.done.signal()
      }
      scheduler.park()
      _ = scheduler.wake(3)
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(outcomes.withLock { $0.applied }, true)
    XCTAssertEqual(outcomes.withLock { $0.cleared }, true)
    XCTAssertEqual(
      events.withLock { $0 },
      [
        "normal-first", "background-first", "woke-before-boost", "background-second",
        "normal-after-boost", "wake-true", "normal-after-wake", "background-third", "normal-end",
      ])
  }

  /// Removal reports a thread exit to the WorkInterval object owner under
  /// the scheduler lock, so no interval keeps a member the scheduler can no
  /// longer boost.
  func testRemovingAThreadReportsItsWorkIntervalExit() {
    let world = HostWorld(cpus: 1)
    world.boot { world in
      let scheduler = world.scheduler!
      precondition(scheduler.create(thread: 2, qos: SchedClass.normal))
      if case .removed = scheduler.remove(2) {} else { fatalError("removal refused") }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(world.workIntervalExits.first, 2)
    XCTAssertTrue(world.workIntervalExits.contains(2))
  }

  /// Section 12.9: a window in which a processor could not be preempted for
  /// longer than the bound is counted on that processor and handed to the
  /// platform with the time it took; both reports name the same windows.
  func testAWindowOverTheBoundIsCountedAndReported() {
    let world = HostWorld(cpus: 1)
    let lost: UInt64 = 5_000_000
    let result = Mutex<(before: UInt64, after: UInt64, reported: [PreemptionWindow])>((0, 0, []))
    world.boot { world in
      let scheduler = world.scheduler!
      let before = world.countedOverBudget
      let seen = world.windowsOverBudget.count
      world.stall.store(lost, ordering: .relaxed)
      _ = scheduler.create(thread: 2, qos: SchedClass.background)
      _ = scheduler.remove(2)
      let after = world.countedOverBudget
      result.withLock { $0 = (before, after, Array(world.windowsOverBudget.dropFirst(seen))) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let (before, after, reported) = result.withLock { $0 }
    XCTAssertGreaterThan(after, before)
    XCTAssertEqual(UInt64(reported.count), after - before)
    XCTAssertTrue(reported.contains { $0.exitedAt - $0.enteredAt >= lost })
    XCTAssertTrue(reported.allSatisfy { $0.status == .exceeded })
  }

  /// Section 12.9: the window opens when interrupts are masked. Time spent
  /// identifying the processor before the run queue's lock is taken is part
  /// of it, not unmeasured time outside the bound.
  func testWindowMeasuresWorkBeforeTheSchedulerLock() {
    let world = HostWorld(cpus: 1)
    let lost: UInt64 = 5_000_000
    let result = Mutex<(count: UInt64, reported: [PreemptionWindow])>((0, []))
    world.boot { world in
      let scheduler = world.scheduler!
      let before = world.countedOverBudget
      let seen = world.windowsOverBudget.count
      world.cpuLookupStall.store(lost, ordering: .relaxed)
      _ = scheduler.create(thread: 2, qos: SchedClass.background)
      result.withLock {
        $0 = (
          world.countedOverBudget - before,
          Array(world.windowsOverBudget.dropFirst(seen))
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let (count, reported) = result.withLock { $0 }
    XCTAssertGreaterThan(count, 0)
    XCTAssertTrue(reported.contains { $0.exitedAt - $0.enteredAt >= lost })
  }

  /// Threads that park and wake each other across processors all complete:
  /// no wake is lost and no thread runs on two processors.
  func testParkAndWakeAcrossProcessorsLoseNothing() {
    let world = HostWorld(cpus: 4)
    let rounds = 400
    let parked = Atomic<Int>(0)
    let inside = Atomic<Int>(0)
    let overlapped = Atomic<Bool>(false)
    let finished = Atomic<Int>(0)
    world.boot { world in
      let scheduler = world.scheduler!
      for thread in 2...5 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.normal) { world in
          for _ in 0..<rounds {
            scheduler.park()
            parked.add(1, ordering: .relaxed)
          }
          finished.add(1, ordering: .relaxed)
        }
      }
      var next: UInt64 = 2
      let all = world.spin(seconds: 50) {
        // Only one context is ever inside thread 1.
        if inside.add(1, ordering: .relaxed).newValue != 1 {
          overlapped.store(true, ordering: .relaxed)
        }
        scheduler.wake(next)
        next = next == 5 ? 2 : next + 1
        inside.subtract(1, ordering: .relaxed)
        return finished.load(ordering: .relaxed) == 4
      }
      precondition(all)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertEqual(parked.load(ordering: .relaxed), 4 * rounds)
    XCTAssertFalse(overlapped.load(ordering: .relaxed))
  }

  /// Storage is refused for counts the scheduler does not take, and a
  /// composition in too little memory is refused whole.
  func testCompositionRefusesWhatItCannotHold() {
    typealias Scheduler = KernelScheduler<HostPlatform>
    XCTAssertNil(Scheduler.storageBytes(cpus: 0, threadsPerCPU: 64, timerSlots: 16))
    XCTAssertNil(Scheduler.storageBytes(cpus: 2, threadsPerCPU: 0, timerSlots: 16))
    XCTAssertNil(Scheduler.storageBytes(cpus: 2, threadsPerCPU: 64, timerSlots: 0))
    XCTAssertNil(
      Scheduler.storageBytes(
        cpus: 2, threadsPerCPU: 64, timerSlots: OneShotTimers.maximumSlots + 1))
    let small = Scheduler.storageBytes(cpus: 2, threadsPerCPU: 64, timerSlots: 16)!
    let large = Scheduler.storageBytes(cpus: 2, threadsPerCPU: 4_096, timerSlots: 16)!
    XCTAssertGreaterThan(large, small)
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: small - 1, alignment: 64)
    defer { memory.deallocate() }
    var clocks = SystemClocks(frequency: 1_000_000_000, counter: 0)!
    let cpus = [KernelSchedulerCPU](
      repeating: KernelSchedulerCPU(
        cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false), count: 2)
    let meterWords = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: 2 * SchedulerTargetMeter.storageWords)
    defer { meterWords.deallocate() }
    var meters: [SchedulerTargetMeter] = []
    for cpu in 0..<2 {
      let start = meterWords.baseAddress! + cpu * SchedulerTargetMeter.storageWords
      meters.append(
        SchedulerTargetMeter(
          storage: UnsafeMutableBufferPointer(
            start: start, count: SchedulerTargetMeter.storageWords))!)
    }
    let composed = cpus.withUnsafeBufferPointer { cpus in
      Scheduler.compose(
        in: memory, cpus: cpus, clocks: &clocks, threadsPerCPU: 64, timerSlots: 16, now: 0,
        machine: { cpu in
          SchedulerTargetMachine(
            machine: HostMachine(), clock: HostTargetClock(), meter: meters[cpu])
        })
    }
    XCTAssertNil(composed)

    // The widest count `storageBytes` admits must compose. In particular the
    // scheduler may not size a timer queue wider than the queue type accepts.
    let widest = Scheduler.storageBytes(
      cpus: 1, threadsPerCPU: 64, timerSlots: OneShotTimers.maximumSlots)!
    let widestMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: widest, alignment: 64)
    defer { widestMemory.deallocate() }
    let one = [KernelSchedulerCPU(
      cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false)]
    let widestComposition = one.withUnsafeBufferPointer { one in
      Scheduler.compose(
        in: widestMemory, cpus: one, clocks: &clocks, threadsPerCPU: 64,
        timerSlots: OneShotTimers.maximumSlots, now: 0,
        machine: { _ in
          SchedulerTargetMachine(
            machine: HostMachine(), clock: HostTargetClock(), meter: meters[0])
        })
    }
    XCTAssertNotNil(widestComposition)
  }

  /// Section 12.7 rule 2: an idle processor waits in the state its next
  /// timer and the latency its threads tolerate allow.
  func testIdleProcessorWaitsInTheStateTheGovernorChooses() {
    let shallow = IdleState(
      power: 10, entryLatency: 1_000, exitLatency: 1_000, targetResidency: 0)
    let deep = IdleState(
      power: 1, entryLatency: millisecond, exitLatency: millisecond,
      targetResidency: 80 * millisecond)
    func run(interactiveTolerance: UInt64) -> [(cpu: Int, plan: IdleGovernorPlan)] {
      let world = HostWorld(
        cpus: 2, idleStates: [shallow, deep],
        idleLatency: IdleLatencyPolicy(
          background: .max, utility: .max, normal: .max, initiated: .max,
          interactive: interactiveTolerance, deadline: 0))
      world.boot { [millisecond] world in
        let scheduler = world.scheduler!
        _ = scheduler.sleep(until: scheduler.monotonic() + 400 * millisecond, tolerance: .strict)
        _ = scheduler.sleep(until: scheduler.monotonic() + 20 * millisecond, tolerance: .strict)
        world.done.signal()
      }
      XCTAssertTrue(world.finish())
      return world.idlePlans
    }

    // A thread that tolerates the deep state's latency: its processor
    // takes the deep state for the long sleep and not for the short one.
    var plans = run(interactiveTolerance: 10 * millisecond).map(\.plan)
    let long = plans.filter { $0.wakeAt != nil && $0.predictedIdleNS > 200 * millisecond }
    let short = plans.filter { $0.wakeAt != nil && $0.predictedIdleNS < 40 * millisecond }
    XCTAssertFalse(long.isEmpty)
    XCTAssertTrue(long.allSatisfy { $0.state == 1 })
    XCTAssertTrue(short.contains { $0.state == 0 })
    XCTAssertFalse(short.contains { $0.state == 1 })
    // The processor with no thread and no timer sleeps as deep as it can.
    XCTAssertTrue(plans.contains { $0.wakeAt == nil && $0.state == 1 })

    // A thread that does not: its processor stays shallow however long.
    plans = run(interactiveTolerance: 100_000).map(\.plan)
    let timed = plans.filter { $0.wakeAt != nil }
    XCTAssertTrue(timed.contains { $0.predictedIdleNS > 200 * millisecond && $0.state == 0 })
    XCTAssertFalse(timed.contains { $0.state == 1 })
  }

  /// The x64 MONITOR/MWAIT contract needs wake evidence sampled before the
  /// scheduler decides there is no work. The platform hook therefore runs in
  /// every idle iteration before any governed wait it makes possible.
  func testIdleWakeObservationPrecedesEveryGovernedWait() {
    let world = HostWorld(cpus: 2)
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      _ = scheduler.sleep(until: scheduler.monotonic() + 5 * millisecond, tolerance: .strict)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())

    var prepared: [Int: Bool] = [:]
    var sawWait = false
    for event in world.idleEventOrder {
      if event.prepared {
        prepared[event.cpu] = true
      } else {
        sawWait = true
        XCTAssertEqual(prepared[event.cpu], true)
        prepared[event.cpu] = false
      }
    }
    XCTAssertTrue(sawWait)
  }

  /// Section 12.8: with every processor busy, threads waiting behind one
  /// processor's thread are moved to a processor with fewer, by the
  /// scheduler's own periodic pass.
  func testPeriodicBalancingEvensBusyProcessors() {
    let world = HostWorld(cpus: 2)
    let stopped = Mutex<Set<UInt64>>([])
    let ended = Mutex<Set<UInt64>>([])
    let result = Mutex<(uneven: Bool, evened: Bool, moves: UInt64)>((false, false, 0))
    world.boot { world in
      let scheduler = world.scheduler!
      for thread in 2...6 as ClosedRange<UInt64> {
        world.spawn(thread, qos: SchedClass.interactive) { world in
          _ = world.spin { stopped.withLock { $0.contains(thread) } }
          ended.withLock { _ = $0.insert(thread) }
        }
      }
      func residents(_ cpu: Int) -> [UInt64] {
        let over = ended.withLock { $0 }
        return (1...6).filter { !over.contains($0) && scheduler.resident(of: $0) == cpu }
      }
      // Six threads settle three to a processor.
      _ = world.spin { residents(0).count == 3 && residents(1).count == 3 }
      // Two of the other processor's threads end: it keeps one, this one
      // has three, and no processor is idle.
      let here = scheduler.resident(of: 1)!
      let before = scheduler.clusterCounts(of: 0)!.balanceMoves
      let leaving = residents(1 - here).prefix(2)
      stopped.withLock { $0.formUnion(leaving) }
      let gone = world.spin { ended.withLock { $0.isSuperset(of: leaving) } }
      let evened = world.spin { residents(0).count == 2 && residents(1).count == 2 }
      result.withLock {
        $0 = (gone, evened, scheduler.clusterCounts(of: 0)!.balanceMoves - before)
      }
      stopped.withLock { $0.formUnion(1...6) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.uneven)
    XCTAssertTrue(seen.evened)
    XCTAssertGreaterThan(seen.moves, 0)
  }

  /// Fixed-machine boot composition is itself the frequency driver's
  /// arrival evidence. Activation before the scheduler is published arms the
  /// first governed pass without any later `reviewFrequency` call, and the
  /// first running processor carries it exactly like a driver-triggered
  /// review would.
  func testBootActivationArmsFrequencyWithoutDriverReview() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 2,
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000, energy: 3),
      ],
      activateFrequencyAtBoot: true)
    let result = Mutex<(passRan: Bool, requestedHigh: Bool)>((false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      let ran = world.spin {
        (scheduler.clusterCounts(of: 0)?.frequencyPasses ?? 0) > 0
      }
      result.withLock {
        $0 = (ran, world.frequencyRequests.contains { $0.cluster == 0 && $0.hz == high })
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.passRan)
    XCTAssertTrue(seen.requestedHigh)
  }

  /// Section 12.7 rule 1: the cluster's hardware is asked for the point
  /// its load needs, under the thermal ceiling, and a cluster whose
  /// processors each run one thread is then left alone.
  func testClusterFrequencyFollowsLoadAndCeilingThenRests() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 2,
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000, energy: 3),
      ])
    let stop = Atomic<Bool>(false)
    let result = Mutex<(raised: Bool, rested: Bool, capped: Bool, quietInterrupts: UInt64)>(
      (false, false, false, .max))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.interactive) { world in
        _ = world.spin { stop.load(ordering: .relaxed) }
      }
      XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
      XCTAssertFalse(scheduler.reviewFrequency(clusterOf: 2))
      // Two processors, two threads that never stop: the highest point.
      let raised = world.spin { world.frequencyRequests.last?.hz == high }
      // Then nothing changes, and the passes end.
      var passes = scheduler.clusterCounts(of: 0)!.passes
      var interrupts = world.timerInterrupts
      var quiet: UInt64 = .max
      let rested = world.spin {
        let from = scheduler.monotonic()
        while scheduler.monotonic() < from + 100 * millisecond { world.poll() }
        let now = scheduler.clusterCounts(of: 0)!.passes
        let taken = world.timerInterrupts
        defer {
          passes = now
          interrupts = taken
        }
        quiet = taken - interrupts
        return now == passes
      }
      // Thermal policy lowers the ceiling and says so.
      world.thermalCeilingHz = low
      scheduler.reviewFrequency(clusterOf: 1)
      let capped = world.spin { world.frequencyRequests.last?.hz == low }
      result.withLock { $0 = (raised, rested, capped, quiet) }
      stop.store(true, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.raised)
    XCTAssertTrue(seen.rested)
    XCTAssertTrue(seen.capped)
    // Sections 12.7 rule 2 and 17.2 rule 3: no tick on a processor that
    // runs a single thread.
    XCTAssertEqual(seen.quietInterrupts, 0)
    XCTAssertTrue(world.frequencyRequests.allSatisfy { $0.cluster == 0 })
  }

  /// Sections 12.4 and 12.7 rule 1: work-interval demand composed by the
  /// platform is an independent frequency floor even when measured load and
  /// QoS boost do not ask for the high point.
  func testWorkIntervalDemandRaisesFrequencyWithoutLoad() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 1,
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000, energy: 3),
      ])
    let raised = Mutex<Bool>(false)
    world.boot { world in
      let scheduler = world.scheduler!
      world.workIntervalDemandPpb = 1_000_000_000
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      raised.withLock { $0 = world.spin { world.frequencyRequests.last?.hz == high } }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    XCTAssertTrue(raised.withLock { $0 })
  }

  /// Section 26.4 with section 12.1: the kernel scheduler's thermal reaction
  /// caps frequency and then installs the cluster's class runtime policy in
  /// one operation. Invalid input changes nothing.
  func testThermalReactionCapsFrequencyAndInstallsClassPolicy() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 2,
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000, energy: 3),
      ])
    let stop = Atomic<Bool>(false)
    let result = Mutex<(capped: Bool, complete: Bool, invalidUnchanged: Bool, unknownRefused: Bool)>(
      (false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      world.spawn(2, qos: SchedClass.interactive) { world in
        _ = world.spin { stop.load(ordering: .relaxed) }
      }
      XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
      XCTAssertTrue(world.spin { world.frequencyRequests.last?.hz == high })
      world.thermalCeilingHz = low
      let policy = ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0)
      guard let step = scheduler.applyThermalReaction(cluster: 0, policy: policy) else {
        return XCTFail("thermal reaction refused a valid cluster")
      }
      let capped = world.frequencyRequests.last?.hz == low
      // A synchronous accepted write is exact frequency evidence before the
      // reaction can resume execution, not on some later unrelated pass.
      let synchronousBoundary = world.exactFrequencyWrites.contains { $0.cpu == 0 && $0.hz == low }
      let requests = world.frequencyRequests.count
      let invalid = scheduler.applyThermalReaction(
        cluster: 0, policy: ThermalThrottlePolicy(windowNS: 0, backgroundCapPpb: 0))
      let unknown = scheduler.applyThermalReaction(cluster: 1, policy: policy)
      result.withLock {
        $0 = (
          capped && synchronousBoundary, step.throttle.complete,
          invalid == nil && world.frequencyRequests.count == requests,
          unknown == nil)
      }
      stop.store(true, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.capped)
    XCTAssertTrue(seen.complete)
    XCTAssertTrue(seen.invalidUnchanged)
    XCTAssertTrue(seen.unknownRefused)
  }

  /// Sections 12.6 and 26.4: placement headroom is not a static platform
  /// boolean. It appears only after frequency hardware has accepted an
  /// in-force point inside an unconstrained ceiling, disappears with a
  /// lowered ceiling or an active class cap, and remains conjunctive with
  /// the platform's independent thermal evidence.
  func testThermalPlacementHeadroomRequiresFrequencyEnforcementEvidence() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 1,
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000, energy: 3),
      ])
    let result = Mutex<(
      enforced: Bool, constrained: Bool, recovered: Bool, capped: Bool,
      platformEvidence: Bool
    )>((false, false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertEqual(scheduler.processorEnvironment(0)?.thermalHeadroom, false)
      precondition(scheduler.setThermalHeadroom(0, true))
      XCTAssertEqual(scheduler.processorEnvironment(0)?.thermalHeadroom, false)
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      let enforced = world.spin {
        scheduler.processorEnvironment(0)?.thermalHeadroom == true
      }

      world.thermalCeilingHz = low
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      let constrained = scheduler.processorEnvironment(0)?.thermalHeadroom == false

      world.thermalCeilingHz = .max
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      let recovered = scheduler.processorEnvironment(0)?.thermalHeadroom == true

      let policy = ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0)
      XCTAssertNotNil(scheduler.applyThermalReaction(cluster: 0, policy: policy))
      let capped = scheduler.processorEnvironment(0)?.thermalHeadroom == false
      XCTAssertNotNil(scheduler.applyThermalReaction(cluster: 0, policy: nil))

      precondition(scheduler.setThermalHeadroom(0, false))
      let platformWithheld = scheduler.processorEnvironment(0)?.thermalHeadroom == false
      precondition(scheduler.setThermalHeadroom(0, true))
      let platformRestored = scheduler.processorEnvironment(0)?.thermalHeadroom == true
      result.withLock {
        $0 = (enforced, constrained, recovered, capped, platformWithheld && platformRestored)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.enforced)
    XCTAssertTrue(seen.constrained)
    XCTAssertTrue(seen.recovered)
    XCTAssertTrue(seen.capped)
    XCTAssertTrue(seen.platformEvidence)
  }

  /// The power composition's propagation table programs frequency before it
  /// calls the scheduler. The scheduler half therefore installs exactly the
  /// propagated class caps and headroom evidence without selecting frequency
  /// again, applies it to every member CPU, and keeps it conjunctive with a
  /// processor's independent platform evidence.
  func testPropagatedThermalDecisionInstallsOnlyTheSchedulerHalf() {
    let world = HostWorld(cpus: 2, frequencyPoints: pressureTestPoints())
    let seen = Mutex<(
      applied: Bool, constrained: Bool, recovered: Bool,
      platformEvidence: Bool, invalidUnchanged: Bool, unknownRefused: Bool,
      frequencyUntouched: Bool
    )>((false, false, false, false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      let before = world.frequencyRequests.count
      let policy = ThermalThrottlePolicy(
        windowNS: 1_000_000, backgroundCapPpb: 250_000_000,
        utilityCapPpb: 500_000_000)
      let applied = scheduler.enforcePropagatedThermalDecision(
        cluster: 0, throttle: policy, thermalHeadroom: false)
      let constrained = scheduler.processorEnvironment(0)?.thermalHeadroom == false
        && scheduler.processorEnvironment(1)?.thermalHeadroom == false

      let recoveredStep = scheduler.enforcePropagatedThermalDecision(
        cluster: 0, throttle: nil, thermalHeadroom: true)
      let recovered = recoveredStep?.complete == true
        && scheduler.processorEnvironment(0)?.thermalHeadroom == true
        && scheduler.processorEnvironment(1)?.thermalHeadroom == true

      precondition(scheduler.setThermalHeadroom(0, false))
      let withheld = scheduler.processorEnvironment(0)?.thermalHeadroom == false
        && scheduler.processorEnvironment(1)?.thermalHeadroom == true
      precondition(scheduler.setThermalHeadroom(0, true))
      let restored = scheduler.processorEnvironment(0)?.thermalHeadroom == true

      let invalid = scheduler.enforcePropagatedThermalDecision(
        cluster: 0,
        throttle: ThermalThrottlePolicy(windowNS: 0, backgroundCapPpb: 0),
        thermalHeadroom: false)
      let unknown = scheduler.enforcePropagatedThermalDecision(
        cluster: 1, throttle: policy, thermalHeadroom: false)
      let frequencyUntouched = world.frequencyRequests.count == before
      seen.withLock {
        $0 = (
          applied: applied?.complete == true,
          constrained: constrained,
          recovered: recovered,
          platformEvidence: withheld && restored,
          invalidUnchanged: invalid == nil
            && scheduler.processorEnvironment(0)?.thermalHeadroom == true,
          unknownRefused: unknown == nil,
          frequencyUntouched: frequencyUntouched
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.applied)
    XCTAssertTrue(result.constrained)
    XCTAssertTrue(result.recovered)
    XCTAssertTrue(result.platformEvidence)
    XCTAssertTrue(result.invalidUnchanged)
    XCTAssertTrue(result.unknownRefused)
    XCTAssertTrue(result.frequencyUntouched)
  }

  /// Once a propagated decision owns a cluster's thermal enforcement, an
  /// ordinary periodic frequency pass must not turn its scheduler-local
  /// accepted request into contradictory placement evidence before the
  /// propagation owner refreshes that evidence. Here frequency hardware does
  /// accept a point, yet the negative propagated answer remains in force
  /// until a newer positive decision replaces it.
  func testPropagatedThermalHeadroomSurvivesOrdinaryFrequencyPasses() {
    let world = HostWorld(
      cpus: 1, policy: KernelSchedulerPolicy(clusterPeriodNS: 100_000),
      frequencyPoints: pressureTestPoints())
    let seen = Mutex<(requested: Bool, stayedConstrained: Bool, recovered: Bool)>(
      (false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      XCTAssertNotNil(
        scheduler.enforcePropagatedThermalDecision(
          cluster: 0, throttle: nil, thermalHeadroom: false))
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      let requested = world.spin(seconds: 5) { !world.frequencyRequests.isEmpty }
      let stayedConstrained = requested
        && scheduler.processorEnvironment(0)?.thermalHeadroom == false
      XCTAssertNotNil(
        scheduler.enforcePropagatedThermalDecision(
          cluster: 0, throttle: nil, thermalHeadroom: true))
      let recovered = scheduler.processorEnvironment(0)?.thermalHeadroom == true
      seen.withLock {
        $0 = (requested: requested, stayedConstrained: stayedConstrained, recovered: recovered)
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.requested)
    XCTAssertTrue(result.stayedConstrained)
    XCTAssertTrue(result.recovered)
  }

  /// Section 26.4 in the kernel composition: when frequency hardware gives
  /// no positive enforcement evidence, a pressure report escalates through
  /// the ladder inside one serialized reaction, asking again at every lower
  /// frequency ceiling before installing the final rung's class caps. The
  /// measured pressure remains Fair even though enforcement reaches Critical.
  func testThermalPressureEscalatesThroughLowerFrequencyCeilingsOnRefusal() {
    let world = HostWorld(cpus: 1, frequencyPoints: pressureTestPoints())
    let seen = Mutex<(
      escalated: Bool, finalCritical: Bool, evidenceAbsent: Bool,
      criticalCaps: Bool, requests: Bool, recovered: Bool
    )>((false, false, false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      guard let ladder = pressureTestLadder() else {
        world.done.signal()
        return
      }
      world.workIntervalDemandPpb = 1_000_000_000
      world.frequencyHardwareRefusing = true
      let before = world.frequencyRequests.count
      let refused = scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 1_000_000)
      // A refused final request arms the ordinary retry pass. Only the first
      // three writes belong to this serialized escalation; a later retry is
      // hardware recovery evidence, not another rung of the same report.
      let requests = Array(world.frequencyRequests.dropFirst(before).prefix(3)).map { $0.hz }

      world.frequencyHardwareRefusing = false
      let recovered = scheduler.applyThermalPressure(
        cluster: 0, pressure: .nominal, ladder: ladder, throttleWindowNS: 1_000_000)

      seen.withLock {
        $0 = (
          escalated: refused?.reaction.escalated == true,
          finalCritical: refused?.reaction.measuredLevel == .fair
            && refused?.reaction.level == .critical,
          evidenceAbsent: refused?.reaction.frequencyEnforced == false
            && refused?.frequency.outcome == .refused,
          criticalCaps: refused?.reaction.throttlePolicy?.initiatedCapPpb != nil,
          requests: requests == [1_000_000_000, 1_000_000_000, 500_000_000],
          recovered: recovered?.reaction.level == .nominal
            && recovered?.reaction.frequencyEnforced == true
            && recovered?.reaction.throttlePolicy == nil
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.escalated)
    XCTAssertTrue(result.finalCritical)
    XCTAssertTrue(result.evidenceAbsent)
    XCTAssertTrue(result.criticalCaps)
    XCTAssertTrue(result.requests)
    XCTAssertTrue(result.recovered)
  }

  /// The platform's independent dynamic ceiling is intersected with the
  /// ladder ceiling. When it is lower and accepted frequency evidence is in
  /// force, the ladder rung itself is enforced and no spurious escalation or
  /// class restriction follows.
  func testThermalPressureIntersectsThePlatformCeilingWithoutEscalating() {
    let world = HostWorld(
      cpus: 1, policy: KernelSchedulerPolicy(clusterPeriodNS: 1_000_000),
      frequencyPoints: pressureTestPoints())
    let seen = Mutex<(
      levelFair: Bool, ceiling: Bool, enforced: Bool, noEscalation: Bool,
      frequency: Bool, headroomAbsent: Bool, persistentCeiling: Bool
    )>((false, false, false, false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      guard let ladder = pressureTestLadder() else {
        world.done.signal()
        return
      }
      world.workIntervalDemandPpb = 1_000_000_000
      world.thermalCeilingHz = 500_000_000
      let step = scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 1_000_000)

      // Removing the platform ceiling must not remove the pressure
      // reaction. With maximum work-interval demand, an unconstrained pass
      // would choose 2 GHz; the persistent Fair ceiling instead admits at
      // most the 1 GHz operating point.
      let beforeReview = world.frequencyRequests.count
      world.thermalCeilingHz = .max
      precondition(scheduler.reviewFrequency(clusterOf: 0))
      let persistent = world.spin(seconds: 5) {
        world.frequencyRequests.dropFirst(beforeReview).contains { $0.hz == 1_000_000_000 }
      }
      let afterReview = Array(world.frequencyRequests.dropFirst(beforeReview)).map { $0.hz }

      seen.withLock {
        $0 = (
          levelFair: step?.reaction.level == .fair
            && step?.reaction.measuredLevel == .fair,
          ceiling: step?.reaction.frequencyCeilingHz == 1_600_000_000
            && step?.effectiveFrequencyCeilingHz == 500_000_000,
          enforced: step?.reaction.frequencyEnforced == true,
          noEscalation: step?.reaction.escalated == false,
          frequency: step?.frequency.point == 0,
          headroomAbsent: scheduler.processorEnvironment(0)?.thermalHeadroom == false,
          persistentCeiling: persistent && !afterReview.contains(2_000_000_000)
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.levelFair)
    XCTAssertTrue(result.ceiling)
    XCTAssertTrue(result.enforced)
    XCTAssertTrue(result.noEscalation)
    XCTAssertTrue(result.frequency)
    XCTAssertTrue(result.headroomAbsent)
    XCTAssertTrue(result.persistentCeiling)
  }

  /// Wake-energy placement evaluates the same ceiling the persistent thermal
  /// reaction enforces. Without the ceiling bridge, frequency would be capped
  /// at the Fair rung while exact normalized wake cost evidence still used the
  /// platform's unconstrained ceiling.
  func testThermalPressureCeilingReachesWakeEnergyEvaluation() {
    let world = HostWorld(
      cpus: 1, policy: KernelSchedulerPolicy(clusterPeriodNS: 100_000),
      frequencyPoints: pressureTestPoints())
    let seen = Mutex<(step: Bool, woke: Bool, ceilings: [UInt64])>((false, false, []))
    world.boot { world in
      let scheduler = world.scheduler!
      guard let ladder = pressureTestLadder(),
        world.spawnSuspended(2, qos: SchedClass.normal, { _ in })
      else {
        world.done.signal()
        return
      }
      world.workIntervalDemandPpb = 1_000_000_000
      let step = scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 1_000_000)
      let beforeWake = world.wakeEnergyCeilings.count
      let woke = scheduler.wake(2)
      seen.withLock {
        $0 = (
          step: step?.reaction.level == .fair
            && step?.reaction.frequencyCeilingHz == 1_600_000_000,
          woke: woke,
          ceilings: Array(world.wakeEnergyCeilings.dropFirst(beforeWake))
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.step)
    XCTAssertTrue(result.woke)
    XCTAssertFalse(result.ceilings.isEmpty)
    XCTAssertTrue(result.ceilings.allSatisfy { $0 == 1_600_000_000 })
  }

  /// A frequency acceptance whose effective instant is still in the future is
  /// not positive enforcement evidence yet. The thermal reaction therefore
  /// leaves the ordinary cluster pass armed, and the pass remains armed across
  /// a held request until the transition is in force and thermal placement
  /// headroom can be republished from positive evidence.
  func testThermalPressureRevisitsAFutureFrequencyTransitionForHeadroom() {
    let world = HostWorld(
      cpus: 1, policy: KernelSchedulerPolicy(clusterPeriodNS: 100_000),
      frequencyPoints: pressureTestPoints())
    let seen = Mutex<(
      requested: Bool, initiallyAbsent: Bool, recovered: Bool, fastest: Bool
    )>((false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      guard let ladder = pressureTestLadder() else {
        world.done.signal()
        return
      }
      world.workIntervalDemandPpb = 1_000_000_000
      world.frequencyTransitionLatencyNS = 250_000
      let step = scheduler.applyThermalPressure(
        cluster: 0, pressure: .nominal, ladder: ladder, throttleWindowNS: 1_000_000)
      let initiallyAbsent = step?.reaction.frequencyEnforced == false
        && scheduler.processorEnvironment(0)?.thermalHeadroom == false
      let requestedFastest = step.map {
        if case .requested = $0.frequency.outcome {
          return $0.frequency.point == pressureTestPoints().count - 1
        }
        return false
      } ?? false
      let recovered = world.spin(seconds: 5) {
        scheduler.processorEnvironment(0)?.thermalHeadroom == true
      }

      seen.withLock {
        $0 = (
          requested: requestedFastest,
          initiallyAbsent: initiallyAbsent,
          recovered: recovered,
          fastest: world.frequencyRequests.contains { $0.hz == 2_000_000_000 }
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.requested)
    XCTAssertTrue(result.initiallyAbsent)
    XCTAssertTrue(result.recovered)
    XCTAssertTrue(result.fastest)
  }

  /// Late positive frequency evidence lifts only the temporary escalation,
  /// not the measured pressure. Here the Fair frequency request and the
  /// Critical fallback are both asynchronous: the first reaction must enforce
  /// Critical work restrictions, but once the fallback point is in force it is
  /// certified below the Fair ceiling. The next ordinary pass therefore
  /// restores Fair enforcement and may raise frequency inside that ceiling.
  func testLateFrequencyEvidenceLiftsThermalPressureEscalation() {
    let world = HostWorld(
      cpus: 1, policy: KernelSchedulerPolicy(clusterPeriodNS: 100_000),
      frequencyPoints: pressureTestPoints())
    let seen = Mutex<(
      escalated: Bool, criticalCaps: Bool, initialRequests: Bool,
      recoveredFrequency: Bool, recoveredEnforcement: Bool, noOvershoot: Bool
    )>((false, false, false, false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      guard let ladder = pressureTestLadder() else {
        world.done.signal()
        return
      }
      world.workIntervalDemandPpb = 1_000_000_000
      world.frequencyTransitionLatencyNS = 250_000
      let step = scheduler.applyThermalPressure(
        cluster: 0, pressure: .fair, ladder: ladder, throttleWindowNS: 1_000_000)
      let initialRequests = world.frequencyRequests.map { $0.hz }
      let recoveredFrequency = world.spin(seconds: 5) {
        scheduler.clusterCounts(of: 0)?.thermalEnforcementLevel == .fair
          && world.frequencyRequests.filter { $0.hz == 1_000_000_000 }.count >= 2
      }
      let recoveredEnforcement = scheduler.clusterCounts(of: 0)?.thermalEnforcementLevel == .fair
        && scheduler.clusterCounts(of: 0)?.thermalMeasuredLevel == .fair
      let requests = world.frequencyRequests.map { $0.hz }

      seen.withLock {
        $0 = (
          escalated: step?.reaction.measuredLevel == .fair
            && step?.reaction.level == .critical
            && step?.reaction.escalated == true
            && step?.reaction.frequencyEnforced == false,
          criticalCaps: step?.reaction.throttlePolicy?.initiatedCapPpb != nil,
          initialRequests: initialRequests == [1_000_000_000, 500_000_000],
          recoveredFrequency: recoveredFrequency,
          recoveredEnforcement: recoveredEnforcement,
          noOvershoot: !requests.contains(2_000_000_000)
        )
      }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.escalated)
    XCTAssertTrue(result.criticalCaps)
    XCTAssertTrue(result.initialRequests)
    XCTAssertTrue(result.recoveredFrequency)
    XCTAssertTrue(result.recoveredEnforcement)
    XCTAssertTrue(result.noOvershoot)
  }

  /// Compact cluster identifiers need not appear in numeric processor order:
  /// composition still addresses each cluster by its identifier, so thermal
  /// policy reaches the cluster it names rather than the order in which the
  /// first processors happened to appear.
  func testShuffledCompactClustersAddressThermalReactionsByIdentifier() {
    let world = HostWorld(cpus: 4, clusters: [1, 0, 1, 0])
    let seen = Mutex<(ids: Bool, reactions: Bool, unknownRefused: Bool)>((
      false, false, false))
    world.boot { world in
      let scheduler = world.scheduler!
      let ids = scheduler.clusterCounts(of: 0)?.id == 1
        && scheduler.clusterCounts(of: 1)?.id == 0
        && scheduler.clusterCounts(of: 2)?.id == 1
        && scheduler.clusterCounts(of: 3)?.id == 0
      let reactions = scheduler.applyThermalReaction(cluster: 1, policy: nil) != nil
        && scheduler.applyThermalReaction(cluster: 0, policy: nil) != nil
      let unknownRefused = scheduler.applyThermalReaction(cluster: 2, policy: nil) == nil
      seen.withLock { $0 = (ids, reactions, unknownRefused) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let result = seen.withLock { $0 }
    XCTAssertTrue(result.ids, "cluster records are addressed by compact identifier, not first-CPU order")
    XCTAssertTrue(result.reactions, "both shuffled compact clusters accept thermal policy")
    XCTAssertTrue(result.unknownRefused, "an identifier outside the compact population is refused")
  }

  /// Section 12.9: sleepers due together are woken a bounded number to an
  /// interrupt, and all of them are woken.
  func testSleepersDueTogetherAreAllWokenInBoundedInterrupts() {
    let sleepers: UInt64 = 24
    let batch = 4
    let world = HostWorld(cpus: 1, policy: KernelSchedulerPolicy(timerBatch: batch))
    let woken = Atomic<Int>(0)
    let started = Atomic<Int>(0)
    let prepared = Atomic<Int>(0)
    let sharedDeadline = Atomic<UInt64>(0)
    let result = Mutex<(all: Bool, interrupts: UInt64)>((false, 0))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      for thread in 2...(sleepers + 1) {
        world.spawn(thread, qos: SchedClass.normal) { world in
          started.add(1, ordering: .relaxed)
          var deadline = sharedDeadline.load(ordering: .relaxed)
          while deadline == 0 {
            world.poll()
            deadline = sharedDeadline.load(ordering: .relaxed)
          }
          prepared.add(1, ordering: .relaxed)
          let end = world.scheduler.sleep(until: deadline, tolerance: .strict)
          if end == .deadline, world.scheduler.monotonic() >= deadline {
            woken.add(1, ordering: .relaxed)
          }
        }
      }
      // Do not name the common wake until every host thread exists: on a
      // loaded host, thread creation itself can otherwise pass the deadline
      // and count work the timer never carried. Then wait for positive
      // programming evidence from every arm, not for a wall-clock grace
      // period that host scheduling can always make too short.
      precondition(world.spin { started.load(ordering: .relaxed) == Int(sleepers) })
      let programsBefore = world.timerDeadlinePrograms
      let deadline = scheduler.monotonic() + 300 * millisecond
      sharedDeadline.store(deadline, ordering: .relaxed)
      precondition(world.spin {
        prepared.load(ordering: .relaxed) == Int(sleepers)
          && world.timerDeadlinePrograms - programsBefore >= sleepers
      })
      let before = world.timerInterrupts
      _ = scheduler.sleep(until: deadline + 100 * millisecond, tolerance: .strict)
      let all = world.spin { woken.load(ordering: .relaxed) == Int(sleepers) }
      result.withLock { $0 = (all, world.timerInterrupts - before) }
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    XCTAssertTrue(seen.all)
    // One interrupt wakes at most `batch` of them.
    XCTAssertGreaterThanOrEqual(seen.interrupts, sleepers / UInt64(batch))
  }

  /// Sections 12.6 rule 2 and 12.7 rule 1 on a heterogeneous machine: a
  /// Background thread runs only on the efficiency cores, however the
  /// machine is balanced and however long it runs, and only that cluster's
  /// frequency follows the load.
  func testBackgroundLoadStaysOnTheEfficiencyClusterAndRaisesOnlyItsFrequency() {
    let low: UInt64 = 1_000_000_000
    let high: UInt64 = 2_000_000_000
    let world = HostWorld(
      cpus: 4, clusters: [0, 0, 1, 1],
      frequencyPoints: [
        FrequencyPoint(hz: low, capacity: 600_000_000, energy: 1),
        FrequencyPoint(hz: high, capacity: 1_000_000_000, energy: 3),
      ],
      efficiencies: [false, false, true, true])
    let stop = Atomic<Bool>(false)
    let firstMask = Atomic<UInt64>(0)
    let secondMask = Atomic<UInt64>(0)
    let result = Mutex<(raised: Bool, performanceHigh: Bool, first: UInt64, second: UInt64)>(
      (false, true, 0, 0))
    world.boot { [millisecond] world in
      let scheduler = world.scheduler!
      // Each Background thread records every processor it ever runs on.
      world.spawn(2, qos: SchedClass.background) { world in
        while !stop.load(ordering: .relaxed) {
          let cpu = HostContext.current.cpu
          while true {
            let seen = firstMask.load(ordering: .relaxed)
            if seen & (1 << cpu) != 0 { break }
            if firstMask.compareExchange(
              expected: seen, desired: seen | (1 << cpu), ordering: .relaxed
            ).exchanged { break }
          }
          world.poll()
        }
      }
      world.spawn(3, qos: SchedClass.background) { world in
        while !stop.load(ordering: .relaxed) {
          let cpu = HostContext.current.cpu
          while true {
            let seen = secondMask.load(ordering: .relaxed)
            if seen & (1 << cpu) != 0 { break }
            if secondMask.compareExchange(
              expected: seen, desired: seen | (1 << cpu), ordering: .relaxed
            ).exchanged { break }
          }
          world.poll()
        }
      }
      // The frequency drivers of both clusters have arrived: governance of
      // each starts, as a composition starts it, independently.
      XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
      XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 2))
      // Frequency passes run every cluster period; the load ramps up over
      // the first of them. Nothing but the two Background threads computes.
      _ = scheduler.sleep(until: scheduler.monotonic() + 400 * millisecond, tolerance: .strict)
      let requests = world.frequencyRequests
      result.withLock {
        $0 = (
          requests.contains { $0.cluster == 1 && $0.hz == high },
          requests.contains { $0.cluster == 0 && $0.hz == high },
          firstMask.load(ordering: .relaxed), secondMask.load(ordering: .relaxed))
      }
      stop.store(true, ordering: .relaxed)
      world.done.signal()
    }
    XCTAssertTrue(world.finish())
    let seen = result.withLock { $0 }
    // Both threads ran, and neither ever ran on a performance processor.
    XCTAssertEqual(seen.first & 0b11, 0)
    XCTAssertEqual(seen.second & 0b11, 0)
    XCTAssertNotEqual(seen.first & 0b1100, 0)
    XCTAssertNotEqual(seen.second & 0b1100, 0)
    // The efficiency cluster alone was raised to its fastest point.
    XCTAssertTrue(seen.raised)
    XCTAssertFalse(seen.performanceHigh)
  }
}
