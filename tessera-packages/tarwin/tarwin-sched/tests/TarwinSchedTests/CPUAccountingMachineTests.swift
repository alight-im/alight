import TarwinSched
import TarwinTime
import XCTest

private final class Counter: SchedulerCounterSource {
  var value: UInt64 = 100
  func sample() -> UInt64 {
    value += 7
    return value
  }
}

private final class Binding: SchedulerCPUAccountingBinding {
  enum Event: Equatable {
    case begin(thread: UInt64, cpu: Int, counter: UInt64)
    case end(counter: UInt64)
  }
  let laneStorage = UnsafeMutableBufferPointer<CPUTimeLane>.allocate(capacity: 1)
  let processStorage = UnsafeMutablePointer<ProcessCPUTime>.allocate(capacity: 1)
  let threadStorage = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: 8)
  var initializedMask: UInt8 = 0
  var activeThread: UInt64 = 0
  var events: [Event] = []
  var failBegin = false
  var failEnd = false

  init() {
    laneStorage.initialize(repeating: CPUTimeLane())
    processStorage.initialize(
      to: ProcessCPUTime(id: 1, frequency: 1_000_000_000, lanes: laneStorage)!)
  }

  deinit {
    processStorage.deinitialize(count: 1)
    for index in 0..<8 where initializedMask & (1 << index) != 0 {
      threadStorage.advanced(by: index).deinitialize(count: 1)
    }
    threadStorage.deallocate()
    processStorage.deallocate()
    laneStorage.deallocate()
  }

  func begin(thread: UInt64, cpu: Int, counter: UInt64) -> CPUTimeRun? {
    events.append(.begin(thread: thread, cpu: cpu, counter: counter))
    guard !failBegin, thread > 0, thread <= 8 else { return nil }
    let index = Int(thread - 1)
    let bit: UInt8 = 1 << index
    if initializedMask & bit == 0 {
      guard let clock = ThreadCPUTime(id: thread, process: 1) else { return nil }
      threadStorage.advanced(by: index).initialize(to: clock)
      initializedMask |= bit
    }
    guard let run = processStorage.pointee.begin(
      &threadStorage[index], on: cpu, counter: counter)
    else { return nil }
    activeThread = thread
    return run
  }

  func end(_ run: CPUTimeRun, counter: UInt64) -> Bool {
    events.append(.end(counter: counter))
    guard !failEnd, activeThread != 0 else { return false }
    let index = Int(activeThread - 1)
    guard processStorage.pointee.end(run, thread: &threadStorage[index], counter: counter)
    else { return false }
    activeThread = 0
    return true
  }
}

private final class FrameMachine: SchedulerMachine {
  enum Event: Equatable {
    case save(UInt64), restore(UInt64), idle
  }
  var events: [Event] = []
  func save(thread: UInt64) { events.append(.save(thread)) }
  func restore(thread: UInt64) { events.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() { events.append(.idle) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

final class CPUAccountingMachineTests: XCTestCase {
  private typealias Adapted = CPUAccountingMachine<FrameMachine, Binding, Counter>

  private func makeHeart() -> SchedulerHeart<Adapted> {
    let machine = FrameMachine()
    let binding = Binding()
    let counter = Counter()
    let adapted = Adapted(machine: machine, binding: binding, counter: counter, cpu: 0)
    return SchedulerHeart(now: 0, identity: 1, machine: adapted)
  }

  func testAccountingRunOpensAfterRestoreAndClosesBeforeSave() throws {
    let binding = Binding()
    let machine = FrameMachine()
    let adapted = Adapted(
      machine: machine, binding: binding, counter: Counter(), cpu: 0)
    var heart = SchedulerHeart(now: 0, identity: 1, machine: adapted)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))

    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(machine.events, [.restore(1)])
    XCTAssertEqual(binding.events, [.begin(thread: 1, cpu: 0, counter: 107)])

    machine.events.removeAll()
    binding.events.removeAll()
    XCTAssertEqual(heart.wake(2, now: 1), .switched(from: 1, to: 2))
    XCTAssertEqual(machine.events, [.save(1), .restore(2)])
    XCTAssertEqual(binding.events, [
      .end(counter: 114), .begin(thread: 2, cpu: 0, counter: 121),
    ])
  }

  func testDonatedExecutionIsOpenedAndClosedForCaller() throws {
    let binding = Binding()
    let adapted = Adapted(
      machine: FrameMachine(), binding: binding, counter: Counter(), cpu: 0)
    var heart = SchedulerHeart(now: 0, identity: 1, machine: adapted)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.background))
    XCTAssertEqual(heart.wake(2, now: 0), .leftIdle(to: 2))
    let waiting = try XCTUnwrap(heart.waitForService(9, now: 0))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    binding.events.removeAll()

    let loan = try XCTUnwrap(heart.call(9, waiting: waiting.receiver, now: 1) { true })
    XCTAssertEqual(binding.events.count, 2)
    guard case .end = binding.events[0],
      case .begin(let chargedThread, let chargedCPU, _) = binding.events[1]
    else { return XCTFail("donation did not close and reopen accounting") }
    XCTAssertEqual(chargedThread, 1)
    XCTAssertEqual(chargedCPU, 0)

    binding.events.removeAll()
    XCTAssertTrue(heart.reply(loan, now: 2) { true })
    XCTAssertEqual(binding.events.count, 2)
    guard case .end = binding.events[0],
      case .begin(let callerThread, _, _) = binding.events[1]
    else { return XCTFail("reply did not close and reopen accounting") }
    XCTAssertEqual(callerThread, 1)
  }

  func testExecutingOrChargingMismatchIsLatched() {
    let binding = Binding()
    var adapted = Adapted(
      machine: FrameMachine(), binding: binding, counter: Counter(), cpu: 0)
    adapted.beginCPUAccounting(executing: 8, charging: 7)
    XCTAssertFalse(adapted.accountingFailed)
    XCTAssertEqual(adapted.activeAccountingExecuting, 8)
    XCTAssertEqual(adapted.activeAccountingSubject, 7)

    adapted.endCPUAccounting(executing: 7, charging: 7)
    XCTAssertTrue(adapted.accountingFailed)
    XCTAssertTrue(adapted.hasActiveAccountingRun)
    XCTAssertEqual(adapted.activeAccountingExecuting, 8)

    adapted = Adapted(
      machine: FrameMachine(), binding: Binding(), counter: Counter(), cpu: 0)
    adapted.beginCPUAccounting(executing: 8, charging: 7)
    adapted.endCPUAccounting(executing: 8, charging: 6)
    XCTAssertTrue(adapted.accountingFailed)
    XCTAssertTrue(adapted.hasActiveAccountingRun)
  }

  func testZeroIdleTransitionWithOpenRunIsLatched() {
    var adapted = Adapted(
      machine: FrameMachine(), binding: Binding(), counter: Counter(), cpu: 0)
    adapted.beginCPUAccounting(executing: 1, charging: 1)
    XCTAssertFalse(adapted.accountingFailed)
    adapted.beginCPUAccounting(executing: 0, charging: 0)
    XCTAssertTrue(adapted.accountingFailed)
    XCTAssertTrue(adapted.hasActiveAccountingRun)
  }

  func testBindingFailureIsLatchedInsteadOfDropped() {
    let binding = Binding()
    binding.failEnd = true
    var adapted = Adapted(
      machine: FrameMachine(), binding: binding, counter: Counter(), cpu: 0)
    adapted.beginCPUAccounting(executing: 1, charging: 1)
    XCTAssertTrue(adapted.hasActiveAccountingRun)
    adapted.endCPUAccounting(executing: 1, charging: 1)
    XCTAssertTrue(adapted.accountingFailed)
    XCTAssertTrue(adapted.hasActiveAccountingRun)
  }
}
