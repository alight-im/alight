import Foundation
import TarwinIPC
import TarwinIPCKernel
import XCTest

/// Taking a call on, answering it, cancelling it and expiring it must cost
/// the same whether a handful or tens of thousands of other channel ends
/// have calls outstanding (Tarwin §16.4: nothing scans the calls).
final class CallSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds per call for each way a call ends while `population` other
  /// ends each hold a call with a deadline: the fastest of equal batches.
  private func measure(population: Int) -> (reply: Double, cancel: Double, expire: Double) {
    let h = CallSpaceHarness(
      channels: population / 2 + 8, tables: population + 8, callsPerEnd: 2,
      operations: population + 16)
    // Deadlines far away and in no order, so the heap is not a sorted list.
    var generator = SystemRandomNumberGenerator()
    for end in 0..<population {
      let deadline = 1 << 40 + UInt64.random(in: 0..<1 << 30, using: &generator)
      XCTAssertNotNil(h.open(end, 1, deadline: deadline))
    }
    let end = population + 2
    let rounds = 2_000
    var best: (UInt64, UInt64, UInt64) = (.max, .max, .max)
    for _ in 0..<20 {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let now = UInt64(round)
        guard let operation = h.open(end, 9, deadline: now + 1_000, now: now),
          case .matched = h.calls.match(end: end, transaction: 9, now: now)
        else {
          XCTFail("the call was lost")
          return (.infinity, .infinity, .infinity)
        }
        h.finish(operation)
      }
      best.0 = min(best.0, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let now = UInt64(round)
        guard let operation = h.open(end, 9, deadline: now + 1_000, now: now),
          h.calls.cancel(end: end, operation: operation) != nil
        else {
          XCTFail("the call was lost")
          return (.infinity, .infinity, .infinity)
        }
        h.finish(operation)
      }
      best.1 = min(best.1, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let now = UInt64(round) * 2
        var ended: PortOperation?
        guard let operation = h.open(end, 9, deadline: now + 1, now: now),
          h.calls.expire(now: now + 1, limit: 4, ended: { pending, _, _ in ended = pending.operation })
            == 1, ended == operation
        else {
          XCTFail("the call did not expire")
          return (.infinity, .infinity, .infinity)
        }
        h.finish(operation)
      }
      best.2 = min(best.2, Self.nanoseconds() - start)
    }
    XCTAssertEqual(h.calls.boundCount, population)
    return (
      Double(best.0) / Double(rounds), Double(best.1) / Double(rounds),
      Double(best.2) / Double(rounds)
    )
  }

  func testACallCostsTheSameHoweverManyEndsHaveCallsOutstanding() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelCallSpace begin+reply: \(small.reply) ns at 16 ends, \(large.reply) ns at 16384; "
        + "begin+cancel: \(small.cancel) / \(large.cancel) ns; "
        + "begin+expire: \(small.expire) / \(large.expire) ns")
    XCTAssertLessThan(large.reply, small.reply * 4)
    XCTAssertLessThan(large.cancel, small.cancel * 4)
    XCTAssertLessThan(large.expire, small.expire * 4)
  }
}
