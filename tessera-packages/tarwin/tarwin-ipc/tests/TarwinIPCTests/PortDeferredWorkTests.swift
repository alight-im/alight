import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Work parked with a pending operation (Tarwin §10.5 rule 2: operations
/// the kernel consumes from a submission ring but may not carry out under
/// the port's lock, such as channel operations that pin user memory).
final class PortDeferredWorkTests: XCTestCase {
  private func withPort(_ capacity: Int, _ body: (inout CompletionPort) -> Void) {
    var slab = [PortSlot](repeating: PortSlot(), count: capacity)
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      body(&port)
    }
  }

  /// Parked work comes back in the order it was parked, with its operands,
  /// and the port owes a drain exactly while some is waiting untaken.
  func testParkedWorkIsHandedOutInOrder() {
    withPort(4) { port in
      XCTAssertFalse(port.owesDeferredWork)
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      let b = port.reserve(object: 11, key: 2, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (1, 2, 3)))
      XCTAssertTrue(port.deferWork(b, operands: (4, 5, 6)))
      // Work is parked once.
      XCTAssertFalse(port.deferWork(a, operands: (7, 7, 7)))
      XCTAssertTrue(port.owesDeferredWork)

      let first = port.takeDeferred(holding: false)
      XCTAssertEqual(first?.operation, a)
      XCTAssertEqual(first.map { [$0.operands.0, $0.operands.1, $0.operands.2] }, [1, 2, 3])
      XCTAssertEqual(first?.cancelled, false)
      // Someone is draining: nobody else owes anything or is given work.
      XCTAssertFalse(port.owesDeferredWork)
      XCTAssertNil(port.takeDeferred(holding: false))
      // Work parked meanwhile goes to the drainer, after what was there.
      let c = port.reserve(object: 10, key: 3, kind: 3)!
      XCTAssertTrue(port.deferWork(c, operands: (8, 9, 10)))
      XCTAssertFalse(port.owesDeferredWork)
      XCTAssertEqual(port.takeDeferred(holding: true)?.operation, b)
      XCTAssertEqual(port.takeDeferred(holding: true)?.operation, c)
      XCTAssertNil(port.takeDeferred(holding: true))
      // The drain is over: the next parked work needs a new drainer.
      XCTAssertNil(port.takeDeferred(holding: true))
      XCTAssertEqual(port.finish(a, at: 1) { PortPacket() }, 1)
      let d = port.reserve(object: 12, key: 4, kind: 3)!
      XCTAssertTrue(port.deferWork(d, operands: (0, 0, 0)))
      XCTAssertTrue(port.owesDeferredWork)
      XCTAssertEqual(port.takeDeferred(holding: false)?.operation, d)
    }
  }

  /// An operation's completion carries what its work produced and none of
  /// the parked operands, and it cannot complete before its work is taken.
  func testAnOperationCompletesOnlyAfterItsWorkIsTaken() {
    withPort(2) { port in
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (111, 222, 333)))
      XCTAssertEqual(
        port.finish(a, at: 1) {
          XCTFail("finished with its work still parked")
          return PortPacket()
        }, 0)
      XCTAssertNil(port.take())
      XCTAssertTrue(port.isLive(a))
      XCTAssertEqual(port.takeDeferred(holding: false)?.operation, a)
      var packet = PortPacket()
      packet.result0 = 5
      XCTAssertEqual(port.finish(a, at: 2) { packet }, 1)
      XCTAssertFalse(port.isLive(a))
      let taken = port.take()
      XCTAssertEqual(taken?.key, 1)
      XCTAssertEqual(taken?.result0, 5)
      XCTAssertEqual(taken?.result1, 0)
      XCTAssertEqual(taken?.aux, 0)
    }
  }

  /// An operation cancelled while its work is parked is handed out as
  /// cancelled, is never live again, and completes as Cancelled with no
  /// trace of its operands; so does one cancelled after its work was taken.
  func testCancelledWorkIsNotCarriedOut() {
    withPort(4) { port in
      let owner = OperationHandle(process: 1, name: 2)!
      let a = port.reserve(object: 10, key: 1, kind: 3, owner: owner)!
      let b = port.reserve(object: 11, key: 2, kind: 3)!
      let c = port.reserve(object: 12, key: 3, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (9, 9, 9)))
      XCTAssertTrue(port.deferWork(b, operands: (9, 9, 9)))
      XCTAssertTrue(port.deferWork(c, operands: (9, 9, 9)))
      XCTAssertEqual(port.cancel(owner: owner) { _ in }, 1)
      XCTAssertEqual(port.cancel(key: 2) { _ in }, 1)
      XCTAssertFalse(port.isLive(a))

      let first = port.takeDeferred(holding: false)
      XCTAssertEqual(first?.operation, a)
      XCTAssertEqual(first?.cancelled, true)
      XCTAssertEqual(port.finishCancellation(a, at: 1), 1)
      let second = port.takeDeferred(holding: true)
      XCTAssertEqual(second?.cancelled, true)
      XCTAssertEqual(port.finishCancellation(b, at: 2), 1)
      let third = port.takeDeferred(holding: true)
      XCTAssertEqual(third?.cancelled, false)
      // Cancelled between being taken and being carried out.
      XCTAssertEqual(port.cancel(key: 3) { _ in }, 1)
      XCTAssertFalse(port.isLive(c))
      XCTAssertEqual(port.finishCancellation(c, at: 3), 1)
      for key in [1, 2, 3] as [UInt64] {
        let packet = port.take()
        XCTAssertEqual(packet?.key, key)
        XCTAssertEqual(packet?.error, 26)
        XCTAssertEqual(packet?.result0, 0)
        XCTAssertEqual(packet?.aux, 0)
      }
      XCTAssertNil(port.takeDeferred(holding: true))
    }
  }

  /// An operation that asked for it is parked when it is cancelled, so the
  /// thread that drains the port carries its cancellation out; work it had
  /// parked already is handed out once, as cancelled.
  func testACancelledOperationIsParkedWhenItAskedToBe() {
    withPort(4) { port in
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      let b = port.reserve(object: 11, key: 2, kind: 3)!
      let plain = port.reserve(object: 12, key: 3, kind: 3)!
      XCTAssertTrue(port.parkWhenCancelled(a))
      XCTAssertTrue(port.parkWhenCancelled(b))
      XCTAssertTrue(port.deferWork(b, operands: (1, 2, 3), extra: 4))
      XCTAssertEqual(port.takeDeferred(holding: false)?.operation, b)
      XCTAssertNil(port.takeDeferred(holding: true))
      XCTAssertFalse(port.owesDeferredWork)

      var scheduled: [PortOperation] = []
      XCTAssertEqual(port.cancel(key: 1) { scheduled.append($0) }, 1)
      XCTAssertEqual(port.cancel(key: 2) { scheduled.append($0) }, 1)
      XCTAssertEqual(port.cancel(key: 3) { scheduled.append($0) }, 1)
      XCTAssertEqual(scheduled.count, 3)
      XCTAssertTrue(port.owesDeferredWork)
      let first = port.takeDeferred(holding: false)
      XCTAssertEqual(first?.operation, a)
      XCTAssertEqual(first?.cancelled, true)
      XCTAssertEqual(first?.extra, 0)
      let second = port.takeDeferred(holding: true)
      XCTAssertEqual(second?.operation, b)
      XCTAssertEqual(second?.cancelled, true)
      // The one that did not ask is not parked.
      XCTAssertNil(port.takeDeferred(holding: true))
      XCTAssertEqual(port.finishCancellation(a, at: 1), 1)
      XCTAssertEqual(port.finishCancellation(b, at: 1), 1)
      XCTAssertEqual(port.finishCancellation(plain, at: 1), 1)
      // An operation that is no longer pending cannot ask.
      XCTAssertFalse(port.parkWhenCancelled(a))
    }
  }

  /// Parked work carries a fourth operand, and none of it reaches the
  /// completion.
  func testParkedWorkCarriesAFourthOperand() {
    withPort(2) { port in
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (1, 2, 3), extra: 0xfeed))
      let work = port.takeDeferred(holding: false)
      XCTAssertEqual(work?.extra, 0xfeed)
      XCTAssertEqual(port.finish(a, at: 1) { PortPacket() }, 1)
      XCTAssertEqual(port.take()?.detail, 0)
    }
  }

  /// Work parked for one process is never handed to a thread of another:
  /// it stays at the head, the other thread stops being the drainer, and
  /// only the first to decline is told so.
  func testWorkOfAnotherProcessIsLeftAtTheHead() {
    withPort(4) { port in
      let mine = OperationHandle(process: 7, name: 1)!
      let a = port.reserve(object: 10, key: 1, kind: 3, owner: mine)!
      let b = port.reserve(object: 11, key: 2, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (1, 1, 1)))
      XCTAssertTrue(port.deferWork(b, operands: (2, 2, 2)))
      guard case .foreign(first: true) = port.takeDeferred(holding: false, process: 8) else {
        return XCTFail("the first stranger was not told to pass the work on")
      }
      XCTAssertTrue(port.owesDeferredWork)
      guard case .foreign(first: false) = port.takeDeferred(holding: false, process: 8) else {
        return XCTFail("a second stranger was told again")
      }
      guard case .work(let work) = port.takeDeferred(holding: false, process: 7) else {
        return XCTFail("the owner was refused its work")
      }
      XCTAssertEqual(work.operation, a)
      // Work with no owner is anyone's.
      guard case .work(let next) = port.takeDeferred(holding: true, process: 7) else {
        return XCTFail("unowned work was refused")
      }
      XCTAssertEqual(next.operation, b)
      guard case .none = port.takeDeferred(holding: true, process: 7) else {
        return XCTFail("work appeared from nowhere")
      }
      // After the owner took it, the next stranger to decline is the first.
      let c = port.reserve(object: 12, key: 3, kind: 3, owner: mine)!
      XCTAssertTrue(port.deferWork(c, operands: (0, 0, 0)))
      guard case .foreign(first: true) = port.takeDeferred(holding: false, process: 8) else {
        return XCTFail("the decline was not reported again")
      }
    }
  }

  /// A pending operation can be given the attachment its backend learned
  /// after reserving it; cancellation then reports it.
  func testAnAttachmentCanBeGivenAfterReserving() {
    withPort(2) { port in
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      let attached = port.attach(a, 0xabc)
      XCTAssertEqual(attached?.attachment, 0xabc)
      XCTAssertEqual(attached.map { port.isLive($0) }, true)
      var seen: [UInt64] = []
      XCTAssertEqual(port.cancel(key: 1) { seen.append($0.attachment) }, 1)
      XCTAssertEqual(seen, [0xabc])
      XCTAssertNil(port.attach(a, 1))
    }
  }

  /// A closed port forgets its parked work and its drainer.
  func testClosingForgetsParkedWork() {
    withPort(2) { port in
      let a = port.reserve(object: 10, key: 1, kind: 3)!
      let b = port.reserve(object: 10, key: 2, kind: 3)!
      XCTAssertTrue(port.deferWork(a, operands: (1, 1, 1)))
      XCTAssertTrue(port.deferWork(b, operands: (1, 1, 1)))
      XCTAssertNotNil(port.takeDeferred(holding: false))
      port.close()
      XCTAssertFalse(port.owesDeferredWork)
      XCTAssertNil(port.takeDeferred(holding: true))
      XCTAssertNil(port.takeDeferred(holding: false))
      XCTAssertFalse(port.isLive(b))
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds to reserve, park, take and finish one operation while
  /// `others` operations stay pending on the port: the fastest batch.
  private func cost(others: Int) -> Double {
    var slab = [PortSlot](repeating: PortSlot(), count: others + 8)
    var best = UInt64.max
    slab.withUnsafeMutableBufferPointer {
      var port = CompletionPort(storage: $0)!
      for index in 0..<others {
        _ = port.reserve(object: UInt64(index + 100), key: UInt64(index + 100), kind: 1)
      }
      let rounds = 20_000
      for _ in 0..<20 {
        let start = Self.nanoseconds()
        for round in 0..<rounds {
          guard let op = port.reserve(object: 7, key: UInt64(round), kind: 3),
            port.deferWork(op, operands: (1, 2, 3)),
            let work = port.takeDeferred(holding: false), port.isLive(work.operation),
            port.finish(op, at: 1, result: { PortPacket() }) == 1, port.take() != nil,
            port.takeDeferred(holding: true) == nil
          else { return XCTFail("the operation was lost") }
        }
        best = min(best, Self.nanoseconds() - start)
      }
    }
    return Double(best) / 20_000
  }

  /// Parking and taking work costs the same on a port with 16 other pending
  /// operations and with 16,384 (Tarwin §16.3: bounded per-operation cost).
  func testParkingWorkDoesNotCostMoreOnAFullPort() {
    var small = cost(others: 16)
    var large = cost(others: 16_384)
    for _ in 0..<3 where large > small * 3 + 50 {
      small = min(small, cost(others: 16))
      large = min(large, cost(others: 16_384))
    }
    print("port deferred work: \(small) ns with 16 pending, \(large) ns with 16,384 pending")
    XCTAssertLessThanOrEqual(large, small * 3 + 50)
  }
}
