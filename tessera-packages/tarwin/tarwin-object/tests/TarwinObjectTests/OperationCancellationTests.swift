import XCTest
@testable import TarwinObject

private struct OperationEvidence: Equatable {
  let operation: UInt64
  let key: UInt64
  let argument: UInt64
  let cancelled: Bool
}

final class OperationCancellationTests: XCTestCase {
  private func withFixture(
    _ capacity: Int,
    _ body: (borrowing ObjectOperationCancellationSet, UnsafeRawPointer) -> Void
  ) {
    let operations = UnsafeMutableBufferPointer<ObjectOperation>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<ObjectOperationState>.allocate(capacity: 1)
    state.initialize(to: ObjectOperationState())
    let buckets = UnsafeMutableBufferPointer<ObjectOperationHandleBucket>.allocate(capacity: 4)
    let port = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    port.initialize(to: 0x70E7)
    let set = ObjectOperationCancellationSet(operations: operations, state: state, handleBuckets: buckets)!
    body(set, UnsafeRawPointer(port))
    port.deinitialize(count: 1)
    port.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    operations.deinitialize()
    operations.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }

  func testNormalCompletionWinsExactlyOnceAndStaleTicketCannotKillReuse() {
    withFixture(2) { set, port in
      guard case .armed(let first) = set.begin(operation: 10, handleOwner: 77, handle: 7, key: 20, argument: 30, port: port),
        case .armed(let stale) = set.begin(operation: 11, handleOwner: 77, handle: 7, key: 21, argument: 31, port: port)
      else { return XCTFail("registration failed") }
      XCTAssertEqual(set.armedCount(), 2)

      var completed: [OperationEvidence] = []
      XCTAssertTrue(set.complete(first) { completion in
        XCTAssertTrue(completion.port == port)
        completed.append(OperationEvidence(operation: completion.operation, key: completion.key, argument: completion.argument, cancelled: completion.cancelled))
      })
      XCTAssertEqual(completed, [OperationEvidence(operation: 10, key: 20, argument: 30, cancelled: false)])
      XCTAssertFalse(set.complete(first) { _ in XCTFail("duplicate normal completion") })
      XCTAssertFalse(set.cancel(first) { _ in XCTFail("destruction cancellation after normal completion") })
      XCTAssertEqual(set.armedCount(), 1)

      // Complete the second operation, then reuse its slot. The old ticket's
      // generation is stale and must not terminate the replacement operation.
      XCTAssertTrue(set.complete(stale) { completion in
        completed.append(OperationEvidence(operation: completion.operation, key: completion.key, argument: completion.argument, cancelled: completion.cancelled))
      })
      guard case .armed(let replacement) = set.begin(operation: 12, handleOwner: 77, handle: 7, key: 22, argument: 32, port: port)
      else { return XCTFail("slot reuse failed") }
      XCTAssertFalse(set.cancel(stale) { _ in XCTFail("stale ticket cancelled replacement") })
      XCTAssertTrue(set.complete(replacement) { completion in
        completed.append(OperationEvidence(operation: completion.operation, key: completion.key, argument: completion.argument, cancelled: completion.cancelled))
      })
      XCTAssertEqual(completed, [
        OperationEvidence(operation: 10, key: 20, argument: 30, cancelled: false),
        OperationEvidence(operation: 11, key: 21, argument: 31, cancelled: false),
        OperationEvidence(operation: 12, key: 22, argument: 32, cancelled: false),
      ])
      XCTAssertEqual(set.armedCount(), 0)
    }
  }

  func testExplicitCancellationAndInvalidRegistration() {
    withFixture(1) { set, port in
      XCTAssertEqual(set.begin(operation: 1, handleOwner: 77, handle: 7, key: 2, argument: 3, port: nil), .invalid)
      XCTAssertEqual(set.begin(operation: 1, handleOwner: 77, handle: 0, key: 2, argument: 3, port: port), .invalid)
      XCTAssertEqual(set.begin(operation: 1, handleOwner: 0, handle: 7, key: 2, argument: 3, port: port), .invalid)
      guard case .armed(let ticket) = set.begin(operation: 44, handleOwner: 77, handle: 7, key: 55, argument: 66, port: port)
      else { return XCTFail("registration failed") }
      var seen: [OperationEvidence] = []
      XCTAssertTrue(set.cancel(ticket) { seen.append(OperationEvidence(operation: $0.operation, key: $0.key, argument: $0.argument, cancelled: $0.cancelled)) })
      XCTAssertEqual(seen, [OperationEvidence(operation: 44, key: 55, argument: 66, cancelled: true)])
      XCTAssertFalse(set.cancel(ticket) { _ in XCTFail("duplicate cancellation") })
    }
  }

  func testCapacityIsExplicitAndDoesNotDisturbArmedOperations() {
    withFixture(1) { set, port in
      guard case .armed(let ticket) = set.begin(operation: 1, handleOwner: 77, handle: 7, key: 2, argument: 3, port: port)
      else { return XCTFail("registration failed") }
      XCTAssertEqual(set.begin(operation: 4, handleOwner: 77, handle: 7, key: 5, argument: 6, port: port), .capacity)
      XCTAssertTrue(set.complete(ticket) { _ in })
      guard case .armed = set.begin(operation: 4, handleOwner: 77, handle: 7, key: 5, argument: 6, port: port)
      else { return XCTFail("completed slot did not become reusable") }
    }
  }

  func testHandleCloseCancelsOnlyOperationsAdmittedThroughThatExactHandle() {
    withFixture(5) { set, port in
      var tickets: [ObjectOperationTicket] = []
      let admissions: [(operation: UInt64, owner: UInt64, handle: UInt64)] = [
        (10, 77, 7), (11, 77, 8), (12, 77, 7), (13, 88, 7), (14, 88, 8),
      ]
      for admission in admissions {
        guard case .armed(let ticket) = set.begin(
          operation: admission.operation, handleOwner: admission.owner, handle: admission.handle,
          key: admission.operation + 100, argument: admission.operation + 200, port: port)
        else { return XCTFail("registration failed") }
        tickets.append(ticket)
      }

      var cancelled: [(UInt64, UInt64, UInt64)] = []
      set.cancelHandle(owner: 77, handle: 7) { completion in
        XCTAssertTrue(completion.cancelled)
        cancelled.append((completion.operation, completion.handleOwner, completion.handle))
      }
      XCTAssertEqual(cancelled.map(\.0), [10, 12])
      XCTAssertTrue(cancelled.allSatisfy { $0.1 == 77 && $0.2 == 7 })
      XCTAssertEqual(set.armedCount(), 3)
      XCTAssertFalse(set.cancel(tickets[0]) { _ in XCTFail("handle-close cancellation repeated") })
      XCTAssertFalse(set.cancel(tickets[2]) { _ in XCTFail("handle-close cancellation repeated") })

      // Duplicate names in one process and identical numeric names in another
      // process are independent capabilities. Neither is cancelled by owner 77's
      // close of handle 7.
      set.cancelHandle(owner: 77, handle: 8) { completion in
        cancelled.append((completion.operation, completion.handleOwner, completion.handle))
      }
      XCTAssertEqual(cancelled.map(\.0), [10, 12, 11])
      XCTAssertEqual(set.armedCount(), 2)
      set.cancelHandle(owner: 88, handle: 7) { completion in
        cancelled.append((completion.operation, completion.handleOwner, completion.handle))
      }
      XCTAssertEqual(cancelled.map(\.0), [10, 12, 11, 13])
      XCTAssertEqual(set.armedCount(), 1)
      var drained: [UInt64] = []
      set.drain { drained.append($0.operation) }
      XCTAssertEqual(drained, [14])
    }
  }

  func testDestructionDrainsEveryOperationInArmingOrderAsCancelled() {
    withFixture(4) { set, port in
      var tickets: [ObjectOperationTicket] = []
      for i in 0..<4 {
        guard case .armed(let ticket) = set.begin(operation: UInt64(100 + i), handleOwner: 77, handle: 7, key: UInt64(200 + i), argument: UInt64(300 + i), port: port)
        else { return XCTFail("registration failed") }
        tickets.append(ticket)
      }
      // A normal completion in the middle leaves holes in the population but not
      // in the surviving FIFO order.
      XCTAssertTrue(set.complete(tickets[1]) { XCTAssertFalse($0.cancelled) })
      var drained: [OperationEvidence] = []
      set.drain { completion in
        XCTAssertTrue(completion.port == port)
        drained.append(OperationEvidence(operation: completion.operation, key: completion.key, argument: completion.argument, cancelled: completion.cancelled))
      }
      XCTAssertEqual(drained, [
        OperationEvidence(operation: 100, key: 200, argument: 300, cancelled: true),
        OperationEvidence(operation: 102, key: 202, argument: 302, cancelled: true),
        OperationEvidence(operation: 103, key: 203, argument: 303, cancelled: true),
      ])
      XCTAssertEqual(set.armedCount(), 0)
      XCTAssertFalse(set.cancel(tickets[0]) { _ in XCTFail("drained operation cancelled twice") })
      XCTAssertFalse(set.cancel(tickets[2]) { _ in XCTFail("drained operation cancelled twice") })
      set.drain { _ in XCTFail("destruction drain is not idempotent") }
    }
  }
}
