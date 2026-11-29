@testable import TarwinSched
import XCTest

/// Caller-pinned storage for an extended run queue, as the platform supplies
/// it per CPU.
final class ExtendedQueueStorage {
  let buffer: UnsafeMutableBufferPointer<SchedulerQueueSlot>

  init(_ count: Int) {
    buffer = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(capacity: count)
  }

  deinit { buffer.deallocate() }

  func queue(now: UInt64 = 0, identity: UInt64 = 1) -> BootstrapCPU {
    BootstrapCPU(now: now, identity: identity, extending: buffer)
  }
}

private struct Generator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func below(_ n: UInt64) -> UInt64 { next() % n }
}

final class RunQueueScaleTests: XCTestCase {
  private let threads = 5_000

  func testExtendedQueueHoldsItsWholeCapacityAndReusesReleasedSlots() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    let capacity = UInt64(cpu.capacity)
    XCTAssertGreaterThanOrEqual(cpu.capacity, threads)
    for id in 1...capacity {
      XCTAssertTrue(cpu.create(id: id &* 0x1_0001, qos: SchedClass.normal))
    }
    XCTAssertFalse(cpu.create(id: 7, qos: SchedClass.normal))
    for id in 1...capacity {
      XCTAssertEqual(cpu.residence(of: id &* 0x1_0001), .suspended)
    }
    // Releasing any residents makes exactly that much room again, and the
    // survivors stay findable.
    for id in stride(from: UInt64(1), through: capacity, by: 3) {
      XCTAssertTrue(cpu.remove(id &* 0x1_0001, now: 0))
    }
    var readmitted = UInt64(0)
    while cpu.create(id: 0x9000_0000 + readmitted, qos: SchedClass.utility) { readmitted += 1 }
    XCTAssertEqual(readmitted, (capacity + 2) / 3)
    for id in 1...capacity {
      XCTAssertEqual(
        cpu.residence(of: id &* 0x1_0001), id % 3 == 1 ? .absent : .suspended)
    }
    for k in 0..<readmitted {
      XCTAssertEqual(cpu.residence(of: 0x9000_0000 + k), .suspended)
    }
  }

  func testEqualThreadsEachRunOncePerRoundAtScale() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    XCTAssertEqual(Int(cpu.runnableLoad), threads)
    var now = UInt64(0)
    for _ in 0..<2 {
      var ran = Set<UInt64>()
      for _ in 0..<threads {
        ran.insert(cpu.select(now: now))
        guard let end = cpu.nextSliceEnd(now: now) else { return XCTFail() }
        XCTAssertGreaterThan(end, now)
        now = end
      }
      XCTAssertEqual(ran.count, threads)
    }
  }

  func testClassPrecedenceAndStarvationBoundHoldBehindThousandsOfThreads() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    let background = UInt64(threads + 1)
    let interactive = UInt64(threads + 2)
    XCTAssertTrue(cpu.create(id: background, qos: SchedClass.background))
    XCTAssertTrue(cpu.wake(background, now: 0))
    XCTAssertNotEqual(cpu.select(now: 0), 0)
    XCTAssertTrue(cpu.create(id: interactive, qos: SchedClass.interactive))
    XCTAssertTrue(cpu.wake(interactive, now: 10))
    XCTAssertEqual(cpu.select(now: 10), interactive)
    XCTAssertTrue(cpu.sleepRunning(now: 20))

    // Follow the queue's own timer events: the Background thread must run
    // no later than its bound after it became ready, however many Default
    // threads are queued ahead of it.
    var now = UInt64(20)
    var backgroundRanAt: UInt64?
    while backgroundRanAt == nil, now <= 2 * starvationBound(SchedClass.background) {
      if cpu.select(now: now) == background { backgroundRanAt = now; break }
      guard let end = cpu.nextSliceEnd(now: now) else { return XCTFail() }
      now = max(end, now + 1)
    }
    guard let ranAt = backgroundRanAt else { return XCTFail("background thread starved") }
    XCTAssertLessThanOrEqual(ranAt, starvationBound(SchedClass.background) + 1)
  }

  func testStoppedThreadsNeverRunAndResumeAtScale() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.interactive, slice: 1_000_000))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    for id in 1...UInt64(threads) where id % 2 == 0 {
      XCTAssertTrue(cpu.setStoppedAtUserReturn(id, stopped: true, now: 0))
    }
    var now = UInt64(0)
    var ran = Set<UInt64>()
    for _ in 0..<threads {
      let chosen = cpu.select(now: now)
      XCTAssertEqual(chosen % 2, 1)
      ran.insert(chosen)
      now += 1_000_000
    }
    XCTAssertEqual(ran.count, threads / 2)
    for id in 1...UInt64(threads) where id % 2 == 0 {
      XCTAssertTrue(cpu.setStoppedAtUserReturn(id, stopped: false, now: now))
    }
    ran.removeAll()
    for _ in 0..<threads {
      ran.insert(cpu.select(now: now))
      now += 1_000_000
    }
    XCTAssertTrue(ran.contains { $0 % 2 == 0 })
  }

  func testMigrationCandidatesAreDistinctOrderedByClassAndLeaveTheQueueIntact() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      let qos = id % 2 == 0 ? SchedClass.utility : SchedClass.normal
      XCTAssertTrue(cpu.create(id: id, qos: qos))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    let running = cpu.select(now: 0)
    var visited: [UInt64] = []
    var classes: [UInt8] = []
    XCTAssertTrue(
      cpu.forEachReadyMigrationCandidate(now: 0) { id, migration in
        visited.append(id)
        classes.append(migration.effectiveSchedulingClass)
        return true
      })
    XCTAssertEqual(visited.count, threads - 1)
    XCTAssertEqual(Set(visited).count, visited.count)
    XCTAssertFalse(visited.contains(running))
    XCTAssertEqual(classes, classes.sorted(by: >))
    XCTAssertEqual(cpu.readyMigrationCandidate(now: 0), visited.first)
    // A visit that stops early observes the same prefix and changes nothing.
    var prefix: [UInt64] = []
    _ = cpu.forEachReadyMigrationCandidate(now: 0) { id, _ in
      prefix.append(id)
      return prefix.count < 5
    }
    XCTAssertEqual(prefix, Array(visited.prefix(5)))
    XCTAssertEqual(Int(cpu.runnableLoad), threads)
    XCTAssertEqual(cpu.select(now: 0), running)
  }

  /// A bounded visit reaches the threads of each class the dispatcher would
  /// take first, then goes on to the next class, and costs the same however
  /// many threads the queue holds.
  func testBoundedMigrationVisitReachesTheFirstThreadsOfEachClass() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      let qos = id % 2 == 0 ? SchedClass.utility : SchedClass.normal
      XCTAssertTrue(cpu.create(id: id, qos: qos))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    let running = cpu.select(now: 0)
    var all: [(id: UInt64, qos: UInt8)] = []
    XCTAssertTrue(
      cpu.forEachReadyMigrationCandidate(now: 0) { id, migration in
        all.append((id, migration.effectiveSchedulingClass))
        return true
      })
    let limit = 3
    var expected: [UInt64] = []
    for qos in [SchedClass.normal, SchedClass.utility] {
      expected += all.filter { $0.qos == qos }.prefix(limit).map(\.id)
    }
    var bounded: [UInt64] = []
    XCTAssertTrue(
      cpu.forEachReadyMigrationCandidate(now: 0, perClassLimit: limit) { id, _ in
        bounded.append(id)
        return true
      })
    XCTAssertEqual(bounded, expected)
    XCTAssertEqual(Int(cpu.runnableLoad), threads)
    XCTAssertEqual(cpu.select(now: 0), running)
    var again: [UInt64] = []
    _ = cpu.forEachReadyMigrationCandidate(now: 0) { id, _ in
      again.append(id)
      return true
    }
    XCTAssertEqual(again, all.map(\.id))
  }

  private func boundedVisitCost(threads count: Int) -> Double {
    let storage = ExtendedQueueStorage(count)
    var cpu = storage.queue()
    for id in 1...UInt64(count) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    _ = cpu.select(now: 0)
    var best = Double.infinity
    for _ in 0..<40 {
      let clock = ContinuousClock()
      let start = clock.now
      for _ in 0..<64 {
        _ = cpu.forEachReadyMigrationCandidate(now: 0, perClassLimit: 8) { _, _ in true }
      }
      let elapsed = clock.now - start
      best = min(
        best,
        (Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9)
          / 64)
    }
    return best
  }

  func testBoundedMigrationVisitCostIsIndependentOfQueueLength() {
    // Each thread reached costs index queries logarithmic in the queue, so
    // the small queue is large enough that the logarithm is not what differs.
    let small = boundedVisitCost(threads: 1_024)
    let large = boundedVisitCost(threads: 65_536)
    print("bounded migration visit: \(small) ns over 1024 threads, \(large) ns over 65536")
    // Sixty-four times the threads; a visit that walked the queue would cost
    // sixty-four times as much.
    XCTAssertLessThan(large, small * 8 + 1_000)
  }

  func testDeadlineResidentsAreBoundedPerCPUWithoutLimitingOtherClasses() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    var admitted = 0
    var id = UInt64(1)
    while cpu.createDeadline(
      id: id, budget: 1, period: 1_000_000_000, deadline: 1_000_000_000,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
    {
      admitted += 1
      id += 1
      if admitted > threads { return XCTFail("deadline residents are unbounded") }
    }
    XCTAssertEqual(admitted, BootstrapCPU.deadlineResidentLimit)
    XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    XCTAssertFalse(
      cpu.reclassifyDeadline(
        id, budget: 1, period: 1_000_000_000, deadline: 1_000_000_000, now: 0,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    // Leaving the class returns the place.
    XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.normal, now: 0))
    XCTAssertTrue(
      cpu.reclassifyDeadline(
        id, budget: 1, period: 1_000_000_000, deadline: 1_000_000_000, now: 0,
        jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
  }

  /// A bounded occupied-slot scan copies the resident prefix in order and
  /// stops at the caller's storage rather than visiting what does not fit.
  func testCopyOccupiedSlotsStopsAtCallerStorage() {
    let storage = ExtendedQueueStorage(threads)
    var cpu = storage.queue()
    for id in 1...UInt64(threads) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    var expected: [UInt64] = []
    cpu.forEachOccupiedSlot { expected.append($0) }
    let width = 8
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: width)
    output.initialize(repeating: 0)
    defer { output.deallocate() }
    let scan = cpu.copyOccupiedSlotIDs(into: output)
    XCTAssertEqual(scan.copied, width)
    XCTAssertTrue(scan.incomplete)
    XCTAssertEqual(Array(output), Array(expected.prefix(width)))
  }

  private func occupiedCopyCost(residents count: Int) -> Double {
    let storage = ExtendedQueueStorage(count)
    var cpu = storage.queue()
    for id in 1...UInt64(count) {
      XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal))
    }
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    output.initialize(repeating: 0)
    defer { output.deallocate() }
    var best = Double.infinity
    for _ in 0..<30 {
      let clock = ContinuousClock()
      let start = clock.now
      for _ in 0..<32 { _ = cpu.copyOccupiedSlotIDs(into: output) }
      let elapsed = clock.now - start
      best = min(
        best,
        (Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9)
          / 32)
    }
    return best
  }

  func testBoundedOccupiedCopyCostIsIndependentOfResidentCount() {
    let small = occupiedCopyCost(residents: 1_024)
    let large = occupiedCopyCost(residents: 65_536)
    print("bounded occupied copy: \(small) ns over 1024 residents, \(large) ns over 65536")
    XCTAssertLessThan(large, small * 6 + 200)
  }

  /// The same workload on the inline queue and on an extended queue must
  /// make identical decisions: extension adds room, never behavior. The
  /// resident class summary must also agree with a visit of every resident.
  func testExtendedQueueDecidesExactlyLikeTheInlineQueue() {
    let storage = ExtendedQueueStorage(512)
    for seed in UInt64(1)...40 {
      var inline = BootstrapCPU(now: 0, identity: 1)
      var extended = storage.queue()
      var random = Generator(state: seed)
      var now = UInt64(0)
      for step in 0..<1_500 {
        if random.below(3) != 0 { now += random.below(5_000_000) }
        let id = 1 + random.below(40)
        let op = random.below(16)
        let a: String
        let b: String
        switch op {
        case 0, 1:
          let qos = UInt8(1 + random.below(5))
          let priority = Int(random.below(32)) - 16
          a = "\(inline.create(id: id, qos: qos, priority: priority))"
          b = "\(extended.create(id: id, qos: qos, priority: priority))"
        case 2:
          let period = 1_000_000 + random.below(20_000_000)
          let budget = 1 + random.below(period / 8)
          a = "\(inline.createDeadline(id: id, budget: budget, period: period, deadline: period, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))"
          b = "\(extended.createDeadline(id: id, budget: budget, period: period, deadline: period, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))"
        case 3, 4, 5:
          a = "\(inline.wake(id, now: now))"
          b = "\(extended.wake(id, now: now))"
        case 6:
          a = "\(inline.sleep(id, now: now))"
          b = "\(extended.sleep(id, now: now))"
        case 7:
          a = "\(inline.sleepRunning(now: now))"
          b = "\(extended.sleepRunning(now: now))"
        case 8:
          guard random.below(4) == 0 else { continue }
          a = "\(inline.remove(id, now: now))"
          b = "\(extended.remove(id, now: now))"
        case 9, 10, 11:
          let yield = random.below(4) == 0
          a = "\(inline.select(now: now, yield: yield))"
          b = "\(extended.select(now: now, yield: yield))"
        case 12:
          a = "\(String(describing: inline.nextSliceEnd(now: now)))"
          b = "\(String(describing: extended.nextSliceEnd(now: now)))"
        case 13:
          let inherited = random.below(6)
          let qos: UInt8? = inherited == 0 ? nil : UInt8(inherited)
          a = "\(inline.propagateQoS(id, to: qos, now: now))"
          b = "\(extended.propagateQoS(id, to: qos, now: now))"
        case 14:
          let stopped = random.below(2) == 0
          a = "\(inline.setStoppedAtUserReturn(id, stopped: stopped, now: now))"
          b = "\(extended.setStoppedAtUserReturn(id, stopped: stopped, now: now))"
        default:
          a = "\(String(describing: inline.readyMigrationCandidate(now: now))) \(inline.runnableLoad)"
          b = "\(String(describing: extended.readyMigrationCandidate(now: now))) \(extended.runnableLoad)"
        }
        guard a == b else {
          return XCTFail("seed \(seed) step \(step) operation \(op): \(a) vs \(b)")
        }
        var summary: [UInt8] = []
        var visited = Set<UInt8>()
        extended.forEachResidentClass { summary.append($0) }
        extended.forEachResidentEffectiveClass { visited.insert($0) }
        guard summary.sorted() == visited.sorted() else {
          return XCTFail("seed \(seed) step \(step): \(summary) vs \(visited)")
        }
      }
    }
  }
}

private final class ScaleMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// Run-queue operations at the section 32 per-process thread limit resident
/// on one CPU. Each measured loop does a fixed number of operations, so its
/// time compared with the 64-thread benchmarks shows the logarithmic cost.
final class RunQueueScaleBenchmarks: XCTestCase {
  private let residents = 65_536

  private func filled(
    _ storage: ExtendedQueueStorage, classOf: (UInt64) -> UInt8 = { _ in SchedClass.normal }
  ) -> BootstrapCPU {
    var cpu = storage.queue()
    for id in 1...UInt64(residents) {
      XCTAssertTrue(cpu.create(id: id, qos: classOf(id)))
      XCTAssertTrue(cpu.wake(id, now: 0))
    }
    return cpu
  }

  func testDispatchBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var cpu = filled(storage)
    var now = UInt64(1_000)
    measureOperations {
      for _ in 0..<1_024 {
        now += 1_000
        _ = cpu.select(now: now, yield: true)
      }
    }
  }

  func testMixedClassDispatchAndSliceEndBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var cpu = filled(storage) { id in
      switch id % 4 {
      case 0: SchedClass.interactive
      case 1: SchedClass.normal
      case 2: SchedClass.utility
      default: SchedClass.background
      }
    }
    var now = UInt64(1_000)
    measureOperations {
      for _ in 0..<1_024 {
        now += 250_000
        _ = cpu.select(now: now)
        _ = cpu.nextSliceEnd(now: now)
      }
    }
  }

  func testWakeSleepBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var cpu = filled(storage)
    _ = cpu.select(now: 0)
    let running = cpu.running
    var now = UInt64(1_000)
    var id = UInt64(1)
    measureOperations {
      for _ in 0..<1_024 {
        id = id % UInt64(self.residents) + 1
        if id == running { continue }
        now += 100
        _ = cpu.sleep(id, now: now)
        _ = cpu.wake(id, now: now)
      }
    }
  }

  func testCreateRemoveBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents + 1)
    var cpu = filled(storage)
    var id = UInt64(1 << 40)
    measureOperations {
      for _ in 0..<1_024 {
        id += 1
        _ = cpu.create(id: id, qos: SchedClass.utility)
        _ = cpu.wake(id, now: 0)
        _ = cpu.remove(id, now: 0)
      }
    }
  }

  func testStopResumeAndQoSPropagationBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var cpu = filled(storage)
    var id = UInt64(1)
    measureOperations {
      for _ in 0..<1_024 {
        id = id % UInt64(self.residents) + 1
        _ = cpu.setStoppedAtUserReturn(id, stopped: true, now: 0)
        _ = cpu.setStoppedAtUserReturn(id, stopped: false, now: 0)
        _ = cpu.propagateQoS(id, to: SchedClass.interactive, now: 0)
        _ = cpu.propagateQoS(id, to: nil, now: 0)
      }
    }
  }

  func testMigrationCandidateBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var cpu = filled(storage)
    _ = cpu.select(now: 0)
    measureOperations {
      for _ in 0..<256 {
        _ = cpu.readyMigrationCandidate(now: 0)
        var seen = 0
        _ = cpu.forEachReadyMigrationCandidate(now: 0) { _, _ in
          seen += 1
          return seen < 8
        }
      }
    }
  }

  func testIdleLatencyToleranceBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    var heart = SchedulerHeart(
      now: 0, identity: 1, machine: ScaleMachine(), extending: storage.buffer)
    for id in 1...UInt64(residents) {
      XCTAssertTrue(heart.create(id: id, qos: id % 2 == 0 ? SchedClass.utility : SchedClass.normal))
    }
    var classes = 0
    measureOperations {
      for _ in 0..<4_096 {
        heart.forEachResidentClass { _ in classes += 1 }
      }
    }
    XCTAssertGreaterThan(classes, 0)
  }

  /// Work-interval frequency demand asks each cluster CPU's identity index
  /// about each demanding member. With one CPU holding the thread limit of
  /// unrelated residents and the one contributing member, its cost follows the
  /// interval's membership, not the resident set.
  func testWorkIntervalFrequencyDemandBenchmarkAtThreadLimit() {
    let storage = ExtendedQueueStorage(residents)
    let heart = UnsafeMutablePointer<SchedulerHeart<ScaleMachine>>.allocate(capacity: 1)
    heart.initialize(
      to: SchedulerHeart(
        now: 0, identity: 1, machine: ScaleMachine(), extending: storage.buffer))
    defer {
      heart.deinitialize(count: 1)
      heart.deallocate()
    }
    let memberCount = 64
    let unrelated = UInt64(1 << 32)
    for offset in 0..<UInt64(residents - 1) {
      XCTAssertTrue(heart.pointee.create(id: unrelated + offset, qos: SchedClass.normal))
    }
    XCTAssertTrue(heart.pointee.create(id: UInt64(memberCount), qos: SchedClass.normal))
    XCTAssertNotNil(heart.pointee.wake(UInt64(memberCount), now: 0))
    var reference = SchedulerCPUReference(
      heart: heart, cluster: 0, features: .max, capacity: 1_000, energy: 1,
      efficiency: false, isolatedSiblings: false)
    let placement = PlacementBoardStorage(cpus: 1)
    defer { heart.pointee.detachPlacementBoard() }
    var members = [UInt64](repeating: 0, count: memberCount)
    members.withUnsafeMutableBufferPointer { memberStorage in
      guard var interval = WorkInterval(owner: 999, referenceCapacity: 100, members: memberStorage)
      else { return XCTFail() }
      for id in UInt64(1)...UInt64(memberCount) {
        XCTAssertTrue(interval.join(id, by: 999))
      }
      guard let first = interval.begin(by: 999, start: 0, deadline: 100) else { return XCTFail() }
      XCTAssertTrue(interval.charge(1, epoch: first, from: 0, to: 80, capacity: 100))
      XCTAssertTrue(interval.complete(by: 999, epoch: first, now: 100))
      guard interval.begin(by: 999, start: 100, deadline: 200) != nil else { return XCTFail() }
      withUnsafePointer(to: &reference) { pointer in
        guard
          let coordinator = SchedulerSMPCoordinator(
            cpus: UnsafeBufferPointer(start: pointer, count: 1), board: placement.board)
        else { return XCTFail() }
        var observed = UInt32(0)
        XCTAssertNotEqual(
          coordinator.workIntervalFrequencyDemand(cluster: 0, interval: interval, now: 150), 0)
        measureOperations {
          for _ in 0..<1_024 {
            observed = coordinator.workIntervalFrequencyDemand(
              cluster: 0, interval: interval, now: 150) ?? 0
          }
        }
        XCTAssertNotEqual(observed, 0)
      }
    }
  }
}
