import Dispatch
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import XCTest

private struct AsyncBackendProbe: PortRingAsyncCallBackend {
  var received: [PortCallSubmission] = []
  var processes: [UInt64] = []
  var ports: [UInt64] = []
  var times: [UInt64] = []
  var records = true
  var routed = 0
  var outcome = RingOperationOutcome.success(result0: 91, result1: 7)

  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    if records {
      received.append(call)
      processes.append(process)
      ports.append(port)
      times.append(now)
    } else {
      routed += 1
    }
    return RingCallOutcome(kind: 19, outcome: outcome)
  }
}

private let probeAsyncInvoke: PortRingAsyncCallInvoke = {
  context, process, key, call, deadline, operand0, operand1, operand2, operand3, operand4,
  table, now, port, queue, output in
  let submission = PortCallSubmission(
    key: key, call: call, deadline: deadline, operand0: operand0,
    operand1: operand1, operand2: operand2, operand3: operand3, operand4: operand4)
  let backend = context!.assumingMemoryBound(to: AsyncBackendProbe.self)
  let table = table!.assumingMemoryBound(to: HandleTable.self)
  let queue = queue!.assumingMemoryBound(to: CompletionPort.self)
  let outcome = backend.pointee.submitCall(
    process: process, call: submission, table: &table.pointee, at: now,
    port: port, queue: &queue.pointee)
  output!.assumingMemoryBound(to: RingCallOutcome.self).pointee = outcome
}

private func asyncSubmission(_ call: UInt64, key: UInt64 = 77) -> PortCallSubmission {
  let opcode = PortCallSubmission.opcode(call: call)!
  return PortCallSubmission(
    frame: PortSubmissionFrame(
      key: key, opcode: opcode, object: 101, deadline: 202,
      argument0: 303, argument1: 404, argument2: 505, argument3: 606))!
}

private func withAsyncTable<R>(
  capacity: Int,
  _ body: (inout PortRingAsyncCallTable, inout CompletionPort, inout HandleTable) -> R
) -> R {
  let storage = UnsafeMutableBufferPointer<PortRingAsyncCallSlot>.allocate(capacity: capacity)
  let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
  slab.initialize(repeating: PortSlot())
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  var table = HandleTable(storage: cells, salt: 1)!
  var router = PortRingAsyncCallTable(storage: storage)!
  defer {
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    slab.deinitialize()
    slab.deallocate()
    storage.deinitialize()
    storage.deallocate()
  }
  var queue = CompletionPort(storage: slab)!
  return body(&router, &queue, &table)
}

final class RingAsyncCallTableTests: XCTestCase {
  func testRoutesExactCallToRegisteredOwnerWithTurnState() {
    withAsyncTable(capacity: 8) { router, queue, table in
      let firstPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      let secondPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      firstPointer.initialize(to: AsyncBackendProbe())
      secondPointer.initialize(to: AsyncBackendProbe())
      defer {
        firstPointer.deinitialize(count: 1)
        firstPointer.deallocate()
        secondPointer.deinitialize(count: 1)
        secondPointer.deallocate()
      }
      do {
        do {
          XCTAssertNotNil(PortRingAsyncCallEntry(
            call: 0x41, context: UnsafeMutableRawPointer(firstPointer), invoke: probeAsyncInvoke))
          XCTAssertNotNil(PortRingAsyncCallEntry(
            call: 0x82, context: UnsafeMutableRawPointer(secondPointer), invoke: probeAsyncInvoke))
          XCTAssertTrue(router.register(PortRingAsyncCallEntry(
            call: 0x41, context: UnsafeMutableRawPointer(firstPointer), invoke: probeAsyncInvoke)!))
          XCTAssertTrue(router.register(PortRingAsyncCallEntry(
            call: 0x82, context: UnsafeMutableRawPointer(secondPointer), invoke: probeAsyncInvoke)!))

          let submission = asyncSubmission(0x82)
          let result = router.submitCall(
            process: 12, call: submission, table: &table, at: 900, port: 34, queue: &queue)
          XCTAssertEqual(result.kind, 19)
          XCTAssertEqual(result.outcome, secondPointer.pointee.outcome)
          XCTAssertEqual(firstPointer.pointee.received, [])
          XCTAssertEqual(secondPointer.pointee.received, [submission])
          XCTAssertEqual(secondPointer.pointee.processes, [12])
          XCTAssertEqual(secondPointer.pointee.times, [900])
          XCTAssertEqual(secondPointer.pointee.ports, [34])
        }
      }
    }
  }

  func testOutOfOrderRegistrationRoutesEveryExactCall() {
    withAsyncTable(capacity: 8) { router, queue, table in
      let firstPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      let secondPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      firstPointer.initialize(to: AsyncBackendProbe())
      secondPointer.initialize(to: AsyncBackendProbe())
      defer {
        firstPointer.deinitialize(count: 1)
        firstPointer.deallocate()
        secondPointer.deinitialize(count: 1)
        secondPointer.deallocate()
      }

      XCTAssertTrue(router.register(PortRingAsyncCallEntry(
        call: 0x82, context: UnsafeMutableRawPointer(secondPointer), invoke: probeAsyncInvoke)!))
      XCTAssertTrue(router.register(PortRingAsyncCallEntry(
        call: 0x41, context: UnsafeMutableRawPointer(firstPointer), invoke: probeAsyncInvoke)!))
      XCTAssertEqual(router.count, 2)

      for (call, expected, unexpected) in [
        (UInt64(0x41), firstPointer, secondPointer),
        (UInt64(0x82), secondPointer, firstPointer),
      ] {
        let submission = asyncSubmission(call)
        let result = router.submitCall(
          process: 5, call: submission, table: &table, at: 6, port: 7, queue: &queue)
        XCTAssertEqual(result.outcome, expected.pointee.outcome)
        XCTAssertEqual(expected.pointee.received.last, submission)
        XCTAssertEqual(unexpected.pointee.received, [])
        expected.pointee.received.removeAll()
      }
    }
  }

  func testSortedRegistrationKeepsUnknownGapsUnsupportedAndDuplicatesRefused() {
    withAsyncTable(capacity: 8) { router, queue, table in
      let backendPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      backendPointer.initialize(to: AsyncBackendProbe())
      defer {
        backendPointer.deinitialize(count: 1)
        backendPointer.deallocate()
      }
      let context = UnsafeMutableRawPointer(backendPointer)
      for call in [UInt64(20), 10, 30] {
        XCTAssertTrue(router.register(PortRingAsyncCallEntry(
          call: call, context: context, invoke: probeAsyncInvoke)!))
      }
      for duplicate in [UInt64(10), 20, 30] {
        XCTAssertFalse(router.register(PortRingAsyncCallEntry(
          call: duplicate, context: context, invoke: probeAsyncInvoke)!))
      }
      XCTAssertEqual(router.count, 3)

      for unknown in [UInt64(5), 15, 25, 35] {
        let result = router.submitCall(
          process: 1, call: asyncSubmission(unknown), table: &table, at: 2,
          port: 3, queue: &queue)
        XCTAssertEqual(result, .unsupported(unknown))
      }
      XCTAssertEqual(backendPointer.pointee.received, [])

      for known in [UInt64(10), 20, 30] {
        let submission = asyncSubmission(known)
        let result = router.submitCall(
          process: 1, call: submission, table: &table, at: 2, port: 3, queue: &queue)
        XCTAssertEqual(result.outcome, backendPointer.pointee.outcome)
        XCTAssertEqual(backendPointer.pointee.received.last, submission)
        backendPointer.pointee.received.removeAll()
      }
    }
  }

  func testUnknownDuplicateInvalidAndFullRegistrationsAreRefused() {
    withAsyncTable(capacity: 1) { router, queue, table in
      let backendPointer = UnsafeMutablePointer<AsyncBackendProbe>.allocate(capacity: 1)
      backendPointer.initialize(to: AsyncBackendProbe())
      defer {
        backendPointer.deinitialize(count: 1)
        backendPointer.deallocate()
      }
      do {
        let context = UnsafeMutableRawPointer(backendPointer)
        XCTAssertNil(PortRingAsyncCallEntry(call: 0, context: context, invoke: probeAsyncInvoke))
        XCTAssertNil(PortRingAsyncCallEntry(call: 0x0100_0000, context: context, invoke: probeAsyncInvoke))
        let entry = PortRingAsyncCallEntry(call: 9, context: context, invoke: probeAsyncInvoke)!
        XCTAssertTrue(router.register(entry))
        XCTAssertFalse(router.register(entry))
        XCTAssertFalse(router.register(PortRingAsyncCallEntry(
          call: 10, context: context, invoke: probeAsyncInvoke)!))
        XCTAssertEqual(router.count, 1)

        let result = router.submitCall(
          process: 1, call: asyncSubmission(10), table: &table, at: 2, port: 3, queue: &queue)
        XCTAssertEqual(result, .unsupported(10))
        XCTAssertEqual(backendPointer.pointee.received, [])
      }
    }
  }

  func testSubmissionCostDoesNotGrowWithRegisteredCallCount() {
    func measure(_ registrations: Int) -> (UInt64, UInt64)? {
      withAsyncTable(capacity: 1024) { router, queue, table in
        var backend = AsyncBackendProbe()
        backend.records = false
        return withUnsafeMutablePointer(to: &backend) { backendPointer in
          let context = UnsafeMutableRawPointer(backendPointer)
          for call in 1...registrations {
            XCTAssertTrue(router.register(PortRingAsyncCallEntry(
              call: UInt64(call), context: context, invoke: probeAsyncInvoke)!))
          }
          let calls = (1...32).map {
            asyncSubmission(UInt64((registrations - 1) * ($0 - 1) / 32 + 1))
          }
          var batches: [UInt64] = []
          var consumed: UInt64 = 0
          for _ in 0..<12 {
            let start = DispatchTime.now().uptimeNanoseconds
            for round in 0..<2_000 {
              let outcome = router.submitCall(
                process: UInt64(round), call: calls[round % calls.count], table: &table,
                at: 1, port: 2, queue: &queue)
              consumed &+= UInt64(outcome.kind)
            }
            batches.append(DispatchTime.now().uptimeNanoseconds - start)
          }
          XCTAssertNotEqual(consumed, 0)
          XCTAssertEqual(backendPointer.pointee.routed, 24_000)
          return steadyEnds(batches)
        }
      }
    }

    guard let sparse = measure(32), let dense = measure(512) else {
      return XCTFail("benchmark produced no batches")
    }
    // Equal batches route through the same fixed backend operation. Dense
    // registration adds only the sorted index's small logarithmic depth; the
    // fastest batches must remain in the same cost class rather than scale
    // with the sixteen-fold increase in unrelated registered calls.
    XCTAssertLessThanOrEqual(dense.0, sparse.0 * 3)
    XCTAssertLessThanOrEqual(dense.1, sparse.1 * 3)
  }

  /// Worst-case registration values, not merely a dense population: every
  /// registered train number has the same fixed-bucket hash home. Lookup may
  /// depend on the fixed number of registered kinds only through the sorted
  /// index's logarithm; it must never walk the collision run those values
  /// would form in an open-addressed table.
  func testSubmissionCostDoesNotWalkAdversarialHashCollisions() {
    func collidingCalls(_ count: Int, slots: Int) -> [UInt64] {
      let bucket = fixedBucket(1, slots: slots)
      var calls: [UInt64] = []
      var candidate: UInt64 = 1
      while calls.count < count, candidate <= 0x00ff_ffff {
        if fixedBucket(candidate, slots: slots) == bucket { calls.append(candidate) }
        candidate += 1
      }
      return calls
    }

    func measure(_ registrations: Int) -> (UInt64, UInt64)? {
      withAsyncTable(capacity: 1024) { router, queue, table in
        var backend = AsyncBackendProbe()
        backend.records = false
        return withUnsafeMutablePointer(to: &backend) { backendPointer in
          let context = UnsafeMutableRawPointer(backendPointer)
          let registered = collidingCalls(registrations, slots: 1024)
          XCTAssertEqual(registered.count, registrations)
          for call in registered.reversed() {
            XCTAssertTrue(router.register(PortRingAsyncCallEntry(
              call: call, context: context, invoke: probeAsyncInvoke)!))
          }
          let calls = [registered[0], registered[registrations / 2], registered[registrations - 1]]
            .map { asyncSubmission($0) }
          var batches: [UInt64] = []
          var consumed: UInt64 = 0
          for _ in 0..<12 {
            let start = DispatchTime.now().uptimeNanoseconds
            for round in 0..<2_000 {
              let outcome = router.submitCall(
                process: UInt64(round), call: calls[round % calls.count], table: &table,
                at: 1, port: 2, queue: &queue)
              consumed &+= UInt64(outcome.kind)
            }
            batches.append(DispatchTime.now().uptimeNanoseconds - start)
          }
          XCTAssertNotEqual(consumed, 0)
          XCTAssertEqual(backendPointer.pointee.routed, 24_000)
          return steadyEnds(batches)
        }
      }
    }

    guard let sparse = measure(32), let dense = measure(512) else {
      return XCTFail("collision benchmark produced no batches")
    }
    print(
      "ring async collision routing: sparse \(sparse) ns/batch, dense \(dense) ns/batch")
    XCTAssertLessThanOrEqual(dense.0, sparse.0 * 3)
    XCTAssertLessThanOrEqual(dense.1, sparse.1 * 3)
  }
}
