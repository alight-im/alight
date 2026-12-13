import Dispatch
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

private struct RingBackendProbe: PortRingBackend, PortNotifications, ~Copyable {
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
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    signal = (object, mask, mode, key)
    return signalResult
  }

  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    timer = (object, first, period, slack, wake, key)
    return timerResult
  }

  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    write = (object, message.byteCount, message.handleCount, key)
    return writeOutcome
  }

  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    read = (object, message.byteCount, message.handleCount, key)
    return readOutcome
  }

  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    call = (object, parameterBlock, deadline, key)
    return callOutcome
  }

  /// Stands in for a file or network backend: it carries exactly one call,
  /// reserves its completion in the ring's own port while that port is held,
  /// and finishes it later.
  var carriedCall: UInt64 = TarwinCall.fileRead
  var refusal: UInt32 = 0
  var submitted: PortCallSubmission?
  var submitter: (process: UInt64, port: UInt64)?
  var reserved: [PortOperation] = []

  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    submitted = call
    submitter = (process, port)
    guard call.call == carriedCall else { return .unsupported(call.call) }
    guard refusal == 0 else { return RingCallOutcome(kind: 3, outcome: .failure(refusal)) }
    guard
      let operation = queue.reserve(
        object: call.operand0, key: call.key, kind: 3,
        owner: OperationHandle(process: process, name: call.operand0))
    else { return RingCallOutcome(kind: 3, outcome: .capacity) }
    reserved.append(operation)
    return RingCallOutcome(kind: 3, outcome: .submitted)
  }

  mutating func portEvent(_ event: PortQueueEvent) { events.append(event) }
  mutating func wakeOne(port: UInt64) { wakes.append(port) }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private func ringCapture<R>(
  _ record: borrowing RingRecord,
  _ body: (inout CorePortRingWork<RingBackendProbe>, inout CompletionPort, inout HandleTable) -> R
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
  return body(&work, &queue, &table)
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
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.signal?.object, 44)
      XCTAssertEqual(work.backend.signal?.mask, 5)
      XCTAssertEqual(work.backend.signal?.mode, .repeating)
      XCTAssertEqual(work.backend.signal?.key, 88)
      XCTAssertEqual(queue.available, 0)
      // No backend wake means no waiter notification here; success ownership
      // has moved to the backend and the record is still consumed.
      XCTAssertEqual(work.backend.wakes, [])
    }

    ringCapture(record) { work, queue, table in
      work.backend.signalResult = SignalRingArmResult(status: .armed, wake: 3)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      // Three ordered completions becoming visible wake three members of the
      // port work pool, even though one backend callback produced the edge.
      XCTAssertEqual(work.backend.wakes, [99, 99, 99])
    }
  }

  func testSignalRejectionCompletesWithSignalKindAndMappedError() {
    let record = submissionRecord(1, object: 44, key: 88, 5, 0)
    ringCapture(record) { work, queue, table in
      work.backend.signalResult = SignalRingArmResult(status: .denied, wake: 0)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("signal error completion missing") }
      XCTAssertEqual(packet.key, 88)
      XCTAssertEqual(packet.kind, 1)
      XCTAssertEqual(packet.error, 4)
      XCTAssertEqual(packet.timestamp, 100)
      XCTAssertEqual(work.backend.wakes, [99])
    }
  }

  func testSignalCapacityRefusalCompletesOutOfMemory() {
    let record = submissionRecord(1, object: 44, key: 88, 5, 0)
    ringCapture(record) { work, queue, table in
      work.backend.signalResult = SignalRingArmResult(status: .limit, wake: 0)
      _ = work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue)
      XCTAssertEqual(queue.take()?.error, 30)
    }
  }

  func testTimerSubmissionDispatchesAndRejectionUsesTimerKind() {
    let record = submissionRecord(3, object: 45, key: 89, 1000, 7, 50, 1)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.timer?.object, 45)
      XCTAssertEqual(work.backend.timer?.first, 1000)
      XCTAssertEqual(work.backend.timer?.period, 50)
      XCTAssertEqual(work.backend.timer?.slack, 7)
      XCTAssertEqual(work.backend.timer?.wake, true)
      XCTAssertEqual(queue.available, 0)
    }
    ringCapture(record) { work, queue, table in
      work.backend.timerResult = .notEntitled
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("timer error completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error)], [89, 2, 5])
    }
  }

  func testTimerCapacityRefusalCompletesOutOfMemory() {
    let record = submissionRecord(3, object: 45, key: 89, 1000, 7, 50, 1)
    ringCapture(record) { work, queue, table in
      work.backend.timerResult = .limit
      _ = work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue)
      XCTAssertEqual(queue.take()?.error, 30)
    }
  }

  func testMalformedAndUnknownRecordsFailClosedWithCompletions() {
    var malformed = submissionRecord(1, object: 4, key: 93, 1, 0)
    malformed.words[3] = 1
    ringCapture(malformed) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: malformed, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("malformed completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.error), UInt64(packet.kind)], [93, 1, 0])
    }
    let foreign = submissionRecord(0x0200_0001, object: 4)
    ringCapture(foreign) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: foreign, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("foreign completion missing") }
      XCTAssertEqual([UInt64(packet.error), packet.detail], [10, 0x0200_0001])
    }
    let zero = submissionRecord(0, object: 0, key: 94)
    ringCapture(zero) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: zero, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("opcode-zero completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.error), packet.detail], [94, 10, 0])
    }
  }

  func testChannelOperationsDispatchAndCompleteWithIoKind() {
    let writeRecord = submissionRecord(4, object: 55, key: 90, 1000, 24, 2000, 2)
    ringCapture(writeRecord) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: writeRecord, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.write?.object, 55)
      XCTAssertEqual(work.backend.write?.bytes, 24)
      XCTAssertEqual(work.backend.write?.handles, 2)
      guard let packet = queue.take() else { return XCTFail("write completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error), packet.result0, packet.result1], [90, 3, 0, 24, 2])
      XCTAssertEqual(work.backend.wakes, [99])
    }

    let readRecord = submissionRecord(5, object: 55, key: 91, 3000, 64, 4000, 4)
    ringCapture(readRecord) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: readRecord, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.read?.object, 55)
      guard let packet = queue.take() else { return XCTFail("read completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), packet.result0, packet.result1], [91, 3, 32, 1])
    }
  }

  func testBackendCapacityLeavesRecordUnconsumed() {
    let record = submissionRecord(4, object: 55, key: 90, 1000, 24, 0, 0)
    ringCapture(record) { work, queue, table in
      work.backend.writeOutcome = .capacity
      XCTAssertFalse(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      XCTAssertNil(queue.take())
      XCTAssertEqual(work.backend.wakes, [])
    }
  }

  /// A backend that cannot take its observer or timer lock under the port's
  /// answers busy: nothing completes, the record stays for a later turn, and
  /// the port is owed that turn without the process entering again.
  func testABusyBackendLeavesTheRecordAndAsksForAnotherTurn() {
    let wait = submissionRecord(1, object: 44, key: 88, 5, 0)
    let timer = submissionRecord(2, object: 45, key: 89, 1000)
    for record in [wait, timer] {
      ringCapture(record) { work, queue, table in
        work.backend.signalResult = SignalRingArmResult(status: .busy, wake: 0)
        work.backend.timerResult = .busy
        XCTAssertFalse(
          work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
        XCTAssertNil(queue.take())
        XCTAssertEqual(work.backend.wakes, [])
        XCTAssertEqual(work.backend.events, [.scheduleTurn(99)])
        // The turn that finds the lock free carries the same record out.
        work.backend.signalResult = SignalRingArmResult(status: .armed, wake: 0)
        work.backend.timerResult = .armed
        XCTAssertTrue(
          work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
        XCTAssertNil(queue.take())
      }
    }
  }

  func testChannelCallDispatchesDeadlineAndSubmittedOwnsFutureCompletion() {
    let record = submissionRecord(6, object: 56, deadline: 999, key: 92, 4096, 64)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.call?.object, 56)
      XCTAssertEqual(work.backend.call?.parameters, 4096)
      XCTAssertEqual(work.backend.call?.deadline, 999)
      XCTAssertNil(queue.take())
    }
    ringCapture(record) { work, queue, table in
      work.backend.callOutcome = .failure(24)
      XCTAssertTrue(work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("call terminal completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error)], [92, 10, 24])
      XCTAssertEqual([UInt64(packet.subsystem), UInt64(packet.errorFlags)], [1, 4])
      XCTAssertEqual(
        validateChannelCallCompletion(packet),
        .failure(ServiceWireError(code: 24, subsystem: 1, flags: 4, detail: 0), neededHandles: 0))
    }
  }
}

private func callRecord(
  _ call: UInt64, key: UInt64 = 77, deadline: UInt64 = 0,
  _ o0: UInt64 = 9, _ o1: UInt64 = 0, _ o2: UInt64 = 0, _ o3: UInt64 = 0, _ o4: UInt64 = 0
) -> RingRecord {
  submissionRecord(
    PortCallSubmission.opcode(call: call)!, object: o0, deadline: deadline, key: key,
    o1, o2, o3, o4)
}

extension RingExecutionTests {
  func testAsynchronousCallReachesItsBackendAndCompletesOnceInTheRingPort() {
    let record = callRecord(TarwinCall.fileRead, key: 301, deadline: 5000, 61, 4096, 8192, 512, 3)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      guard let call = work.backend.submitted else { return XCTFail("call never reached a backend") }
      XCTAssertEqual(call.call, TarwinCall.fileRead)
      XCTAssertEqual(
        [call.key, call.deadline, call.operand0, call.operand1, call.operand2, call.operand3, call.operand4],
        [301, 5000, 61, 4096, 8192, 512, 3])
      XCTAssertEqual(work.backend.submitter?.process, 7)
      XCTAssertEqual(work.backend.submitter?.port, 99)
      // The backend owns the completion now: nothing is visible and nobody
      // is woken until it finishes.
      XCTAssertNil(queue.take())
      XCTAssertEqual(work.backend.wakes, [])

      let operation = work.backend.reserved[0]
      let woken = queue.finish(operation, at: 140) {
        var packet = PortPacket()
        packet.result0 = 512
        return packet
      }
      XCTAssertEqual(woken, 1)
      guard let packet = queue.take() else { return XCTFail("call completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error), packet.result0], [301, 3, 0, 512])
      XCTAssertNil(queue.take())
      XCTAssertEqual(queue.finish(operation, at: 150) { PortPacket() }, 0)
      XCTAssertNil(queue.take())
    }
  }

  func testAsynchronousCallIsCancelledByItsKeyLikeAnyOtherOperation() {
    let record = callRecord(TarwinCall.fileRead, key: 302, 61)
    ringCapture(record) { work, queue, table in
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      var scheduled: [PortOperation] = []
      XCTAssertEqual(queue.cancel(key: 302) { scheduled.append($0) }, 1)
      XCTAssertEqual(scheduled, work.backend.reserved)
    }
  }

  func testAsynchronousCallRefusedByItsBackendCompletesWithThatCallsKind() {
    let record = callRecord(TarwinCall.fileRead, key: 303, 61)
    ringCapture(record) { work, queue, table in
      work.backend.refusal = 4
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
      guard let packet = queue.take() else { return XCTFail("refusal completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error), packet.timestamp], [303, 3, 4, 100])
      XCTAssertEqual(work.backend.wakes, [99])
      XCTAssertNil(queue.take())
    }
  }

  func testAsynchronousCallWaitsInTheRingWhileThePortHasNoRoom() {
    let record = callRecord(TarwinCall.fileRead, key: 304, 61)
    ringCapture(record) { work, queue, table in
      var accepted = 0
      while work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue) {
        accepted += 1
        if accepted > 64 { return XCTFail("the port never filled") }
      }
      XCTAssertGreaterThan(accepted, 0)
      XCTAssertEqual(work.backend.reserved.count, accepted)
      // Nothing was completed or dropped for the record that did not fit, and
      // the same record is taken once a completion leaves.
      XCTAssertNil(queue.take())
      XCTAssertEqual(queue.finish(work.backend.reserved[0], at: 110) { PortPacket() }, 1)
      XCTAssertNotNil(queue.take())
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: record, table: &table, at: 120, queue: &queue))
      XCTAssertEqual(work.backend.reserved.count, accepted + 1)
    }
  }

  func testCallsNoBackendCarriesCompleteUnsupported() {
    // A call its backend does not carry on rings.
    let foreign = callRecord(TarwinCall.fileSync, key: 305, 61)
    ringCapture(foreign) { work, queue, table in
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: foreign, table: &table, at: 100, queue: &queue))
      XCTAssertEqual(work.backend.submitted?.call, TarwinCall.fileSync)
      guard let packet = queue.take() else { return XCTFail("completion missing") }
      XCTAssertEqual([packet.key, UInt64(packet.error), packet.detail], [305, 10, TarwinCall.fileSync])
      XCTAssertTrue(work.backend.reserved.isEmpty)
    }
    // Calls that have a core opcode have only that encoding, and numbers the
    // train does not assign reach no backend at all.
    var unassigned: UInt64 = 0x00ff_ffff
    while TarwinCall.isAssigned(unassigned) { unassigned -= 1 }
    for number in [
      TarwinCall.objectWaitAsync, TarwinCall.timerSet, TarwinCall.timerSetPeriodic,
      TarwinCall.channelCall, TarwinCall.channelWrite, TarwinCall.channelRead, unassigned,
    ] {
      let record = callRecord(number, key: 306, 61)
      ringCapture(record) { work, queue, table in
        work.backend.carriedCall = number
        XCTAssertTrue(
          work.capture(process: 7, port: 99, record: record, table: &table, at: 100, queue: &queue))
        XCTAssertNil(work.backend.submitted, "call \(number) reached a backend")
        guard let packet = queue.take() else { return XCTFail("completion missing") }
        XCTAssertEqual([packet.key, UInt64(packet.error)], [306, 10])
        XCTAssertEqual(packet.detail, UInt64(PortCallSubmission.opcode(call: number)!))
      }
    }
    // Namespace one with no call number is not a call.
    let empty = submissionRecord(PortCallSubmission.namespace << 24, object: 61, key: 307)
    ringCapture(empty) { work, queue, table in
      XCTAssertTrue(
        work.capture(process: 7, port: 99, record: empty, table: &table, at: 100, queue: &queue))
      XCTAssertNil(work.backend.submitted)
      XCTAssertEqual(queue.take()?.error, 10)
    }
  }

  func testCallOpcodeRoundTripsAndRefusesNumbersThatDoNotFit() {
    XCTAssertNil(PortCallSubmission.opcode(call: 0))
    XCTAssertNil(PortCallSubmission.opcode(call: 1 << 24))
    let frame = PortSubmissionFrame(
      key: 1, opcode: PortCallSubmission.opcode(call: TarwinCall.endpointSend)!, object: 2,
      deadline: 3, argument0: 4, argument1: 5, argument2: 6, argument3: 7)
    XCTAssertEqual(PortCallSubmission(frame: frame)?.call, TarwinCall.endpointSend)
    // A core operation is not a call, and a call is not a core operation.
    XCTAssertNil(PortCallSubmission(frame: PortSubmissionFrame(key: 1, opcode: 4, object: 2, deadline: 0)))
    XCTAssertNil(PortSubmission(frame: frame))
  }

  /// One operation is a call record captured into a backend that reserves
  /// its completion, then finished and taken, with other calls outstanding
  /// in the same port. Neither the dispatch nor the reservation may cost
  /// more as submissions accrue or as more calls are in flight.
  func testAsynchronousCallCaptureCostDoesNotGrowAtScale() {
    let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4096)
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
    func nanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func run(outstanding: Int) -> UInt64 {
      for i in 0..<outstanding {
        let record = callRecord(TarwinCall.fileRead, key: UInt64(1_000_000 + i), UInt64(i + 1))
        XCTAssertTrue(
          work.capture(process: 7, port: 99, record: record, table: &table, at: 1, queue: &queue))
      }
      work.backend.reserved.removeAll(keepingCapacity: true)
      let batch = 2000
      var batches: [UInt64] = []
      for round in 0..<10 {
        let start = nanoseconds()
        for i in 0..<batch {
          // An object of its own: completions keep their order per object,
          // so a call behind an outstanding one on the same object waits.
          let record = callRecord(TarwinCall.fileRead, key: UInt64(round * batch + i), 9_000_000)
          guard
            work.capture(process: 7, port: 99, record: record, table: &table, at: 2, queue: &queue),
            let operation = work.backend.reserved.popLast(),
            queue.finish(operation, at: 3, result: { PortPacket() }) == 1, queue.take() != nil
          else {
            XCTFail("call \(i) of round \(round) did not complete")
            return 0
          }
        }
        batches.append(nanoseconds() - start)
      }
      guard let (first, last) = steadyEnds(batches) else { return 0 }
      XCTAssertLessThanOrEqual(last, first * 3, "cost grew over \(batches)")
      return last / UInt64(batch)
    }
    let few = run(outstanding: 0)
    let many = run(outstanding: 3000)
    print("ring call capture+finish: \(few) ns alone, \(many) ns with 3000 calls in flight")
    XCTAssertLessThanOrEqual(many, max(few, 1) * 3 + 200)
  }
}

private final class RingAdapterPorts: SignalPorts {
  let id: UInt64
  var queue: CompletionPort?
  var wakes: [(UInt64, Int)] = []
  init(id: UInt64) { self.id = id }
  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    guard id == self.id, queue != nil else { return nil }
    return body(&queue!)
  }
  func wake(port: UInt64, count: Int) { wakes.append((port, count)) }
}

extension RingExecutionTests {
  func testSignalTimerAdapterExecutesRealRingSignalWait() {
    let ids = KoidSource()
    let objectStorage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
    let observerSlots = UnsafeMutableBufferPointer<ObserverSlot>.allocate(
      capacity: SignalRegistry.observerSlotsPerObject)
    let entries = UnsafeMutableBufferPointer<SignalRegistry.Entry>.allocate(capacity: 1)
    let observerStorage = UnsafeMutableBufferPointer<SignalObserverStorage>.allocate(capacity: 1)
    let timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 1)
    let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    objectStorage.initialize(
      to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.event, maximumRights: 129)!)
    entries.initialize(repeating: SignalRegistry.Entry())
    for index in observerStorage.indices {
      (observerStorage.baseAddress! + index).initialize(to: SignalObserverStorage())
    }
    observerSlots.initialize(repeating: ObserverSlot())
    timerSlots.initialize(repeating: TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    var table = HandleTable(storage: cells, salt: 7)!
    guard case .installed(let source) = table.install(UnsafePointer(objectStorage), rights: 129)
    else { fatalError() }
    _ = objectStorage.pointee.updateSignals(clear: .max, set: 1)

    var packet: PortPacket?
    var wakes: [UInt64] = []
    do {
      var queue = CompletionPort(storage: portSlots)!
      let registry = SignalRegistry(entries: observerSlots, index: entries, observers: observerStorage)!
      let timers = TimerTable(storage: timerSlots)
      let channels = RingBackendProbe()
      let calls = RingBackendProbe()
      let ports = RingAdapterPorts(id: 99)
      let notifications = RingBackendProbe()
      let backend = SignalTimerRingBackend(
        registry: consume registry, timers: consume timers, channels: consume channels,
        calls: consume calls, ports: ports, notifications: consume notifications, wakeEntitled: false)
      var work = CorePortRingWork(backend: consume backend)
      let record = submissionRecord(1, object: source, key: 120, 1, 0)
      XCTAssertTrue(work.capture(
        process: 7, port: 99, record: record, table: &table, at: 300, queue: &queue))
      packet = queue.take()
      wakes = work.backend.notifications.wakes
    }

    if let packet {
      XCTAssertEqual([packet.key, UInt64(packet.kind), UInt64(packet.error), packet.result0, packet.timestamp], [120, 1, 0, 1, 300])
    } else {
      XCTFail("adapter did not deliver the asserted signal")
    }
    XCTAssertEqual(wakes, [99])

    table.drain { _ in }
    XCTAssertEqual(objectStorage.pointee.release(), .destroy)
    objectStorage.deinitialize(count: 1)
    objectStorage.deallocate()
    cells.deinitialize()
    cells.deallocate()
    observerSlots.deinitialize()
    observerSlots.deallocate()
    entries.deinitialize()
    entries.deallocate()
    observerStorage.deinitialize()
    observerStorage.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }
}
