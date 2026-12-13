import Foundation
import TarwinSched
@testable import TarwinSchedKernel
import TarwinTime
import XCTest

// The scheduler's operations at the thread limit of a process (section 32:
// 65,536 threads), on four processors. One host thread plays every context:
// a register switch only records which thread the processor is on, and a
// reschedule interrupt is taken by running the processor's interrupt work
// in turn, so what is measured is the scheduler's own work.

struct FlatState {
  var cpu = 0
  var now: UInt64 = 0
  var pending: [Bool] = []
  /// Processors whose pending bit was set and not yet drained, in interrupt
  /// order. Keeping the compact list is what lets a scale test drain exact
  /// interrupt work without scanning every processor of a maximum-size machine.
  var pendingOrder: [Int] = []
  /// Exact accepted-frequency evidence waiting for each processor's next
  /// serialized pass. Real coordinated hardware has a bounded small queue;
  /// the benchmark drains its full width beside a maximum-size scheduler.
  var pendingFrequencyWrites: [[UInt64]] = []
  var frequencyWritesForwarded = 0
  var records: UnsafeMutablePointer<KernelSchedulerThread>?
  var threadLimit = 0
  var scheduler: KernelScheduler<FlatPlatform>?
  var draining = false
  var points: UnsafeMutableBufferPointer<FrequencyPoint>?
  var frequencyRequests = 0
  var frequencyRequestLog: [(cluster: UInt32, hz: UInt64)] = []
  var cpuClusters: [UInt32] = []
  var workIntervalMembers: Set<UInt64> = []
  var workIntervalDemandPpb: UInt32 = 0
  var programWakes = 0
  var publishWakes = 0
  /// Positive owner evidence supplied by direct-comparator test platforms.
  /// Evacuation and cancellation tests can withdraw it to prove mutation is
  /// refused before the queue changes.
  var sleepTimerQueueOwnershipValid = true
  /// Per-processor section 12.11 meters, plus one aggregate at index `cpus`.
  var targetMeterWords: UnsafeMutablePointer<UInt64>?
  var targetMeterHandles: UnsafeMutablePointer<SchedulerTargetMeter>?
}

enum FlatPlatform: KernelSchedulerPlatform {
  typealias Machine = HostMachine
  // Used by one test at a time, on the thread that runs it.
  nonisolated(unsafe) static var state = FlatState()

  static func counterTicks() -> UInt64 {
    state.now += 50
    return state.now
  }
  static func maskInterrupts() -> UInt64 { 1 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { state.cpu }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }

  static func sleepTimerQueueMutationOwned(on cpu: Int, queue: borrowing OneShotTimers) -> Bool {
    state.sleepTimerQueueOwnershipValid
      && queue.queueIdentity == kernelSchedulerSleepQueueIdentity(on: cpu)
      && queue.timerDomain == .monotonic && !queue.acceptsWakeSources
  }

  private static func directWakeResult(
    _ schedulerWake: SchedulerWakeProgramming
  ) -> KernelSchedulerWakeResult {
    switch schedulerWake {
    case .none: return .programmed(nil)
    case .atMonotonic(let deadline): return .programmed(deadline)
    case .unavailable: return .unavailable
    }
  }

  static func programWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    state.programWakes += 1
    return directWakeResult(schedulerWake.combined)
  }

  static func publishWake(
    on cpu: Int, schedulerWake: KernelSchedulerWakeSources, at now: SystemTime
  ) -> KernelSchedulerWakeResult {
    state.publishWakes += 1
    return directWakeResult(schedulerWake.combined)
  }

  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool {
    if !state.pending[cpu] { state.pendingOrder.append(cpu) }
    state.pending[cpu] = true
    return true
  }
  static func spinHint() { drain() }
  static func waitForInterrupt() {}
  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread >= 1, thread <= UInt64(state.threadLimit), let records = state.records else {
      return nil
    }
    return records + Int(thread)
  }
  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: 0, demand: 0, jobUsedPpb: 0, jobLimitPpb: 4_000_000_000,
      entitled: true)
  }
  static func frequencyDomain(cluster: UInt32) -> KernelFrequencyDomain? {
    guard let points = state.points else { return nil }
    return KernelFrequencyDomain(
      points: UnsafeBufferPointer(points),
      boost: FrequencyBoostPolicy(
        background: 0, utility: 0, normal: 0, initiated: 0, interactive: 0, deadline: 0)!)
  }
  static func workIntervalDemandPpb(cluster: UInt32, at now: UInt64) -> UInt32 {
    guard state.workIntervalDemandPpb != 0, !state.workIntervalMembers.isEmpty,
      let records = state.records
    else { return 0 }
    for thread in state.workIntervalMembers {
      guard thread >= 1, thread <= UInt64(state.threadLimit) else { continue }
      let resident = unsafe records.advanced(by: Int(thread)).pointee.resident
      guard resident >= 0, resident < state.cpuClusters.count,
        state.cpuClusters[resident] == cluster
      else { continue }
      return state.workIntervalDemandPpb
    }
    return 0
  }

  static func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    state.frequencyRequests += 1
    state.frequencyRequestLog.append((cluster: cluster, hz: hz))
    return now
  }

  static func applyPendingFrequency(on cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < state.pendingFrequencyWrites.count,
      !state.pendingFrequencyWrites[cpu].isEmpty
    else { return nil }
    state.frequencyWritesForwarded += 1
    return state.pendingFrequencyWrites[cpu].removeFirst()
  }
  static func targetMeter(on cpu: Int) -> SchedulerTargetMeter? {
    guard cpu >= 0, cpu < state.pending.count, let handles = state.targetMeterHandles else {
      return nil
    }
    return (handles + cpu).pointee
  }
  static func fault(_ fault: KernelSchedulerFault) -> Never { fatalError("scheduler fault \(fault)") }

  /// Take every pending reschedule interrupt on its processor.
  static func drain() {
    guard !state.draining, let scheduler = state.scheduler else { return }
    state.draining = true
    let home = state.cpu
    var position = 0
    while position < state.pendingOrder.count {
      let cpu = state.pendingOrder[position]
      position += 1
      guard state.pending[cpu] else { continue }
      state.pending[cpu] = false
      state.cpu = cpu
      scheduler.rescheduleInterrupt()
      scheduler.interruptThreadWork()
    }
    state.pendingOrder.removeAll(keepingCapacity: true)
    state.cpu = home
    state.draining = false
  }
}

final class KernelSchedulerBenchmarks: XCTestCase {
  private let cpus = 4
  private let residents = 65_536
  private var memory: UnsafeMutableRawBufferPointer?
  private var clocks: UnsafeMutablePointer<SystemClocks>?

  /// A scheduler holding `residents` sleeping threads on processor 0.
  private func filled() -> KernelScheduler<FlatPlatform> {
    typealias Scheduler = KernelScheduler<FlatPlatform>
    let records = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: residents + 1)
    records.initialize(repeating: KernelSchedulerThread(), count: residents + 1)
    FlatPlatform.state = FlatState(
      pending: [Bool](repeating: false, count: cpus),
      pendingFrequencyWrites: [[UInt64]](repeating: [], count: cpus),
      records: records, threadLimit: residents)
    let meterWords = UnsafeMutablePointer<UInt64>.allocate(
      capacity: SchedulerTargetMeter.storageWords * (cpus + 1))
    let meterHandles = UnsafeMutablePointer<SchedulerTargetMeter>.allocate(capacity: cpus + 1)
    for cpu in 0...cpus {
      let start = meterWords + cpu * SchedulerTargetMeter.storageWords
      let storage = UnsafeMutableBufferPointer(
        start: start, count: SchedulerTargetMeter.storageWords)
      let meter = SchedulerTargetMeter(storage: storage)!
      (meterHandles + cpu).initialize(to: meter)
    }
    FlatPlatform.state.targetMeterWords = meterWords
    FlatPlatform.state.targetMeterHandles = meterHandles
    let clocks = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    clocks.initialize(to: SystemClocks(frequency: 1_000_000_000, counter: 0)!)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Scheduler.storageBytes(cpus: cpus, threadsPerCPU: residents, timerSlots: residents)!,
      alignment: 64)
    self.memory = memory
    self.clocks = clocks
    let described = [KernelSchedulerCPU](
      repeating: KernelSchedulerCPU(
        cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false), count: cpus)
    let scheduler = described.withUnsafeBufferPointer { described in
      Scheduler.compose(
        in: memory, cpus: described, clocks: UnsafePointer(clocks), threadsPerCPU: residents,
        timerSlots: residents, now: 0, machine: { _ in HostMachine() })
    }!
    FlatPlatform.state.scheduler = scheduler
    for thread in 1...UInt64(residents) {
      XCTAssertTrue(scheduler.create(thread: thread, qos: SchedClass.normal))
    }
    return scheduler
  }

  override func tearDown() {
    FlatPlatform.state.records?.deallocate()
    FlatPlatform.state.points?.deallocate()
    FlatPlatform.state.targetMeterHandles?.deallocate()
    FlatPlatform.state.targetMeterWords?.deallocate()
    FlatPlatform.state = FlatState()
    memory?.deallocate()
    clocks?.deallocate()
    memory = nil
    clocks = nil
  }

  /// A split comparator interrupt performs the same scheduler thread work as
  /// the normal path but publishes its coalesced wake; only the normal entry
  /// programs through the direct platform hook.
  func testSplitComparatorThreadWorkPublishesRatherThanPrograms() {
    let scheduler = filled()
    FlatPlatform.state.programWakes = 0
    FlatPlatform.state.publishWakes = 0

    scheduler.splitComparatorInterruptThreadWork()
    XCTAssertEqual(FlatPlatform.state.publishWakes, 1)
    XCTAssertEqual(FlatPlatform.state.programWakes, 0)

    scheduler.interruptThreadWork()
    XCTAssertEqual(FlatPlatform.state.publishWakes, 1)
    XCTAssertEqual(FlatPlatform.state.programWakes, 1)
  }


  /// Draining the bounded frequency catch-up queue is a constant-width
  /// operation even beside a maximum-size scheduler: one pass forwards every
  /// queued certified boundary and later passes find the queue empty.
  func testFrequencyBoundaryDrainBenchmarkAtThreadLimit() {
    let scheduler = filled()
    measure {
      for _ in 0..<1_024 {
        FlatPlatform.state.pendingFrequencyWrites[0] = [
          900_000_000, 1_400_000_000, 1_100_000_000, 1_800_000_000,
        ]
        XCTAssertFalse(scheduler.create(thread: UInt64(residents) + 1, qos: SchedClass.normal))
        XCTAssertTrue(FlatPlatform.state.pendingFrequencyWrites[0].isEmpty)
      }
    }
    XCTAssertEqual(FlatPlatform.state.frequencyWritesForwarded % 4, 0)
    XCTAssertGreaterThanOrEqual(FlatPlatform.state.frequencyWritesForwarded, 1_024 * 4)
  }

  /// Wake a thread onto whichever processor placement gives it, let that
  /// processor take its interrupt, and block the thread again.
  func testWakeAndBlockBenchmarkAtThreadLimit() {
    let scheduler = filled()
    var thread: UInt64 = 1
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.wake(thread))
        FlatPlatform.drain()
        XCTAssertTrue(scheduler.block(thread))
        thread = thread % UInt64(residents) + 1
      }
    }
  }

  /// Wake and block through the work-interval-aware kernel composition beside
  /// the thread limit's worth of residents. The interval branch adds a binary
  /// membership lookup and one demand evaluation to the same bounded board
  /// probe as an ordinary wake; it does not scan interval history, threads
  /// or processors.
  func testWorkIntervalWakeBenchmarkAtThreadLimit() {
    let scheduler = filled()
    let members = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    members.initialize(repeating: 0)
    defer { members.deallocate() }
    guard var interval = WorkInterval(owner: 1, referenceCapacity: 1_000, members: members)
    else { return XCTFail() }
    XCTAssertTrue(interval.join(1, by: 1))
    let start = scheduler.monotonic()
    let deadline = start + 50
    guard interval.begin(by: 1, start: start, deadline: deadline) != nil else {
      return XCTFail()
    }
    while scheduler.monotonic() <= deadline { _ = scheduler.monotonic() }
    withUnsafeMutablePointer(to: &interval) { intervalPointer in
      measure {
        for _ in 0..<1_024 {
          XCTAssertTrue(scheduler.wake(1, workInterval: intervalPointer.pointee))
          FlatPlatform.drain()
          XCTAssertTrue(scheduler.block(1))
          FlatPlatform.drain()
        }
      }
    }
  }

  /// Arm a sleep, wake the sleeper early and take its timer back, beside
  /// tens of thousands of armed sleeps.
  func testSleepAndEarlyWakeBenchmarkBesideArmedSleeps() {
    let scheduler = filled()
    // Each of these threads runs, arms a far deadline and sleeps on.
    let sleepers = 32_768
    for thread in 1...UInt64(sleepers) {
      XCTAssertTrue(scheduler.wake(thread))
      FlatPlatform.drain()
      let cpu = scheduler.resident(of: thread)!
      FlatPlatform.state.cpu = cpu
      let mask = scheduler.enter()
      let now = scheduler.time(at: FlatPlatform.counterTicks())
      // Left armed: on one host thread a sleeper would continue at once and
      // take its timer back, so the timer is armed beside the sleep.
      XCTAssertNotNil(
        scheduler.timers(cpu).pointee.arm(
          deadline: now.monotonic + 3_600_000_000_000 + thread, at: now, tolerance: .strict,
          cookie: thread))
      XCTAssertNotNil(scheduler.withRunQueue(cpu) { $0.blockRunning(now: scheduler.monotonic()) }!)
      scheduler.settle(cpu)
      scheduler.leave(mask)
    }
    FlatPlatform.state.cpu = 0
    var thread = UInt64(sleepers) + 1
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.wake(thread))
        FlatPlatform.drain()
        FlatPlatform.state.cpu = scheduler.resident(of: thread)!
        // On one host thread the sleeper continues at once, as if woken.
        XCTAssertEqual(
          scheduler.sleep(until: scheduler.monotonic() + 1_000_000_000, tolerance: .standard),
          .woken)
        thread += 1
      }
    }
  }

  /// Stop and release one thread at the user-return boundary beside the
  /// thread limit's worth of residents. Each operation touches only the
  /// resident queue and its processor's completion path.
  func testUserReturnStopBenchmarkAtThreadLimit() {
    let scheduler = filled()
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.stopAtUserReturn(1))
        XCTAssertTrue(scheduler.releaseFromUserReturnStop(1))
      }
    }
  }

  /// Create and remove a thread beside the thread limit's worth of others.
  func testCreateAndRemoveBenchmarkAtThreadLimit() {
    let scheduler = filled()
    guard case .removed = scheduler.remove(1) else { return XCTFail() }
    measure {
      for _ in 0..<1_024 {
        XCTAssertTrue(scheduler.create(thread: 1, qos: SchedClass.interactive))
        guard case .removed = scheduler.remove(1) else { return XCTFail() }
      }
    }
  }

  /// A processor's interrupt work with nothing due, beside the thread
  /// limit's worth of sleeping threads.
  func testInterruptThreadWorkBenchmarkAtThreadLimit() {
    let scheduler = filled()
    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    measure {
      for _ in 0..<4_096 {
        scheduler.timerInterrupt()
        scheduler.interruptThreadWork()
      }
    }
  }

  /// Arm a timer for each of `threads` on processor 0, all due at once, and
  /// move the clock past them.
  private func armDue(_ scheduler: KernelScheduler<FlatPlatform>, _ threads: ClosedRange<UInt64>) {
    FlatPlatform.state.cpu = 0
    let mask = scheduler.enter()
    let now = scheduler.time(at: FlatPlatform.counterTicks())
    for thread in threads {
      XCTAssertNotNil(
        scheduler.timers(0).pointee.arm(
          deadline: now.monotonic + 1_000_000, at: now, tolerance: .strict, cookie: thread))
    }
    scheduler.settle(0)
    scheduler.leave(mask)
    FlatPlatform.state.now += 2_000_000
  }

  /// One interrupt of processor 0, and how far the counter moved in it:
  /// the counter advances at each read, so this is the interrupt's work.
  private func interruptWork(_ scheduler: KernelScheduler<FlatPlatform>) -> UInt64 {
    FlatPlatform.state.cpu = 0
    let before = FlatPlatform.state.now
    scheduler.timerInterrupt()
    scheduler.interruptThreadWork()
    let work = FlatPlatform.state.now - before
    FlatPlatform.drain()
    return work
  }

  /// Section 12.9: an interrupt that finds tens of thousands of sleepers
  /// due does no more than one that finds a batch of them, and the
  /// interrupts that follow wake them all.
  func testInterruptWorkDoesNotGrowWithTheSleepersDue() {
    let scheduler = filled()
    let batch = UInt64(scheduler.policy.timerBatch)
    armDue(scheduler, 1...batch)
    let few = interruptWork(scheduler)
    XCTAssertGreaterThan(few, 0)
    let due: UInt64 = 32_768
    armDue(scheduler, (batch + 1)...(batch + due))
    var most: UInt64 = 0
    var interrupts: UInt64 = 0
    while FlatPlatform.state.scheduler!.timers(0).pointee.count != 0 {
      most = max(most, interruptWork(scheduler))
      interrupts += 1
      if interrupts > due { return XCTFail("the due sleepers are not being woken") }
    }
    XCTAssertGreaterThanOrEqual(interrupts, due / batch)
    XCTAssertLessThanOrEqual(most, 2 * few)
    // Each of them was woken: a second wake finds a runnable thread.
    for thread in [batch + 1, batch + due / 2, batch + due] {
      XCTAssertTrue(scheduler.block(thread))
    }
  }

  /// A processor's interrupt with a batch of sleepers due, beside tens of
  /// thousands more due behind them and the thread limit's worth resident.
  func testInterruptThreadWorkBenchmarkWithSleepersDue() {
    let scheduler = filled()
    armDue(scheduler, 1...UInt64(residents))
    let rounds = residents / (10 * scheduler.policy.timerBatch)
    measure {
      for _ in 0..<rounds { _ = interruptWork(scheduler) }
    }
  }

  /// A cluster's periodic pass, balancing and frequency, with threads
  /// waiting on its processors beside the thread limit's worth resident.
  func testClusterPassBenchmarkAtThreadLimit() {
    let scheduler = filled()
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 4)
    for i in 0..<4 {
      points.initializeElement(
        at: i,
        to: FrequencyPoint(hz: UInt64(i + 1) * 600_000_000, capacity: UInt32(i + 1) * 250, energy: UInt32(i + 1)))
    }
    FlatPlatform.state.points = points
    for thread in 1...64 as ClosedRange<UInt64> {
      XCTAssertTrue(scheduler.wake(thread))
      FlatPlatform.drain()
    }
    XCTAssertTrue(scheduler.reviewFrequency(clusterOf: 0))
    let before = scheduler.clusterCounts(of: 0)!
    var rounds: UInt64 = 0
    measure {
      // Few enough passes that a loaded machine's variation between runs
      // stays under what XCTest accepts in absolute terms.
      for _ in 0..<256 {
        FlatPlatform.state.now += scheduler.policy.clusterPeriodNS
        _ = interruptWork(scheduler)
        rounds += 1
      }
    }
    let after = scheduler.clusterCounts(of: 0)!
    // Threads wait on every processor: each period has its pass.
    XCTAssertEqual(after.passes - before.passes, rounds)
    XCTAssertEqual(after.frequencyPasses - before.frequencyPasses, rounds)
    XCTAssertGreaterThan(FlatPlatform.state.frequencyRequests, 0)
  }

  /// One thermal reaction beside the thread limit's worth of residents. The
  /// operation touches the cluster's four run queues and frequency governor,
  /// never the resident threads.
  func testThermalReactionBenchmarkAtThreadLimit() {
    let scheduler = filled()
    let points = UnsafeMutableBufferPointer<FrequencyPoint>.allocate(capacity: 2)
    points.initializeElement(at: 0, to: FrequencyPoint(hz: 1_000_000_000, capacity: 500, energy: 1))
    points.initializeElement(at: 1, to: FrequencyPoint(hz: 2_000_000_000, capacity: 1_000, energy: 2))
    FlatPlatform.state.points = points
    let policies = [
      ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 0),
      ThermalThrottlePolicy(windowNS: 1_000_000, backgroundCapPpb: 500_000_000),
    ]
    measure {
      for round in 0..<256 {
        XCTAssertNotNil(scheduler.applyThermalReaction(cluster: 0, policy: policies[round & 1]))
      }
    }
  }

  /// Applying and clearing one interval's boost beside the thread limit's
  /// worth of residents. The operation visits the interval's one member,
  /// never the unrelated residents or processors.
  func testWorkIntervalBoostBenchmarkAtThreadLimit() {
    let scheduler = filled()
    let members = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    members.initialize(repeating: 0)
    defer { members.deallocate() }
    guard var interval = WorkInterval(owner: 1, referenceCapacity: 100, members: members)
    else { return XCTFail() }
    XCTAssertTrue(interval.join(1, by: 1))
    let base = scheduler.monotonic()
    guard let first = interval.begin(by: 1, start: base, deadline: base + 100),
      interval.charge(1, epoch: first, from: base, to: base + 40, capacity: 100),
      interval.complete(by: 1, epoch: first, now: base + 40),
      interval.begin(by: 1, start: base + 100, deadline: base + 101) != nil
    else { return XCTFail() }
    while scheduler.monotonic() <= base + 101 { FlatPlatform.state.now += 1 }
    withUnsafeMutablePointer(to: &interval) { intervalPointer in
      measure {
        for _ in 0..<1_024 {
          let now = scheduler.monotonic()
          XCTAssertTrue(scheduler.applyWorkIntervalBoosts(intervalPointer.pointee, now: now))
          XCTAssertTrue(scheduler.clearWorkIntervalBoost(1, now: scheduler.monotonic()))
        }
      }
    }
  }

  /// A synchronous call's thread states beside the thread limit's worth of
  /// residents: a server parks as a receiver, a caller lends it its
  /// scheduling context, the server gives it back with the reply.
  func testDonationRoundTripBenchmarkAtThreadLimit() {
    let scheduler = filled()
    // One processor, so the caller wakes where the server parked.
    for cpu in 1..<cpus { XCTAssertTrue(scheduler.setOnline(cpu, false)) }
    let server: UInt64 = 1
    let caller: UInt64 = 2
    XCTAssertTrue(scheduler.wake(server))
    FlatPlatform.drain()
    measure {
      for _ in 0..<1_024 {
        var parked: BootstrapCPU.Receiver?
        XCTAssertNotNil(scheduler.direct { parked = $0.waitForService(9, now: 0) })
        XCTAssertTrue(scheduler.wake(caller))
        FlatPlatform.drain()
        guard let parked,
          let (lent, _) = scheduler.direct({ $0.call(9, waiting: parked, now: 0) { true } }),
          let lent
        else { return XCTFail() }
        XCTAssertEqual(scheduler.processor(0).pointee.onProcessor, server)
        guard let (replied, _) = scheduler.direct({ $0.reply(lent, now: 0) { true } }), replied
        else { return XCTFail() }
        XCTAssertEqual(scheduler.processor(0).pointee.onProcessor, caller)
        XCTAssertTrue(scheduler.block(caller))
        FlatPlatform.drain()
      }
    }
  }

  /// The steady state of a server that replies and waits in one operation,
  /// beside the thread limit's worth of residents: each call lends the
  /// caller's scheduling context to the parked server, and each reply gives
  /// it back and leaves the server parked for the next.
  func testReplyAndWaitRoundTripBenchmarkAtThreadLimit() {
    let scheduler = filled()
    for cpu in 1..<cpus { XCTAssertTrue(scheduler.setOnline(cpu, false)) }
    let server: UInt64 = 1
    let caller: UInt64 = 2
    XCTAssertTrue(scheduler.wake(server))
    FlatPlatform.drain()
    var parked: BootstrapCPU.Receiver?
    XCTAssertNotNil(scheduler.direct { parked = $0.waitForService(9, now: 0) })
    XCTAssertTrue(scheduler.wake(caller))
    FlatPlatform.drain()
    measure {
      for _ in 0..<1_024 {
        guard let waiting = parked,
          let (lent, _) = scheduler.direct({ $0.call(9, waiting: waiting, now: 0) { true } }),
          let lent
        else { return XCTFail() }
        XCTAssertEqual(scheduler.processor(0).pointee.onProcessor, server)
        guard
          let (ended, _) = scheduler.direct({ $0.replyAndWait(lent, now: 0) { true } }),
          case .parked(let again) = ended
        else { return XCTFail() }
        parked = again
        XCTAssertEqual(scheduler.processor(0).pointee.onProcessor, caller)
      }
    }
  }

  /// A wait begins and ends beside tens of thousands of other waits, with
  /// the class it lends applied to its owner each time.
  func testWaitPropagationBenchmarkBesideOtherWaits() {
    let scheduler = filled()
    let waits = residents / 2 - 1024
    scheduler.withPropagation { graph, own, _ in
      for waiter in 1...UInt64(waits) {
        XCTAssertNotNil(
          graph.begin(
            .mutex, waiter: waiter, owner: waiter + UInt64(residents / 2),
            waiterClass: own(waiter)!, ownerClass: own(waiter + UInt64(residents / 2))!))
      }
    }
    guard case .reclassified = scheduler.reclassify(UInt64(waits) + 1, qos: SchedClass.interactive)
    else { return XCTFail() }
    let waiter = UInt64(waits) + 1
    var owner = UInt64(residents) - 1023
    measure {
      for _ in 0..<1_024 {
        scheduler.withPropagation { graph, own, inherit in
          XCTAssertEqual(
            graph.begin(
              .mutex, waiter: waiter, owner: owner, waiterClass: own(waiter)!,
              ownerClass: own(owner)!), SchedClass.interactive)
          XCTAssertTrue(graph.forEachPropagationUpdate(from: owner, baseClass: own, body: inherit))
        }
        scheduler.withPropagation { graph, own, inherit in
          XCTAssertTrue(graph.end(.mutex, waiter: waiter, owner: owner))
          XCTAssertTrue(graph.forEachPropagationUpdate(from: owner, baseClass: own, body: inherit))
        }
        owner = owner == UInt64(residents) ? UInt64(residents) - 1023 : owner + 1
      }
    }
  }
}

extension KernelSchedulerBenchmarks {
  /// A first-use trap beside the thread limit's worth of resident threads:
  /// validation and the machine decision touch the running thread's own
  /// queue entry, not the residency population.
  func testExtendedVectorTrapBenchmarkAtThreadLimit() {
    let scheduler = filled()
    XCTAssertTrue(scheduler.wake(1))
    FlatPlatform.drain()
    FlatPlatform.state.cpu = scheduler.resident(of: 1)!
    measure {
      for _ in 0..<1_024 {
        XCTAssertEqual(scheduler.extendedVectorFirstUse(.sve, thread: 1), .refused)
      }
    }
  }

  /// The section 12.11 per-processor readout is a locked handle lookup and
  /// fixed-distribution report. It must never enumerate resident threads,
  /// even at the section 32 thread limit.
  func testTargetReportBenchmarkAtThreadLimit() {
    let scheduler = filled()
    guard let handles = FlatPlatform.state.targetMeterHandles else {
      XCTFail("target meters missing")
      return
    }
    for cpu in 0..<cpus {
      let meter = (handles + cpu).pointee
      meter.recordWake(qos: SchedClass.interactive, nanoseconds: 100 + UInt64(cpu))
      meter.recordSwitch(withinProcess: true, nanoseconds: 200 + UInt64(cpu))
    }
    var samples = UInt64(0)
    measure {
      for cpu in 0..<256 {
        if let report = scheduler.targetReport(on: cpu % cpus) {
          samples &+= report.interactiveWakeSamples
        }
      }
    }
    XCTAssertGreaterThan(samples, 0)
  }

  /// Whole-system measurement aggregation touches exactly the composed
  /// processors' fixed distributions. The resident-thread population is
  /// full here to catch an implementation that scans scheduler state instead.
  func testTargetAggregationBenchmarkAtThreadLimit() {
    let scheduler = filled()
    guard let handles = FlatPlatform.state.targetMeterHandles else {
      XCTFail("target meters missing")
      return
    }
    for cpu in 0..<cpus {
      (handles + cpu).pointee.recordSwitch(withinProcess: false, nanoseconds: 300 + UInt64(cpu))
    }
    let aggregate = (handles + cpus).pointee
    var measured = 0
    measure {
      for _ in 0..<64 {
        measured = scheduler.collectTargetMeasures(into: aggregate)
      }
    }
    XCTAssertEqual(measured, cpus)
    XCTAssertGreaterThan(aggregate.report().switchesBetweenProcesses, 0)
  }

  /// Reclassifying one live thread beside the thread limit's worth of
  /// residents touches the thread's own queue entry, its resident
  /// processor's class indices and one settle. The effective-class edge of
  /// a running thread also arms the ordinary frequency pass of its cluster.
  /// Neither path may enumerate the resident population.
  func testReclassifyBenchmarkAtThreadLimit() {
    let scheduler = filled()
    measure {
      for _ in 0..<1_024 {
        guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.utility)
        else { return XCTFail() }
        guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.normal)
        else { return XCTFail() }
      }
    }
  }

  /// A live EEVDF priority and slice mutation through the kernel composition
  /// closes consumed service under the old weight and requeues one thread on
  /// its resident processor only. Beside the thread limit's worth of
  /// residents the mutation must not enumerate other threads or rewrite
  /// their virtual-service state.
  func testSetPriorityAndSliceBenchmarkAtThreadLimit() {
    let scheduler = filled()
    measure {
      for step in 0..<1_024 {
        let priority = step % 2 == 0 ? 15 : -16
        let slice: UInt64 = step % 2 == 0 ? 1_000_000 : 20_000_000
        guard case .reclassified = scheduler.setPriorityAndSlice(
          1, priority: priority, slice: slice)
        else { return XCTFail() }
      }
    }
  }

  /// Deadline admission, ledger replacement and class release for one thread
  /// beside the thread limit's worth of residents. The ledger is per-cluster
  /// accounting over exact reservation totals; neither it nor the queue path
  /// may scan the resident population or the machine's processors beyond the
  /// cluster's own records.
  func testReclassifyDeadlineBenchmarkAtThreadLimit() {
    let scheduler = filled()
    let millisecond = UInt64(1_000_000)
    measure {
      for _ in 0..<1_024 {
        guard case .reclassified = scheduler.reclassifyDeadline(
          1, budget: millisecond, period: 10 * millisecond, deadline: 10 * millisecond)
        else { return XCTFail() }
        guard case .reclassified = scheduler.reclassify(1, qos: SchedClass.normal)
        else { return XCTFail() }
      }
    }
  }
}
