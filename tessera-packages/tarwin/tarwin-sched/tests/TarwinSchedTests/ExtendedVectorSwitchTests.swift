import TarwinSched
import TarwinTime
import XCTest

/// A machine that writes down what the scheduler asks of it, in order, and
/// answers a first use as the test says.
private final class UnitMachine: SchedulerMachine {
  enum Step: Equatable {
    case save(UInt64)
    case restore(UInt64)
    case saveUnits(UInt64, UInt8)
    case restoreUnits(UInt64, UInt8)
    case enable(ExtendedVectorUnit, UInt64, UInt8)
    case release(UInt64)
    case saveKernel(UInt64, Int)
    case restoreKernel(UInt64, Int)
    case idle
  }
  var steps: [Step] = []
  var admits = true

  func save(thread: UInt64) { steps.append(.save(thread)) }
  func restore(thread: UInt64) { steps.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) { steps.append(.saveKernel(thread, depth)) }
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    steps.append(.restoreKernel(thread, depth))
  }
  func enterIdle() { steps.append(.idle) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func saveExtendedVectors(thread: UInt64, mask: UInt8) { steps.append(.saveUnits(thread, mask)) }
  func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    steps.append(.restoreUnits(thread, mask))
  }
  func enableExtendedVector(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool {
    steps.append(.enable(unit, thread, mask))
    return admits
  }
  func releaseExtendedVectors(thread: UInt64) { steps.append(.release(thread)) }

  func taken() -> [Step] {
    defer { steps = [] }
    return steps
  }
}

/// A machine that states no lazy unit: the protocol's defaults.
private final class PlainMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// Section 12.10 rule 3 at the machine boundary: the scheduler's mask is
/// what a switch saves and restores.
final class ExtendedVectorSwitchTests: XCTestCase {
  private let sve = ExtendedVectorUnit.sve.bit
  private let sme = ExtendedVectorUnit.sme.bit

  func testFirstUseEnablesOnTheMachineOnceAndTheMaskFollows() {
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    _ = machine.taken()

    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 8, now: 1), .notRunning)
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 0, now: 1), .notRunning)
    XCTAssertEqual(machine.taken(), [])

    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    XCTAssertEqual(machine.taken(), [.enable(.sve, 7, sve)])
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 7), sve)

    // A second trap for the unit is not a first use; the machine hears nothing.
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 2), .alreadyEnabled)
    XCTAssertEqual(machine.taken(), [])

    // The second unit is enabled with both in the mask the machine publishes.
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 7, now: 3), .enabled)
    XCTAssertEqual(machine.taken(), [.enable(.sme, 7, sve | sme)])
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 7), sve | sme)
  }

  func testARefusedUnitNeverEntersTheMask() {
    let machine = UnitMachine()
    machine.admits = false
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 7, now: 1), .refused)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 7), 0)
    _ = machine.taken()

    // So no switch saves anything for the thread.
    XCTAssertEqual(heart.wake(8, now: 2), .unchanged(thread: 7))
    XCTAssertEqual(heart.blockRunning(now: 3), .switched(from: 7, to: 8))
    XCTAssertEqual(machine.taken(), [.save(7), .restore(8), .restoreUnits(8, 0)])

    // The unit can be asked for again and is the thread's once the machine has it.
    XCTAssertEqual(heart.wake(7, now: 4), .unchanged(thread: 8))
    XCTAssertEqual(heart.blockRunning(now: 5), .switched(from: 8, to: 7))
    machine.admits = true
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 7, now: 6), .enabled)
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 7), sme)
  }

  func testAMachineWithoutLazyUnitsRefusesEveryUnit() {
    var heart = SchedulerHeart(now: 0, identity: 1, machine: PlainMachine())
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    for unit in [ExtendedVectorUnit.sve, .sme, .amx] {
      XCTAssertEqual(heart.extendedVectorFirstUse(unit, thread: 7, now: 1), .refused)
    }
    XCTAssertEqual(heart.extendedVectorSaveMask(of: 7), 0)
  }

  func testASwitchSavesOnlyUsedUnitsAndPublishesEveryIncomingMask() {
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    // Even a thread with no unit has its (empty) mask published, or the
    // units of the thread before it would stay usable.
    XCTAssertEqual(machine.taken(), [.restore(7), .restoreUnits(7, 0)])
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    _ = machine.taken()

    XCTAssertEqual(heart.wake(8, now: 2), .unchanged(thread: 7))
    XCTAssertEqual(heart.blockRunning(now: 3), .switched(from: 7, to: 8))
    XCTAssertEqual(
      machine.taken(), [.save(7), .saveUnits(7, sve), .restore(8), .restoreUnits(8, 0)])

    // The thread without units pays nothing on its way out; the other's
    // units come back after its ordinary frame.
    XCTAssertEqual(heart.wake(7, now: 4), .unchanged(thread: 8))
    XCTAssertEqual(heart.blockRunning(now: 5), .switched(from: 8, to: 7))
    XCTAssertEqual(machine.taken(), [.save(8), .restore(7), .restoreUnits(7, sve)])

    // Into idle the units are saved as well: the CPU may run anything next.
    XCTAssertEqual(heart.blockRunning(now: 6), .enteredIdle(from: 7))
    XCTAssertEqual(machine.taken(), [.save(7), .saveUnits(7, sve), .idle])
  }

  func testRemovingARunningThreadReleasesItsUnitsAfterTheFinalSwitch() {
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    _ = machine.taken()

    XCTAssertEqual(heart.remove(7, now: 2), .enteredIdle(from: 7))
    // The slot is already gone during the final transition, so no lazy save
    // is made; teardown follows that transition exactly once.
    XCTAssertEqual(machine.taken(), [.save(7), .idle, .release(7)])
    XCTAssertNil(heart.remove(7, now: 3))
    XCTAssertEqual(machine.taken(), [])
  }

  func testRemovingASleepingThreadReleasesItsUnitsWithoutASwitch() {
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    XCTAssertEqual(heart.wake(8, now: 2), .unchanged(thread: 7))
    XCTAssertEqual(heart.blockRunning(now: 3), .switched(from: 7, to: 8))
    _ = machine.taken()

    XCTAssertEqual(heart.remove(7, now: 4), .unchanged(thread: 8))
    XCTAssertEqual(machine.taken(), [.release(7)])
    XCTAssertNil(heart.extendedVectorSaveMask(of: 7))
  }

  func testAMigratedThreadIsRestoredWithItsUnitsOnTheOtherCPU() throws {
    let first = UnitMachine()
    let second = UnitMachine()
    var source = SchedulerHeart(now: 0, identity: 1, machine: first)
    var destination = SchedulerHeart(now: 0, identity: 2, machine: second)
    XCTAssertTrue(source.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(source.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(source.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    XCTAssertEqual(source.extendedVectorFirstUse(.sme, thread: 7, now: 1), .enabled)
    XCTAssertEqual(source.blockRunning(now: 2), .enteredIdle(from: 7))
    XCTAssertEqual(first.taken().suffix(3), [.save(7), .saveUnits(7, sve | sme), .idle])

    let migration = try XCTUnwrap(source.migrationSnapshot(7, now: 2))
    XCTAssertTrue(destination.canImportMigration(
      migration, now: 2, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    _ = first.taken()
    XCTAssertTrue(source.exportMigration(migration, now: 2))
    XCTAssertEqual(first.taken(), [])
    XCTAssertNotNil(destination.importMigration(
      migration, now: 2, jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true))
    XCTAssertEqual(destination.wake(7, now: 3), .leftIdle(to: 7))
    XCTAssertEqual(second.taken(), [.restore(7), .restoreUnits(7, sve | sme)])
    // No trap is owed on the new CPU: the units are the thread's already.
    XCTAssertEqual(destination.extendedVectorFirstUse(.sve, thread: 7, now: 4), .alreadyEnabled)
    XCTAssertEqual(second.taken(), [])
  }

  func testTheOutermostKernelBracketSavesAndRestoresTheThreadsUnits() {
    let machine = UnitMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 8, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    _ = machine.taken()

    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(machine.taken(), [.saveKernel(7, 0), .saveUnits(7, sve)])
    // A unit cannot be enabled from inside the bracket: no user code runs.
    XCTAssertEqual(heart.extendedVectorFirstUse(.sme, thread: 7, now: 2), .notRunning)
    // A nested bracket copies the ordinary state only: the units are out.
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(machine.taken(), [.saveKernel(7, 1)])
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 3), .nested(depth: 1))
    XCTAssertEqual(machine.taken(), [.restoreKernel(7, 1)])
    // The outermost exit brings the ordinary state back, then the units.
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 4), .completed(.unchanged(thread: 7)))
    XCTAssertEqual(machine.taken(), [.restoreKernel(7, 0), .restoreUnits(7, sve)])

    // A thread without units, and the idle context, have none copied.
    XCTAssertEqual(heart.wake(8, now: 5), .unchanged(thread: 7))
    XCTAssertEqual(heart.blockRunning(now: 6), .switched(from: 7, to: 8))
    _ = machine.taken()
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 7), .completed(.unchanged(thread: 8)))
    XCTAssertEqual(machine.taken(), [.saveKernel(8, 0), .restoreKernel(8, 0)])
    XCTAssertEqual(heart.blockRunning(now: 8), .enteredIdle(from: 8))
    _ = machine.taken()
    XCTAssertTrue(heart.enterKernelFloatingPoint())
    XCTAssertEqual(heart.leaveKernelFloatingPoint(now: 9), .completed(.remainedIdle))
    XCTAssertEqual(machine.taken(), [.saveKernel(0, 0), .restoreKernel(0, 0)])
  }

  func testTheAccountingAndMeasuringMachinesPassTheUnitsThrough() {
    let machine = UnitMachine()
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: SchedulerTargetMeter.storageWords)
    defer { words.deallocate() }
    words.initialize(repeating: 0)
    let meter = SchedulerTargetMeter(storage: words)!
    let accounted = CPUAccountingMachine(
      machine: machine, binding: NoBinding(), counter: StillCounter(), cpu: 0)
    let intervals = WorkIntervalAccountingMachine(
      machine: accounted, counter: StillCounter(), sink: NoSink(), cpu: 0, capacity: 1)
    var heart = SchedulerHeart(
      now: 0, identity: 1,
      machine: SchedulerTargetMachine(machine: intervals, clock: StillCounter(), meter: meter))
    XCTAssertTrue(heart.create(id: 7, qos: SchedClass.normal))
    XCTAssertEqual(heart.wake(7, now: 0), .leftIdle(to: 7))
    XCTAssertEqual(heart.extendedVectorFirstUse(.sve, thread: 7, now: 1), .enabled)
    XCTAssertEqual(heart.blockRunning(now: 2), .enteredIdle(from: 7))
    XCTAssertEqual(
      machine.taken(),
      [.restore(7), .restoreUnits(7, 0), .enable(.sve, 7, sve), .save(7), .saveUnits(7, sve), .idle])
    XCTAssertEqual(heart.remove(7, now: 3), .remainedIdle)
    XCTAssertEqual(machine.taken(), [.release(7)])
  }
}

private struct NoBinding: SchedulerCPUAccountingBinding {
  mutating func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? { nil }
  mutating func end(_ run: CPUTimeRun, counter: UInt64) -> Bool { false }
}

private struct NoSink: SchedulerWorkIntervalSink {
  mutating func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {}
}

private struct StillCounter: SchedulerCounterSource, SchedulerTargetClock {
  mutating func sample() -> UInt64 { 0 }
  mutating func monotonicNow() -> UInt64 { 0 }
  mutating func sharesProcess(_ from: UInt64, _ to: UInt64) -> Bool { true }
}
