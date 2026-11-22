import TarwinSched
import XCTest

/// Two or more hardware threads of one isolated core (section 25.8).
private final class IsolatedCoreFixture {
  let count: Int
  let core = UnsafeMutablePointer<SchedulerIsolatedCore>.allocate(capacity: 1)
  let hearts: UnsafeMutablePointer<SchedulerHeart<SMPMachine>>
  let lanes: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<SMPMachine>>>
  var storage: [UnsafeMutableBufferPointer<SchedulerQueueSlot>] = []
  var jobs: [UInt64: UInt64] = [:]

  init(siblings: Int = 2, extending: Int = 0) {
    count = siblings
    core.initialize(to: SchedulerIsolatedCore())
    hearts = .allocate(capacity: siblings)
    lanes = .allocate(capacity: siblings)
    for i in 0..<siblings {
      if extending == 0 {
        hearts.advanced(by: i).initialize(
          to: SchedulerHeart(now: 0, identity: UInt64(i + 1), machine: SMPMachine()))
      } else {
        let slots = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(capacity: extending)
        storage.append(slots)
        hearts.advanced(by: i).initialize(
          to: unsafe SchedulerHeart(
            now: 0, identity: UInt64(i + 1), machine: SMPMachine(), extending: slots))
      }
      lanes.initializeElement(at: i, to: hearts.advanced(by: i))
      precondition(unsafe hearts[i].attachIsolatedCore(core, lane: i))
    }
  }

  deinit {
    hearts.deinitialize(count: count)
    hearts.deallocate()
    lanes.deallocate()
    core.deallocate()
    for slots in storage { slots.deallocate() }
  }

  func create(_ id: UInt64, job: UInt64, qos: UInt8, on cpu: Int) {
    precondition(hearts[cpu].create(id: id, qos: qos))
    precondition(hearts[cpu].assignJob(id, job: job))
    jobs[id] = job
  }

  @discardableResult
  func settle(now: UInt64) -> Int {
    settleIsolatedCore(core, siblings: UnsafeBufferPointer(lanes), now: now)
  }

  func running(_ cpu: Int) -> UInt64 { hearts[cpu].running }

  /// The rule itself: every executing sibling executes the same job.
  func assertSameJobOrIdle(file: StaticString = #filePath, line: UInt = #line) {
    var seen: UInt64?
    for cpu in 0..<count {
      let thread = hearts[cpu].running
      guard thread != 0, let job = jobs[thread] else { continue }
      if let other = seen {
        XCTAssertEqual(job, other, "siblings execute different jobs", file: file, line: line)
      }
      seen = job
    }
  }

  /// Earliest instant any sibling asked to be redispatched.
  func nextEvent(now: UInt64) -> (cpu: Int, at: UInt64)? {
    var best: (cpu: Int, at: UInt64)?
    for cpu in 0..<count {
      guard let end = hearts[cpu].nextSliceEnd(now: now) else { continue }
      if best == nil || end < best!.at { best = (cpu, end) }
    }
    return best
  }
}

final class CoreIsolationTests: XCTestCase {
  func testSiblingsRunThreadsOfOneJobTogether() {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.normal, on: 0)
    fixture.create(2, job: 7, qos: SchedClass.normal, on: 1)
    XCTAssertEqual(fixture.hearts[0].wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(fixture.hearts[1].wake(2, now: 0), .leftIdle(to: 2))
    fixture.settle(now: 0)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 2)
    XCTAssertNil(fixture.core.pointee.hold(lane: 0))
    XCTAssertNil(fixture.core.pointee.hold(lane: 1))
  }

  func testThreadOfAnotherJobIsHeldIdleAndTakesTheCoreAtSliceEnd() throws {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.normal, on: 0)
    fixture.create(2, job: 9, qos: SchedClass.normal, on: 1)
    XCTAssertEqual(fixture.hearts[0].wake(1, now: 0), .leftIdle(to: 1))
    // The other job's thread is runnable but its CPU stays idle.
    XCTAssertEqual(fixture.hearts[1].wake(2, now: 10), .remainedIdle)
    fixture.settle(now: 10)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 0)
    XCTAssertEqual(fixture.hearts[1].residence(of: 2), .ready)
    XCTAssertEqual(fixture.core.pointee.hold(lane: 1)?.thread, 2)
    XCTAssertEqual(fixture.core.pointee.executingJob(lane: 0), 7)

    // An otherwise lone thread would be tickless; the hold gives it an end.
    let end = try XCTUnwrap(fixture.hearts[0].nextSliceEnd(now: 10))
    XCTAssertGreaterThan(end, 10)
    XCTAssertEqual(fixture.hearts[0].dispatch(now: end - 1), .unchanged(thread: 1))
    XCTAssertEqual(fixture.hearts[0].dispatch(now: end), .enteredIdle(from: 1))
    fixture.settle(now: end)
    XCTAssertEqual(fixture.running(0), 0)
    XCTAssertEqual(fixture.running(1), 2)
    XCTAssertEqual(fixture.core.pointee.hold(lane: 0)?.thread, 1)

    // And the turn comes back the same way.
    let back = try XCTUnwrap(fixture.hearts[1].nextSliceEnd(now: end))
    XCTAssertGreaterThan(back, end)
    _ = fixture.hearts[1].dispatch(now: back)
    fixture.settle(now: back)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 0)
  }

  func testCoreIsReleasedWhenTheExecutingJobBlocks() {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.normal, on: 0)
    fixture.create(2, job: 9, qos: SchedClass.normal, on: 1)
    _ = fixture.hearts[0].wake(1, now: 0)
    _ = fixture.hearts[1].wake(2, now: 0)
    fixture.settle(now: 0)
    XCTAssertEqual(fixture.running(1), 0)
    XCTAssertEqual(fixture.hearts[0].blockRunning(now: 100), .enteredIdle(from: 1))
    fixture.settle(now: 100)
    XCTAssertEqual(fixture.running(1), 2)
    XCTAssertNil(fixture.core.pointee.hold(lane: 1))
  }

  func testHigherClassHoldTakesTheCoreAtOnce() {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.background, on: 0)
    fixture.create(2, job: 9, qos: SchedClass.interactive, on: 1)
    _ = fixture.hearts[0].wake(1, now: 0)
    XCTAssertEqual(fixture.hearts[1].wake(2, now: 50), .remainedIdle)
    fixture.settle(now: 50)
    XCTAssertEqual(fixture.running(0), 0)
    XCTAssertEqual(fixture.running(1), 2)
    // The displaced lower class does not take it back while the higher runs.
    XCTAssertNil(fixture.hearts[1].nextSliceEnd(now: 60).flatMap { $0 <= 60 ? $0 : nil })
    _ = fixture.hearts[0].dispatch(now: 60)
    fixture.settle(now: 60)
    XCTAssertEqual(fixture.running(1), 2)
    XCTAssertEqual(fixture.running(0), 0)
  }

  func testLowerClassHoldGetsTheCoreOnceStarvedThenHandsItBackAfterOneSlice() throws {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.interactive, on: 0)
    fixture.create(2, job: 9, qos: SchedClass.background, on: 1)
    _ = fixture.hearts[0].wake(1, now: 0)
    _ = fixture.hearts[1].wake(2, now: 0)
    fixture.settle(now: 0)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 0)

    // The scheduler names the instant the bound is broken; before it the
    // higher class keeps the core, at it the starved thread runs.
    let starved = try XCTUnwrap(fixture.hearts[0].nextSliceEnd(now: 0))
    _ = fixture.hearts[0].dispatch(now: starved - 1)
    fixture.settle(now: starved - 1)
    XCTAssertEqual(fixture.running(0), 1)
    _ = fixture.hearts[0].dispatch(now: starved)
    fixture.settle(now: starved)
    XCTAssertEqual(fixture.running(0), 0)
    XCTAssertEqual(fixture.running(1), 2)

    // The grant lasts one slice: the higher class waits it out, then returns.
    let granted = try XCTUnwrap(fixture.hearts[1].nextSliceEnd(now: starved))
    XCTAssertGreaterThan(granted, starved)
    _ = fixture.hearts[1].dispatch(now: granted - 1)
    fixture.settle(now: granted - 1)
    XCTAssertEqual(fixture.running(1), 2)
    _ = fixture.hearts[1].dispatch(now: granted)
    fixture.settle(now: granted)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 0)
  }

  func testDonatedServerOfAnotherJobDoesNotExecuteBesideTheSibling() throws {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.normal, on: 0)  // caller
    fixture.create(2, job: 9, qos: SchedClass.normal, on: 0)  // server
    fixture.create(3, job: 7, qos: SchedClass.normal, on: 1)
    _ = fixture.hearts[0].wake(2, now: 0)
    let waiting = try XCTUnwrap(fixture.hearts[0].waitForService(10, now: 0))
    _ = fixture.hearts[0].wake(1, now: 0)
    _ = fixture.hearts[1].wake(3, now: 0)
    fixture.settle(now: 0)
    XCTAssertEqual(fixture.running(0), 1)
    XCTAssertEqual(fixture.running(1), 3)

    XCTAssertNotNil(fixture.hearts[0].call(10, waiting: waiting.receiver, now: 5) { true })
    fixture.settle(now: 5)
    fixture.assertSameJobOrIdle()
    XCTAssertEqual(fixture.running(0), 0)
    XCTAssertEqual(fixture.core.pointee.hold(lane: 0)?.job, 9)
  }

  func testJobTravelsWithMigrationAndIsFixedWhileRunnable() throws {
    var source = SchedulerHeart(now: 0, identity: 1, machine: SMPMachine())
    var destination = SchedulerHeart(now: 0, identity: 2, machine: SMPMachine())
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(source.assignJob(1, job: 42))
    XCTAssertFalse(source.assignJob(99, job: 1))
    let migration = try XCTUnwrap(source.migrationSnapshot(1, now: 0))
    XCTAssertTrue(source.exportMigration(migration, now: 0))
    XCTAssertNotNil(destination.importMigration(
      migration, now: 0, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true))
    XCTAssertEqual(destination.job(of: 1), 42)
    XCTAssertNotNil(destination.wake(1, now: 1))
    XCTAssertFalse(destination.assignJob(1, job: 43))
    XCTAssertEqual(destination.job(of: 1), 42)
  }

  /// Property: under arbitrary wake/block/timer activity on a three-thread
  /// core, siblings never execute different jobs, and every thread that
  /// stays runnable keeps receiving service.
  func testRandomActivityNeverMixesJobsAndStarvesNoRunnableThread() {
    var generator = SystemRandomNumberGenerator()
    let seed = generator.next()
    var state = seed
    func random(_ bound: UInt64) -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (state >> 33) % bound
    }
    let fixture = IsolatedCoreFixture(siblings: 3)
    // Classes with a starvation bound plus one top class: section 12.2 then
    // promises service to every one of them however the jobs are mixed.
    let classes = [SchedClass.background, SchedClass.utility, SchedClass.normal,
      SchedClass.interactive]
    let threads: UInt64 = 18
    var home: [UInt64: Int] = [:]
    for id in 1...threads {
      let cpu = Int(random(3))
      fixture.create(id, job: 1 + random(3), qos: classes[Int(random(4))], on: cpu)
      home[id] = cpu
    }
    var now: UInt64 = 0
    for step in 0..<6_000 {
      let event = fixture.nextEvent(now: now)
      let choice = random(10)
      if choice < 2 {
        let id = 1 + random(threads)
        now += random(200_000)
        _ = fixture.hearts[home[id]!].wake(id, now: now)
      } else if choice < 3 {
        let cpu = Int(random(3))
        now += random(200_000)
        _ = fixture.hearts[cpu].blockRunning(now: now)
      } else if let event {
        now = max(now, event.at)
        _ = fixture.hearts[event.cpu].dispatch(now: now)
      } else {
        now += 1_000_000
      }
      fixture.settle(now: now)
      XCTAssertEqual(fixture.core.pointee.unsettledMask, 0, "seed \(seed) step \(step)")
      fixture.assertSameJobOrIdle()
    }

    // Liveness: wake everything, then only follow the scheduler's own timer
    // requests. Every thread must be served.
    for id in 1...threads { _ = fixture.hearts[home[id]!].wake(id, now: now) }
    fixture.settle(now: now)
    var before: [UInt64: UInt64] = [:]
    for id in 1...threads { before[id] = fixture.hearts[home[id]!].serviceTime(id, now: now) }
    let horizon = now + 30_000_000_000
    while now < horizon, let event = fixture.nextEvent(now: now) {
      now = max(now + 1, event.at)
      _ = fixture.hearts[event.cpu].dispatch(now: now)
      fixture.settle(now: now)
      fixture.assertSameJobOrIdle()
    }
    XCTAssertGreaterThanOrEqual(now, horizon, "seed \(seed): the core went quiet with work queued")
    for id in 1...threads {
      let after = fixture.hearts[home[id]!].serviceTime(id, now: now) ?? 0
      XCTAssertGreaterThan(after, before[id] ?? 0, "seed \(seed): thread \(id) starved")
    }
  }

  func testWakePlacementQueuesBehindAnotherJobInsteadOfRefusing() {
    let fixture = IsolatedCoreFixture()
    fixture.create(1, job: 7, qos: SchedClass.normal, on: 0)
    fixture.create(2, job: 9, qos: SchedClass.normal, on: 1)
    _ = fixture.hearts[0].wake(1, now: 0)
    fixture.settle(now: 0)

    let references = UnsafeMutableBufferPointer<SchedulerCPUReference<SMPMachine>>.allocate(
      capacity: 2)
    defer { references.deallocate() }
    let placement = PlacementBoardStorage(cpus: 2)
    defer {
      for i in 0..<2 { fixture.hearts[i].detachPlacementBoard() }
    }
    for i in 0..<2 {
      references.initializeElement(
        at: i,
        to: SchedulerCPUReference(
          heart: fixture.hearts.advanced(by: i), cluster: 0, features: .max, capacity: 1_000,
          energy: 1, efficiency: false, isolatedSiblings: true))
    }
    // The platform reports job 7 executing on the core for both CPUs.
    let environments = [
      SchedulerCPUEnvironment(online: true, thermalHeadroom: true, runningSiblingJob: 7),
      SchedulerCPUEnvironment(online: true, thermalHeadroom: true, runningSiblingJob: 7),
    ]
    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 1)
    let outcome = slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 2_000_000_000))
      let coordinator = SchedulerSMPCoordinator(
        cpus: UnsafeBufferPointer(references), board: placement.board)!
      return environments.withUnsafeBufferPointer { environmentBuffer in
        coordinator.wake(
          thread: 2, resident: 1, now: 10, job: 9, requiredFeatures: 0, demand: 100,
          jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
          environments: environmentBuffer, ledger: &ledger,
          migrateMachineFrame: { _, _, _ in true })
      }
    }
    if case .rejected(let reason) = outcome { XCTFail("wake refused: \(reason)") }
    fixture.settle(now: 10)
    fixture.assertSameJobOrIdle()
    XCTAssertEqual(fixture.running(0), 1)
    // The thread is runnable and claims the core.
    let held = fixture.core.pointee.hold(lane: 0) ?? fixture.core.pointee.hold(lane: 1)
    XCTAssertEqual(held?.thread, 2)
  }

  /// The sibling rule adds a constant to each selection: a turn handoff
  /// between two jobs costs the same on a small and a full run queue.
  func testTurnHandoffCostIsIndependentOfResidentThreads() {
    func handoff(residents: Int) -> Double {
      let fixture = IsolatedCoreFixture(extending: residents)
      for cpu in 0..<2 {
        for k in 0..<residents {
          let id = UInt64(cpu * residents + k + 1)
          fixture.create(id, job: UInt64(cpu + 1), qos: SchedClass.normal, on: cpu)
          _ = fixture.hearts[cpu].wake(id, now: 0)
        }
      }
      fixture.settle(now: 0)
      let rounds = 4_000
      var now: UInt64 = 0
      var handoffs = 0
      var last = fixture.core.pointee.executingJob(lane: 0) ?? 0
      let clock = ContinuousClock()
      let start = clock.now
      for _ in 0..<rounds {
        guard let event = fixture.nextEvent(now: now) else { break }
        now = max(now + 1, event.at)
        _ = fixture.hearts[event.cpu].dispatch(now: now)
        fixture.settle(now: now)
        let job = fixture.core.pointee.executingJob(lane: 0)
          ?? fixture.core.pointee.executingJob(lane: 1) ?? 0
        if job != last { handoffs += 1; last = job }
      }
      let elapsed = clock.now - start
      XCTAssertGreaterThan(handoffs, rounds / 8)
      fixture.assertSameJobOrIdle()
      return (Double(elapsed.components.seconds) * 1e9
        + Double(elapsed.components.attoseconds) / 1e9) / Double(rounds)
    }
    let small = handoff(residents: 32)
    let large = handoff(residents: 30_000)
    print("isolated core dispatch round: \(small) ns at 32 residents/CPU, \(large) ns at 30000")
    XCTAssertLessThan(large, small * 6 + 2_000)
  }
}
