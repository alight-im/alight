import TarwinSched
import XCTest

private final class WorkIntervalRecorder {
  enum Event: Equatable {
    case save(UInt64), restore(UInt64), idle
    case begin(executing: UInt64, charging: UInt64)
    case end(executing: UInt64, charging: UInt64)
    case slice(thread: UInt64, from: UInt64, to: UInt64, cpu: Int, capacity: UInt32)
  }

  var events: [Event] = []
  var counter: UInt64 = 100
  var nextCounter: UInt64?

  func sample() -> UInt64 {
    if let nextCounter {
      let value = nextCounter
      self.nextCounter = nil
      counter = value
      return value
    }
    counter += 7
    return counter
  }
}

private final class WorkIntervalCounter: SchedulerCounterSource {
  let recorder: WorkIntervalRecorder
  init(recorder: WorkIntervalRecorder) { self.recorder = recorder }
  func sample() -> UInt64 { recorder.sample() }
}

private final class WorkIntervalSink: SchedulerWorkIntervalSink {
  let recorder: WorkIntervalRecorder
  var slices = 0
  var recordEvents = true
  init(recorder: WorkIntervalRecorder) { self.recorder = recorder }
  func workIntervalSlice(
    thread: UInt64, fromCounter: UInt64, toCounter: UInt64, cpu: Int, capacity: UInt32
  ) {
    slices += 1
    if recordEvents {
      recorder.events.append(
        .slice(thread: thread, from: fromCounter, to: toCounter, cpu: cpu, capacity: capacity))
    }
  }
}

private final class WorkIntervalFrameMachine: SchedulerMachine {
  let recorder: WorkIntervalRecorder
  init(recorder: WorkIntervalRecorder) { self.recorder = recorder }
  func save(thread: UInt64) { recorder.events.append(.save(thread)) }
  func restore(thread: UInt64) { recorder.events.append(.restore(thread)) }
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() { recorder.events.append(.idle) }
  func endCPUAccounting(executing: UInt64, charging: UInt64) {
    recorder.events.append(.end(executing: executing, charging: charging))
  }
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    recorder.events.append(.begin(executing: executing, charging: charging))
  }
}

final class WorkIntervalAccountingMachineTests: XCTestCase {
  private typealias Adapted = WorkIntervalAccountingMachine<
    WorkIntervalFrameMachine, WorkIntervalCounter, WorkIntervalSink
  >

  private func makeMachine(recorder: WorkIntervalRecorder) -> Adapted {
    Adapted(
      machine: WorkIntervalFrameMachine(recorder: recorder),
      counter: WorkIntervalCounter(recorder: recorder),
      sink: WorkIntervalSink(recorder: recorder), cpu: 2, capacity: 800)
  }

  func testSlicesCloseBeforeTheOutgoingFrameSaveAndOpenAfterRestore() {
    let recorder = WorkIntervalRecorder()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: makeMachine(recorder: recorder))
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.create(id: 2, qos: SchedClass.interactive))

    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    XCTAssertEqual(recorder.events, [
      .restore(1), .begin(executing: 1, charging: 1),
    ])

    recorder.events.removeAll()
    XCTAssertEqual(heart.wake(2, now: 1), .switched(from: 1, to: 2))
    XCTAssertEqual(recorder.events, [
      .end(executing: 1, charging: 1),
      .slice(thread: 1, from: 107, to: 114, cpu: 2, capacity: 800),
      .save(1), .restore(2), .begin(executing: 2, charging: 2),
    ])
  }

  func testDonatedExecutionChargesTheExecutingWorkerToTheInterval() {
    let recorder = WorkIntervalRecorder()
    var machine = makeMachine(recorder: recorder)
    machine.beginCPUAccounting(executing: 8, charging: 7)
    machine.endCPUAccounting(executing: 8, charging: 7)
    XCTAssertFalse(machine.accountingFailed)
    XCTAssertEqual(recorder.events, [
      .begin(executing: 8, charging: 7),
      .end(executing: 8, charging: 7),
      .slice(thread: 8, from: 107, to: 114, cpu: 2, capacity: 800),
    ])
  }

  func testMismatchedOrNestedRunsLatchInsteadOfChargingTwice() {
    let recorder = WorkIntervalRecorder()
    var machine = makeMachine(recorder: recorder)
    machine.beginCPUAccounting(executing: 8, charging: 7)
    machine.endCPUAccounting(executing: 8, charging: 8)
    XCTAssertTrue(machine.accountingFailed)
    XCTAssertTrue(machine.hasActiveWorkIntervalSlice)
    XCTAssertEqual(recorder.events.filter {
      if case .slice = $0 { return true }
      return false
    }.count, 0)

    var nested = makeMachine(recorder: recorder)
    nested.beginCPUAccounting(executing: 8, charging: 7)
    nested.beginCPUAccounting(executing: 8, charging: 7)
    XCTAssertTrue(nested.accountingFailed)
  }

  func testCounterRegressionLatchesInsteadOfChargingBackwards() {
    let recorder = WorkIntervalRecorder()
    var machine = makeMachine(recorder: recorder)
    machine.beginCPUAccounting(executing: 8, charging: 7)
    recorder.nextCounter = 1
    machine.endCPUAccounting(executing: 8, charging: 7)
    XCTAssertTrue(machine.accountingFailed)
    XCTAssertTrue(machine.hasActiveWorkIntervalSlice)
    XCTAssertEqual(recorder.events.filter {
      if case .slice = $0 { return true }
      return false
    }.count, 0)
  }

  func testWorkIntervalSliceAccountingBenchmark() {
    var machine = makeMachine(recorder: WorkIntervalRecorder())
    machine.sink.recordEvents = false
    measureOperations {
      for _ in 0..<1_024 {
        machine.beginCPUAccounting(executing: 8, charging: 7)
        machine.endCPUAccounting(executing: 8, charging: 7)
      }
    }
  }
}
