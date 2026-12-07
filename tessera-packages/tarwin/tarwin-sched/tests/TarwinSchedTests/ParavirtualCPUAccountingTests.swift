import Synchronization
import TarwinTime
import XCTest

@testable import TarwinSched

private enum TestParavirtualBarrier: SchedulerParavirtualMemoryBarrier {
  static func memoryBarrier() {}
}

private final class ControlledPublication: @unchecked Sendable {
  static let shared = ControlledPublication()
  let publishOnce = Atomic<Int>(0)
  var records: ParavirtualStealRecords?

  func barrier() {
    guard publishOnce.load(ordering: .acquiring) != 0 else { return }
    publishOnce.store(0, ordering: .releasing)
    records?.publish(stolen: 20)
  }
}

private enum PublishingParavirtualBarrier: SchedulerParavirtualMemoryBarrier {
  static func memoryBarrier() { ControlledPublication.shared.barrier() }
}

private final class ParavirtualStealRecords {
  let memory: UnsafeMutableRawPointer
  let count: Int

  init(count: Int) {
    self.count = count
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64 * count, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64 * count)
  }

  deinit { memory.deallocate() }

  private func record(_ cpu: Int) -> UnsafeMutableRawPointer {
    memory.advanced(by: cpu * 64)
  }

  /// Publish exactly the x64 steal-time wire format: odd sequence around the
  /// payload and an even sequence increased by two after it.
  func publish(cpu: Int = 0, stolen: UInt64, preempted: Bool = false) {
    let record = record(cpu)
    let version = record.load(fromByteOffset: 8, as: UInt32.self) | 1
    record.storeBytes(of: version, toByteOffset: 8, as: UInt32.self)
    record.storeBytes(of: stolen, as: UInt64.self)
    record.storeBytes(of: preempted ? 1 : 0, toByteOffset: 16, as: UInt8.self)
    record.storeBytes(of: version &+ 1, toByteOffset: 8, as: UInt32.self)
  }

  func makeSequenceOdd(cpu: Int = 0) {
    let record = record(cpu)
    let version = record.load(fromByteOffset: 8, as: UInt32.self)
    record.storeBytes(of: version | 1, toByteOffset: 8, as: UInt32.self)
  }
}

private final class ParavirtualAccountingFixture {
  typealias Binding = ParavirtualSchedulerCPUAccountingBinding<TestParavirtualBarrier>

  let cpuCount: Int
  let bindingSlots: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>
  let bindingIndex: UnsafeMutableBufferPointer<Int>
  let chargeSlots: UnsafeMutableBufferPointer<ParavirtualCPUChargeSlot>
  let statePointer: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>
  let processLanes: UnsafeMutableBufferPointer<CPUTimeLane>
  let processClock: UnsafeMutablePointer<ProcessCPUTime>
  let threadClocks: UnsafeMutablePointer<ThreadCPUTime>
  let threadCapacity = 8
  var initializedThreads: UInt8 = 0
  let records: ParavirtualStealRecords

  init(cpuCount: Int = 1) {
    self.cpuCount = cpuCount
    records = ParavirtualStealRecords(count: cpuCount)
    bindingSlots = .allocate(capacity: 8)
    bindingIndex = .allocate(capacity: 8)
    chargeSlots = .allocate(capacity: cpuCount)
    processLanes = .allocate(capacity: cpuCount)
    processClock = .allocate(capacity: 1)
    threadClocks = .allocate(capacity: threadCapacity)
    statePointer = .allocate(capacity: 1)

    bindingSlots.initialize(repeating: CPUAccountingBindingSlot())
    bindingIndex.initialize(repeating: -1)
    chargeSlots.initialize(repeating: ParavirtualCPUChargeSlot())
    processLanes.initialize(repeating: CPUTimeLane())

    let directory = unsafe FixedCPUAccountingBinding(storage: bindingSlots, index: bindingIndex)
    guard let chargeMachine = unsafe ParavirtualCPUChargeMachine(storage: chargeSlots),
      let process = ProcessCPUTime(
        id: 1, frequency: ParavirtualCPUChargeLane.frequency, lanes: processLanes)
    else { fatalError("valid paravirtual accounting fixture refused") }
    statePointer.initialize(to: ParavirtualSchedulerCPUAccountingState(
      directory: directory, chargeMachine: chargeMachine))
    processClock.initialize(to: process)
  }

  deinit {
    processClock.deinitialize(count: 1)
    processClock.deallocate()
    for index in 0..<threadCapacity where initializedThreads & (1 << index) != 0 {
      threadClocks.advanced(by: index).deinitialize(count: 1)
    }
    threadClocks.deallocate()
    processLanes.deallocate()
    statePointer.deinitialize(count: 1)
    statePointer.deallocate()
    chargeSlots.deallocate()
    bindingIndex.deallocate()
    bindingSlots.deallocate()
  }

  func makeBinding() -> Binding {
    unsafe Binding(state: statePointer)
  }

  func lane(cpu: Int = 0) -> ParavirtualStealLane {
    guard let lane = unsafe ParavirtualStealLane(
      cpu: UInt64(cpu), cpuCount: UInt64(cpuCount), format: .x64,
      record: UnsafeRawPointer(records.memory.advanced(by: cpu * 64)))
    else { fatalError("valid steal lane refused") }
    return lane
  }

  @discardableResult
  func bindThread(_ thread: UInt64) -> Bool {
    guard thread > 0, thread <= UInt64(threadCapacity) else { return false }
    let index = Int(thread - 1)
    let bit = UInt8(1) << index
    if initializedThreads & bit == 0 {
      guard let clock = ThreadCPUTime(id: thread, process: 1) else { return false }
      threadClocks.advanced(by: index).initialize(to: clock)
      initializedThreads |= bit
    }
    var binding = makeBinding()
    return unsafe binding.bind(
      thread: thread, process: 1,
      threadClock: threadClocks.advanced(by: index), processClock: processClock)
  }

  func threadNanoseconds(_ thread: UInt64, liveSample: UInt64? = nil) -> UInt64? {
    let index = Int(thread - 1)
    return processClock.pointee.threadNanoseconds(threadClocks[index]) { _ in liveSample }
  }

  func admit(cpu: Int = 0, at monotonic: UInt64) {
    var binding = makeBinding()
    XCTAssertEqual(binding.admit(cpu: cpu, lane: lane(cpu: cpu), at: monotonic), .admitted)
  }
}

private final class ParavirtualTestMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private final class ManualMonotonicCounter: SchedulerCounterSource {
  var value: UInt64
  init(_ value: UInt64) { self.value = value }
  func sample() -> UInt64 { value }
}

private final class IntervalSliceSink: SchedulerWorkIntervalSink {
  struct Slice: Equatable {
    var thread: UInt64
    var from: UInt64
    var to: UInt64
    var cpu: Int
    var capacity: UInt32
  }
  var slices: [Slice] = []
  func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {
    slices.append(Slice(
      thread: thread, from: fromCounter, to: toCounter, cpu: cpu, capacity: capacity))
  }
}

final class ParavirtualCPUAccountingTests: XCTestCase {
  /// Section 23.7: stolen time is charged to no thread. A 100 ns execution
  /// interval with 40 host-stolen ns commits only the 60 ns the virtual CPU
  /// actually ran to the process and thread clocks.
  func testStolenTimeIsChargedToNoThread() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 50)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()

    let run = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))
    fixture.records.publish(stolen: 40)
    XCTAssertTrue(binding.end(run, counter: 200))
    XCTAssertEqual(fixture.threadNanoseconds(1), 60)
    XCTAssertNil(binding.accountingFailure)
  }

  /// Scheduler handoff and idle time are consumed as uncharged occupancy at
  /// the incoming boundary. Without that consumption, a later thread's
  /// baseline would incorrectly include the time between two runs.
  func testIdleAndHandoffTimeNeverEntersTheNextRun() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()

    let first = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))
    XCTAssertTrue(binding.end(first, counter: 200))
    let second = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 350))
    XCTAssertTrue(binding.end(second, counter: 450))

    // Two 100 ns host-run executions are charged; the intervening 150 ns
    // idle/handoff interval is consumed but appears in neither run.
    XCTAssertEqual(fixture.threadNanoseconds(1), 200)
  }

  /// The steal record is a lifetime counter. Admission establishes its
  /// baseline, so theft that happened before the scheduler accounting epoch
  /// is never charged against the first interval.
  func testPreAccountingStealTimeIsNeverCharged() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.records.publish(stolen: 9_000)
    fixture.admit(at: 20)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()

    let run = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))
    XCTAssertTrue(binding.end(run, counter: 200))
    XCTAssertEqual(fixture.threadNanoseconds(1), 100)
  }

  /// The adapter works at the real scheduler-machine accounting boundary.
  /// `executing` remains the architectural worker while `charging` is the
  /// scheduling-context subject, preserving synchronous-IPC donation identity.
  func testSchedulerMachineBoundaryChargesTheDonationSubjectExactly() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 0)
    XCTAssertTrue(fixture.bindThread(7))
    let counter = ManualMonotonicCounter(50)
    var machine = CPUAccountingMachine(
      machine: ParavirtualTestMachine(), binding: fixture.makeBinding(),
      counter: counter, cpu: 0)

    machine.beginCPUAccounting(executing: 8, charging: 7)
    XCTAssertEqual(machine.activeAccountingExecuting, 8)
    XCTAssertEqual(machine.activeAccountingSubject, 7)
    counter.value = 150
    fixture.records.publish(stolen: 25)
    machine.endCPUAccounting(executing: 8, charging: 7)

    XCTAssertFalse(machine.accountingFailed)
    XCTAssertEqual(fixture.threadNanoseconds(7), 75)
  }

  /// Paravirtual CPU clocks and WorkInterval execution slices use different
  /// counter evidence. The dual-counter adapter sends the Monotonic boundary
  /// to steal accounting while preserving the invariant-counter pair for the
  /// interval owner; neither owner receives the other's clock units.
  func testDualCounterAdapterSeparatesChargeBoundariesFromInvariantWorkSlices() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 0)
    XCTAssertTrue(fixture.bindThread(7))
    let accounting = ManualMonotonicCounter(100)
    let invariant = ManualMonotonicCounter(1_000)
    let sink = IntervalSliceSink()
    var machine = DualCounterCPUWorkIntervalAccountingMachine(
      machine: ParavirtualTestMachine(), binding: fixture.makeBinding(),
      accountingCounter: accounting, workCounter: invariant,
      sink: sink, cpu: 0, capacity: 800)

    machine.beginCPUAccounting(executing: 8, charging: 7)
    fixture.records.publish(stolen: 30)
    accounting.value = 200
    invariant.value = 1_100
    machine.endCPUAccounting(executing: 8, charging: 7)

    XCTAssertFalse(machine.accountingFailed)
    XCTAssertEqual(fixture.threadNanoseconds(7), 70)
    XCTAssertEqual(sink.slices, [
      IntervalSliceSink.Slice(thread: 8, from: 1_000, to: 1_100, cpu: 0, capacity: 800)
    ])
  }

  /// A publication caught inside one consistent-copy attempt consumes no
  /// interval, so the same boundary retried at the same instant uses the
  /// completed host evidence exactly once. The test barrier publishes only
  /// during the first read; the bounded retry then observes stolen time 20
  /// and charges the remaining 80 of the 100 ns interval.
  func testTornPublicationIsRetriedAtTheSameBoundary() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = unsafe ParavirtualSchedulerCPUAccountingBinding<PublishingParavirtualBarrier>(
      state: fixture.statePointer)
    let run = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))

    ControlledPublication.shared.records = fixture.records
    ControlledPublication.shared.publishOnce.store(1, ordering: .releasing)
    XCTAssertTrue(binding.end(run, counter: 200))
    XCTAssertEqual(fixture.threadNanoseconds(1), 80)
    XCTAssertNil(binding.accountingFailure)
    ControlledPublication.shared.records = nil
  }

  /// A torn host publication is exact no-evidence. The boundary fails closed,
  /// no process time is invented, and the shared state preserves the precise
  /// charge refusal rather than collapsing it into an unnamed binding error.
  func testTornStealEvidenceFailsClosedWithoutInventingTime() throws {
    let fixture = ParavirtualAccountingFixture()
    fixture.admit(at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()
    let run = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))

    fixture.records.makeSequenceOdd()
    XCTAssertFalse(binding.end(run, counter: 200))
    // With no live charge sample the clock honestly has no exact value. At
    // the run's opening cursor it reads zero, proving the refused boundary
    // committed no time either.
    XCTAssertNil(fixture.threadNanoseconds(1))
    XCTAssertEqual(fixture.threadNanoseconds(1, liveSample: 0), 0)
    guard case .endChargeRefused(let thread, let refusal) = binding.accountingFailure else {
      return XCTFail("missing exact end refusal evidence")
    }
    XCTAssertEqual(thread, 1)
    XCTAssertEqual(refusal, .unavailable)

    // The scheduler machine latches accounting failure at an unrecoverable
    // execution boundary; later operations cannot silently resume a partial
    // clock after evidence was missing at that boundary.
    XCTAssertFalse(binding.end(run, counter: 200))
  }

  /// Handles on different processors name one pinned machine-wide state, but
  /// each virtual CPU keeps its own charge lane. This is the migration-safe
  /// composition shape: object identity and steal ownership are global while
  /// host evidence remains CPU-local.
  func testSharedHandlesKeepCPUChargeLanesDistinct() throws {
    let fixture = ParavirtualAccountingFixture(cpuCount: 2)
    fixture.admit(cpu: 0, at: 0)
    fixture.admit(cpu: 1, at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    XCTAssertTrue(fixture.bindThread(2))
    var firstCPU = fixture.makeBinding()
    var secondCPU = fixture.makeBinding()

    let first = try XCTUnwrap(firstCPU.begin(thread: 1, cpu: 0, counter: 100))
    let second = try XCTUnwrap(secondCPU.begin(thread: 2, cpu: 1, counter: 100))
    fixture.records.publish(cpu: 0, stolen: 40)
    fixture.records.publish(cpu: 1, stolen: 80)
    XCTAssertTrue(firstCPU.end(first, counter: 200))
    XCTAssertTrue(secondCPU.end(second, counter: 200))

    // Both boundaries elapsed 100 ns. Each lane subtracts only its own host
    // theft, so neither CPU's evidence leaks into the other's process clock.
    XCTAssertEqual(fixture.threadNanoseconds(1), 60)
    XCTAssertEqual(fixture.threadNanoseconds(2), 20)
  }

  /// The machine-wide directory is what makes migration exact: after a run
  /// closes on one virtual CPU, the same thread binding can open on another
  /// without rebinding or copying its clock ownership. Each side still uses
  /// its own steal lane.
  func testMigrationReusesOneBindingAcrossChargeLanes() throws {
    let fixture = ParavirtualAccountingFixture(cpuCount: 2)
    fixture.admit(cpu: 0, at: 0)
    fixture.admit(cpu: 1, at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()

    let onFirst = try XCTUnwrap(binding.begin(thread: 1, cpu: 0, counter: 100))
    fixture.records.publish(cpu: 0, stolen: 10)
    XCTAssertTrue(binding.end(onFirst, counter: 200))
    let onSecond = try XCTUnwrap(binding.begin(thread: 1, cpu: 1, counter: 300))
    fixture.records.publish(cpu: 1, stolen: 70)
    XCTAssertTrue(binding.end(onSecond, counter: 400))

    // CPU 0 contributes 90 ns and CPU 1 contributes 30 ns; migration itself
    // neither resets the clock nor carries one lane's stolen time across.
    XCTAssertEqual(fixture.threadNanoseconds(1), 120)
  }

  /// A CPU with no proven steal lane has no accounting evidence. Operations
  /// there fail closed instead of borrowing another lane's record.
  func testUnadmittedCPUFailsClosed() {
    let fixture = ParavirtualAccountingFixture(cpuCount: 2)
    fixture.admit(cpu: 0, at: 0)
    XCTAssertTrue(fixture.bindThread(1))
    var binding = fixture.makeBinding()
    XCTAssertNil(binding.begin(thread: 1, cpu: 1, counter: 100))
    guard case .beginChargeRefused(_, let refusal) = binding.accountingFailure else {
      return XCTFail("unadmitted CPU did not produce exact refusal evidence")
    }
    XCTAssertEqual(refusal, .unadmitted)
  }

  /// Begin/end cost is direct lane and hash-slot work. Repeating the same
  /// accounting boundary against a 16-CPU and a 4,096-CPU machine exercises
  /// the population-independent behavior without measuring boot-time table
  /// initialization, which is legitimately linear in pinned machine storage.
  func testAccountingBoundaryBenchmarkIsIndependentOfMachineCPUCount() {
    for cpuCount in [16, 4_096] {
      let fixture = ParavirtualAccountingFixture(cpuCount: cpuCount)
      fixture.admit(at: 0)
      XCTAssertTrue(fixture.bindThread(1))
      var binding = fixture.makeBinding()
      var now = UInt64(0)
      measureOperations {
        for _ in 0..<256 {
          now += 10
          guard let run = binding.begin(thread: 1, cpu: 0, counter: now) else {
            XCTFail("benchmark begin refused")
            return
          }
          now += 10
          XCTAssertTrue(binding.end(run, counter: now))
        }
      }
      XCTAssertNil(binding.accountingFailure)
    }
  }
}
