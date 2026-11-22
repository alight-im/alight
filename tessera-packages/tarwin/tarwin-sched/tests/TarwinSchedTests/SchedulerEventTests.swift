import TarwinSched
import TarwinTime
import XCTest

private final class EventMachine: SchedulerMachine, SchedulerCounterSource {
  var events: [SchedulerEvent] = []
  var counter: UInt64 = 0
  func sample() -> UInt64 { counter += 1; return counter }
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func schedulerEvent(_ event: SchedulerEvent) { events.append(event) }
}

/// Sections 27.3 and 28.2: the scheduler reports switches, wake-ups and
/// migrations at the hook site its machine boundary exposes.
final class SchedulerEventTests: XCTestCase {
  func testWakeUpIsReportedBeforeTheSwitchItCausesAndIdleEntryIsASwitch() {
    let machine = EventMachine()
    var heart = SchedulerHeart(now: 0, identity: 7, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))

    XCTAssertEqual(heart.wake(1, now: 5), .leftIdle(to: 1))
    XCTAssertEqual(machine.events, [
      .wakeUp(cpu: 7, thread: 1, at: 5),
      .contextSwitch(cpu: 7, from: 0, fromRunnable: false, to: 1, charging: 1, at: 5),
    ])

    // A wake-up that does not win the CPU is still a wake-up, with no switch.
    machine.events.removeAll()
    XCTAssertEqual(heart.wake(2, now: 6), .unchanged(thread: 1))
    XCTAssertEqual(machine.events, [.wakeUp(cpu: 7, thread: 2, at: 6)])

    machine.events.removeAll()
    XCTAssertEqual(heart.blockRunning(now: 9), .switched(from: 1, to: 2))
    XCTAssertEqual(heart.blockRunning(now: 12), .enteredIdle(from: 2))
    XCTAssertEqual(machine.events, [
      .contextSwitch(cpu: 7, from: 1, fromRunnable: false, to: 2, charging: 2, at: 9),
      .contextSwitch(cpu: 7, from: 2, fromRunnable: false, to: 0, charging: 0, at: 12),
    ])

    // Refused operations change nothing and report nothing.
    machine.events.removeAll()
    XCTAssertNil(heart.wake(99, now: 13))
    XCTAssertEqual(heart.dispatch(now: 14), .remainedIdle)
    XCTAssertTrue(machine.events.isEmpty)
  }

  /// Section 23.7 steal time: a switch says whether the thread it takes off
  /// the CPU is still waiting for one. Only preemption and yielding leave it
  /// runnable; blocking and removal do not.
  func testSwitchSaysWhetherTheOutgoingThreadStaysRunnable() {
    let machine = EventMachine()
    var heart = SchedulerHeart(now: 0, identity: 3, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 3, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    machine.events.removeAll()

    // Preempted by a higher class: thread 2 keeps waiting for the CPU.
    XCTAssertEqual(heart.wake(1, now: 1), .switched(from: 2, to: 1))
    // Blocking: thread 1 no longer wants the CPU.
    XCTAssertEqual(heart.blockRunning(now: 2), .switched(from: 1, to: 2))
    // Yielding to an equal-class thread: thread 2 keeps waiting.
    XCTAssertEqual(heart.wake(3, now: 3), .unchanged(thread: 2))
    XCTAssertEqual(heart.dispatch(now: 4, yield: true), .switched(from: 2, to: 3))
    // Removal of the running thread: it is gone, not waiting.
    XCTAssertEqual(heart.remove(3, now: 5), .switched(from: 3, to: 2))
    XCTAssertEqual(heart.remove(2, now: 6), .enteredIdle(from: 2))

    let switches = machine.events.compactMap { event -> [UInt64]? in
      guard case .contextSwitch(_, let from, let runnable, let to, _, _) = event else { return nil }
      return [from, runnable ? 1 : 0, to]
    }
    XCTAssertEqual(switches, [[2, 1, 1], [1, 0, 2], [2, 1, 3], [3, 0, 2], [2, 0, 0]])
  }

  func testDonatedServiceSwitchNamesTheChargedCaller() throws {
    let machine = EventMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(10, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    machine.events.removeAll()
    let loan = try XCTUnwrap(heart.call(10, waiting: waiting.receiver, now: 10) { true })
    XCTAssertTrue(heart.reply(loan, now: 20) { true })
    XCTAssertEqual(machine.events, [
      .contextSwitch(cpu: 1, from: 1, fromRunnable: false, to: 2, charging: 1, at: 10),
      // The server replied and still has its own work, so it leaves runnable.
      .contextSwitch(cpu: 1, from: 2, fromRunnable: true, to: 1, charging: 1, at: 20),
    ])
  }

  func testCommittedMigrationIsReportedOnceOnTheDestinationBeforeItsSwitch() {
    let sourceMachine = EventMachine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: sourceMachine)
    let destinationMachine = EventMachine()
    var destination = SchedulerHeart(now: 0, identity: 2, machine: destinationMachine)
    XCTAssertTrue(source.create(id: 1, qos: SchedClass.interactive))
    XCTAssertTrue(source.create(id: 2, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(2, now: 0), .leftIdle(to: 2))
    XCTAssertEqual(source.wake(1, now: 0), .switched(from: 2, to: 1))
    sourceMachine.events.removeAll()

    XCTAssertEqual(destination.pullReadyMigration(
      from: &source, now: 10, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true),
      .leftIdle(to: 2))
    XCTAssertEqual(destinationMachine.events, [
      .migration(thread: 2, from: 1, to: 2, at: 10),
      .contextSwitch(cpu: 2, from: 0, fromRunnable: false, to: 2, charging: 2, at: 10),
    ])
    XCTAssertTrue(sourceMachine.events.isEmpty)

    // A pull that cannot happen (the destination is no longer idle, and the
    // donor has nothing ready) reports no migration on either CPU.
    destinationMachine.events.removeAll()
    XCTAssertNil(destination.pullReadyMigration(
      from: &source, now: 11, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertTrue(destinationMachine.events.isEmpty)
    XCTAssertTrue(sourceMachine.events.isEmpty)
  }

  func testCoordinatorWakeMigrationReportsOriginAndDestinationIdentities() {
    let fixture = SMPFixture([
      SMPTopology(cluster: 0, energy: 5),
      SMPTopology(cluster: 1, energy: 1),
    ])
    // CPU 0 is busy with thread 2; sleeping thread 1 is resident there too.
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 2, qos: SchedClass.interactive))
    XCTAssertTrue(fixture.heart(0).pointee.create(id: 1, qos: SchedClass.interactive))
    XCTAssertEqual(fixture.heart(0).pointee.wake(2, now: 0), .leftIdle(to: 2))
    fixture.heart(0).pointee.machine.recorded.removeAll()

    var slots = [DeadlineClusterSlot](repeating: DeadlineClusterSlot(), count: 2)
    let environments = fixture.environments()
    var scratch = [CpuOffer](repeating: emptyOffer(), count: fixture.count)
    let outcome = slots.withUnsafeMutableBufferPointer { storage in
      var ledger = DeadlineClusterLedger(storage: storage)
      XCTAssertTrue(ledger.addCluster(0, capacityPpb: 1_000_000_000))
      XCTAssertTrue(ledger.addCluster(1, capacityPpb: 1_000_000_000))
      return fixture.withCoordinator { coordinator in
        environments.withUnsafeBufferPointer { environmentBuffer in
          scratch.withUnsafeMutableBufferPointer { scratchBuffer in
            coordinator.wake(
              thread: 1, now: 100, job: 7, requiredFeatures: 0,
              demand: 100, jobUsedPpb: 0, jobLimitPpb: .max, entitled: true,
              environments: environmentBuffer, scratch: scratchBuffer, ledger: &ledger,
              migrateMachineFrame: { _, _, _ in true })
          }
        }
      }
    }
    XCTAssertEqual(outcome, .migrated(from: 0, to: 1, transition: .leftIdle(to: 1)))
    XCTAssertEqual(fixture.heart(1).pointee.machine.recorded, [
      .migration(thread: 1, from: 1, to: 2, at: 100),
      .wakeUp(cpu: 2, thread: 1, at: 100),
      .contextSwitch(cpu: 2, from: 0, fromRunnable: false, to: 1, charging: 1, at: 100),
    ])
    XCTAssertTrue(fixture.heart(0).pointee.machine.recorded.isEmpty)
  }

  func testAccountingCompositionForwardsEventsToTheWrappedMachine() {
    let machine = EventMachine()
    struct NoClocks: SchedulerCPUAccountingBinding {
      mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? { nil }
      mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool { false }
    }
    var heart = SchedulerHeart(
      now: 0, identity: 4,
      machine: CPUAccountingMachine(
        machine: machine, binding: NoClocks(), counter: machine, cpu: 0))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(1, now: 2), .leftIdle(to: 1))
    XCTAssertEqual(machine.events, [
      .wakeUp(cpu: 4, thread: 1, at: 2),
      .contextSwitch(cpu: 4, from: 0, fromRunnable: false, to: 1, charging: 1, at: 2),
    ])
  }

  /// The hook is on every switch, so its cost must not grow with the run
  /// queue: time the same wake/block cycle on a small and a full queue.
  func testEventHookCostIsIndependentOfResidentThreads() {
    func cycle(residents: Int) -> Double {
      let machine = EventMachine()
      let storage = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(capacity: residents)
      defer { storage.deallocate() }
      var heart = unsafe SchedulerHeart(
        now: 0, identity: 1, machine: machine, extending: storage)!
      for id in 1...UInt64(residents) {
        XCTAssertTrue(heart.create(id: id, qos: SchedClass.normal))
      }
      let rounds = 20_000
      machine.events.reserveCapacity(rounds * 3)
      let clock = ContinuousClock()
      let start = clock.now
      var now: UInt64 = 0
      for _ in 0..<rounds {
        now += 1_000
        _ = heart.wake(1, now: now)
        _ = heart.blockRunning(now: now + 500)
      }
      let elapsed = clock.now - start
      XCTAssertEqual(machine.events.count, rounds * 3)
      return Double(elapsed.components.attoseconds) / 1e9 / Double(rounds)
        + Double(elapsed.components.seconds) * 1e9 / Double(rounds)
    }
    let small = cycle(residents: 64)
    let large = cycle(residents: 60_000)
    print("scheduler event wake/block cycle: \(small) ns at 64 residents, \(large) ns at 60000")
    XCTAssertLessThan(large, small * 4 + 200)
  }
}
