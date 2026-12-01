import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import XCTest

private struct RingBackendProbe: PortRingBackend, PortNotifications {
  var signalResult = SignalRingArmResult(status: .armed, wake: 0)
  var timerResult = TimerArmResult.armed
  var writeOutcome = RingOperationOutcome.success(result0: 24, result1: 2)
  var readOutcome = RingOperationOutcome.success(result0: 32, result1: 1)
  var callOutcome = RingOperationOutcome.submitted
  var signal: (object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64)?
  var timer: (object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool, key: UInt64)?
  var write: (object: UInt64, bytes: UInt64, handles: UInt64, key: UInt64)?
  var read: (object: UInt64, bytes: UInt64, handles: UInt64, key: UInt64)?
  var call: (object: UInt64, parameters: UInt64, deadline: UInt64, key: UInt64)?
  var wakes: [UInt64] = []
  var events: [PortQueueEvent] = []

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    signal = (object, mask, mode, key)
    return signalResult
  }

  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    timer = (object, first, period, slack, wake, key)
    return timerResult
  }

  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: borrowing HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    write = (object, message.byteCount, message.handleCount, key)
    return writeOutcome
  }

  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: borrowing HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    read = (object, message.byteCount, message.handleCount, key)
    return readOutcome
  }

  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: borrowing HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    call = (object, parameterBlock, deadline, key)
    return callOutcome
  }

  mutating func portEvent(_ event: PortQueueEvent) { events.append(event) }
  mutating func wakeOne(port: UInt64) { wakes.append(port) }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private func ringCapture<R>(
  _ record: borrowing RingRecord,
  _ body: (inout CorePortRingWork<RingBackendProbe>, inout CompletionPort, borrowing HandleTable) -> R
) -> R {
  let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
  slab.initialize(repeating: PortSlot())
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  var table = HandleTable(storage: cells, salt: 1)!
  defer {
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }
  var queue = CompletionPort(storage: slab)!
  var work = CorePortRingWork(backend: RingBackendProbe())
  return body(&work, &queue, table)
}

private func submissionRecord(
  _ opcode: UInt32, object: UInt64 = 9, deadline: UInt64 = 0, key: UInt64 = 77,
  _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0
) -> RingRecord {
  PortSubmissionFrame(
    key: key, opcode: opcode, object: object, deadline: deadline,
    argument0: a0, argument1: a1, argument2: a2, argument3: a3
  ).record()
}

final class RingExecutionTests: XCTestCase {
  func testSignalSubmissionDispatchesAndWakeIsForwarded() {
    let record = submissionRecord(1, object: 44, key: 88, 5, 1)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.signal?.object, 44)
      XCTAssertEqual(work.backend.signal?.mask, 5)
      XCTAssertEqual(work.backend.signal?.mode, .level)
      XCTAssertEqual(work.backend.signal?.key, 88)
      XCTAssertEqual(queue.available, 0)
      // No backend wake means no waiter notification here; success ownership
      // has moved to the backend and the record is still consumed.
      XCTAssertEqual(work.backend.wakes, [])
    }

    ringCapture(record) { work, queue, table in
      work.backend.signalResult = SignalRingArmResult(status: .armed, wake: 1)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.wakes, [99])
    }
  }

  func testSignalRejectionCompletesWithSignalKindAndMappedError() {
    let record = submissionRecord(1, object: 44, key: 88, 5, 0)
    ringCapture(record) { work, queue, table in
      work.backend.signalResult = SignalRingArmResult(status: .denied, wake: 0)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("signal error completion missing") }
      XCTAssertEqual(packet.key, 88)
      XCTAssertEqual(packet.kind, 1)
      XCTAssertEqual(packet.error, 4)
      XCTAssertEqual(packet.timestamp, 100)
      XCTAssertEqual(work.backend.wakes, [99])
    }
  }

  func testTimerSubmissionDispatchesAndRejectionUsesTimerKind() {
    let record = submissionRecord(3, object: 45, key: 89, 1000, 7, 50, 1)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.timer?.object, 45)
      XCTAssertEqual(work.backend.timer?.first, 1000)
      XCTAssertEqual(work.backend.timer?.period, 50)
      XCTAssertEqual(work.backend.timer?.slack, 7)
      XCTAssertEqual(work.backend.timer?.wake, true)
      XCTAssertEqual(queue.available, 0)
    }
    ringCapture(record) { work, queue, table in
      work.backend.timerResult = .notEntitled
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("timer error completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error)], [89, 2, 5])
    }
  }

  func testMalformedAndUnknownRecordsFailClosedWithCompletions() {
    var malformed = submissionRecord(1, object: 4, key: 93, 1, 0)
    malformed.words[3] = 1
    ringCapture(malformed) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: malformed, table: table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("malformed completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.error), UInt64(packet.kind)], [93, 1, 0])
    }
    let foreign = submissionRecord(0x0200_0001, object: 4)
    ringCapture(foreign) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: foreign, table: table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("foreign completion missing") }
      XCTAssertEqual([UInt64(packet.error), packet.detail], [10, 0x0200_0001])
    }
  }

  func testChannelOperationsDispatchAndCompleteWithIoKind() {
    let writeRecord = submissionRecord(4, object: 55, key: 90, 1000, 24, 2000, 2)
    ringCapture(writeRecord) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: writeRecord, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.write?.object, 55)
      XCTAssertEqual(work.backend.write?.bytes, 24)
      XCTAssertEqual(work.backend.write?.handles, 2)
      guard let packet = queue.take() else { return XCTFail("write completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error), packet.result0, packet.result1], [90, 3, 0, 24, 2])
      XCTAssertEqual(work.backend.wakes, [99])
    }

    let readRecord = submissionRecord(5, object: 55, key: 91, 3000, 64, 4000, 4)
    ringCapture(readRecord) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: readRecord, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.read?.object, 55)
      guard let packet = queue.take() else { return XCTFail("read completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), packet.result0, packet.result1], [91, 3, 32, 1])
    }
  }

  func testBackendCapacityLeavesRecordUnconsumed() {
    let record = submissionRecord(4, object: 55, key: 90, 1000, 24, 0, 0)
    ringCapture(record) { work, queue, table in
      work.backend.writeOutcome = .capacity
      XCTAssertFalse(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      XCTAssertNil(queue.take())
      XCTAssertEqual(work.backend.wakes, [])
    }
  }

  func testChannelCallDispatchesDeadlineAndSubmittedOwnsFutureCompletion() {
    let record = submissionRecord(6, object: 56, deadline: 999, key: 92, 4096, 64)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.call?.object, 56)
      XCTAssertEqual(work.backend.call?.parameters, 4096)
      XCTAssertEqual(work.backend.call?.deadline, 999)
      XCTAssertNil(queue.take())
    }
    ringCapture(record) { work, queue, table in
      work.backend.callOutcome = .failure(25)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("call terminal completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error)], [92, 10, 25])
    }
  }
}
