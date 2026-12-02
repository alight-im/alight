import XCTest

@testable import TarwinGPU

final class CompletionOrderTests: XCTestCase {
  private func makeOrder(
    capacity: Int = 4,
    kind: GpuCompletionOrderKind = .uncertainExecution,
    initialSignalValue: UInt64 = 0,
    _ body: (inout GpuCompletionOrder) -> Void
  ) {
    withUnsafeTemporaryAllocation(of: GpuCompletionRecord.self, capacity: capacity) { storage in
      storage.initialize(repeating: GpuCompletionRecord())
      defer { storage.deinitialize() }
      guard var order = GpuCompletionOrder(
        storage: storage, kind: kind, initialSignalValue: initialSignalValue)
      else {
        XCTFail("valid completion-order storage rejected")
        return
      }
      body(&order)
    }
  }

  private func submit(
    _ order: inout GpuCompletionOrder, _ signalValue: UInt64,
    file: StaticString = #filePath, line: UInt = #line
  ) -> UInt64 {
    let admission = order.submit(signalValue: signalValue)
    XCTAssertEqual(admission.status, .admitted, file: file, line: line)
    XCTAssertNotEqual(admission.sequence, 0, file: file, line: line)
    return admission.sequence
  }

  func testUncertainCompletionIsRetainedUntilEarliestWorkIsTerminal() {
    makeOrder { order in
      let first = submit(&order, 10)
      let second = submit(&order, 20)
      let third = submit(&order, 30)
      var events: [GpuCompletionEvent] = []
      let publish: (GpuCompletionEvent) -> Void = { events.append($0) }

      XCTAssertEqual(order.complete(sequence: second, terminal: .finished, publish: publish).status, .retained)
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(order.outstandingCount, 3)

      let firstUpdate = order.complete(sequence: first, terminal: .failed, publish: publish)
      XCTAssertEqual(firstUpdate.status, .published)
      XCTAssertEqual(firstUpdate.publishedCount, 2)
      XCTAssertEqual(events.map(\.sequence), [first, second])
      XCTAssertEqual(events.map(\.terminal), [.failed, .finished])
      XCTAssertEqual(events.map(\.signalValue), [10, 20])

      let thirdUpdate = order.complete(sequence: third, terminal: .finished, publish: publish)
      XCTAssertEqual(thirdUpdate.status, .published)
      XCTAssertEqual(thirdUpdate.publishedCount, 1)
      XCTAssertEqual(events.last?.sequence, third)
      XCTAssertEqual(order.outstandingCount, 0)

      events.removeAll()
      XCTAssertEqual(order.complete(sequence: second, terminal: .finished, publish: publish).status, .invalid)
      XCTAssertTrue(events.isEmpty)
    }
  }

  func testExactOrderOutOfOrderEvidenceFaultsAndResetDrainsInSubmissionOrder() {
    makeOrder(kind: .exactExecution) { order in
      let first = submit(&order, 10)
      let second = submit(&order, 20)
      var events: [GpuCompletionEvent] = []
      let publish: (GpuCompletionEvent) -> Void = { events.append($0) }

      XCTAssertEqual(order.complete(sequence: second, terminal: .finished, publish: publish).status, .invalid)
      XCTAssertTrue(events.isEmpty)
      XCTAssertTrue(order.faulted)
      XCTAssertEqual(order.outstandingCount, 2)
      XCTAssertEqual(order.submit(signalValue: 30).status, .faulted)
      XCTAssertEqual(order.complete(sequence: first, terminal: .finished, publish: publish).status, .faulted)

      XCTAssertEqual(order.drainForReset(publish), 2)
      XCTAssertEqual(events.map(\.sequence), [first, second])
      XCTAssertEqual(events.map(\.terminal), [.failed, .failed])
    }
  }

  func testResetPublishesEveryRemainingTimelineExactlyOnceAndPreservesFinishedEvidence() {
    makeOrder { order in
      let first = submit(&order, 10)
      let second = submit(&order, 20)
      let third = submit(&order, 30)
      var events: [GpuCompletionEvent] = []
      let publish: (GpuCompletionEvent) -> Void = { events.append($0) }

      XCTAssertEqual(order.complete(sequence: third, terminal: .finished, publish: publish).status, .retained)
      XCTAssertEqual(order.complete(sequence: second, terminal: .failed, publish: publish).status, .retained)
      XCTAssertTrue(events.isEmpty)

      XCTAssertEqual(order.drainForReset(publish), 3)
      XCTAssertEqual(events.map(\.sequence), [first, second, third])
      XCTAssertEqual(events.map(\.terminal), [.failed, .failed, .finished])
      XCTAssertEqual(order.outstandingCount, 0)
      XCTAssertTrue(order.retired)

      events.removeAll()
      XCTAssertEqual(order.drainForReset(publish), 0)
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(order.submit(signalValue: 40).status, .retired)
      XCTAssertEqual(order.complete(sequence: first, terminal: .finished, publish: publish).status, .retired)
    }
  }

  func testCapacitySignalMonotonicityAndRingReuseAreExact() {
    makeOrder(capacity: 2, initialSignalValue: 5) { order in
      XCTAssertEqual(order.submit(signalValue: 5).status, .nonmonotonicSignal)
      let first = submit(&order, 6)
      let second = submit(&order, 8)
      XCTAssertEqual(order.submit(signalValue: 9).status, .full)
      XCTAssertEqual(order.submit(signalValue: 7).status, .nonmonotonicSignal)

      var published: [UInt64] = []
      XCTAssertEqual(
        order.complete(sequence: first, terminal: .finished) { published.append($0.sequence) }
          .publishedCount,
        1)
      XCTAssertEqual(published, [first])
      let thirdAdmission = order.submit(signalValue: 9)
      XCTAssertEqual(thirdAdmission.status, .admitted)
      XCTAssertGreaterThan(thirdAdmission.sequence, second)
      XCTAssertEqual(order.submit(signalValue: 10).status, .full)
    }
  }

  func testNonsignallingWorkStillOrdersALaterSignal() {
    makeOrder(capacity: 3) { order in
      let barrier = submit(&order, 0)
      let signaled = submit(&order, 10)
      var events: [GpuCompletionEvent] = []
      let publish: (GpuCompletionEvent) -> Void = { events.append($0) }

      XCTAssertEqual(order.complete(sequence: signaled, terminal: .finished, publish: publish).status, .retained)
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(order.complete(sequence: barrier, terminal: .finished, publish: publish).publishedCount, 2)
      XCTAssertEqual(events.map(\.sequence), [barrier, signaled])
      XCTAssertEqual(events.map(\.signalValue), [0, 10])
    }
  }

  func testPublicationComposesWithFenceSignalOrder() {
    makeOrder(capacity: 2) { order in
      _ = submit(&order, 10)
      let second = submit(&order, 20)

      withUnsafeTemporaryAllocation(of: FenceWait.self, capacity: 1) { waiters in
        waiters.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
        defer { waiters.deinitialize() }
        withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 1) { priorities in
          priorities.initialize(repeating: 0)
          defer { priorities.deinitialize() }
          withUnsafeTemporaryAllocation(of: FenceWaitIndex.self, capacity: 2) { index in
            index.initialize(repeating: FenceWaitIndex())
            defer { index.deinitialize() }
            guard var timeline = GpuTimeline(storage: waiters, priorities: priorities, index: index)
            else {
              XCTFail("valid timeline rejected")
              return
            }
            var woken: [UInt64] = []
            XCTAssertEqual(
              timeline.waitFor(
                true, FenceWait(key: 9, target: 20, priority: 3), { _ in }), .queued)
            let publishFence: (GpuCompletionEvent) -> Void = { event in
              guard event.terminal == .finished else { return }
              _ = timeline.advance(
                true, event.signalValue, { _ in }, { woken.append($0) }, { _ in })
            }

            XCTAssertEqual(
              order.complete(sequence: second, terminal: .finished, publish: publishFence).status,
              .retained)
            XCTAssertTrue(woken.isEmpty)
            XCTAssertEqual(
              order.complete(sequence: 1, terminal: .finished, publish: publishFence).publishedCount,
              2)
            XCTAssertEqual(woken, [9])
          }
        }
      }
    }
  }

  func testDirtyStorageAndEmptyStorageCannotBecomeAQueueGeneration() {
    withUnsafeTemporaryAllocation(of: GpuCompletionRecord.self, capacity: 1) { storage in
      storage.initialize(repeating: GpuCompletionRecord())
      defer { storage.deinitialize() }
      storage[0].sequence = 7
      if GpuCompletionOrder(storage: storage) != nil {
        XCTFail("dirty completion-order storage accepted")
      }
    }
    withUnsafeTemporaryAllocation(of: GpuCompletionRecord.self, capacity: 0) { empty in
      if GpuCompletionOrder(storage: empty) != nil {
        XCTFail("empty completion-order storage accepted")
      }
    }
  }
}
