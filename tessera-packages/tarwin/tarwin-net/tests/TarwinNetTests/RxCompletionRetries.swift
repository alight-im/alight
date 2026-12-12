import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class RxCompletionRetriesTests: XCTestCase {
  private func withTable(
    queues: Int, slotsPerQueue: Int, _ body: (RxCompletionRetries) -> Void
  ) {
    guard let needed = RxCompletionRetries.storageWords(
      queues: queues, slotsPerQueue: slotsPerQueue)
    else {
      return XCTFail("completion retry storage was refused")
    }
    var words = [UInt64](repeating: 0, count: needed)
    words.withUnsafeMutableBufferPointer { storage in
      guard
        let table = RxCompletionRetries(
          formatting: storage, queues: queues, slotsPerQueue: slotsPerQueue)
      else {
        return XCTFail("completion retry formatting was refused")
      }
      body(table)
      XCTAssertNotNil(RxCompletionRetries(attaching: storage))
    }
  }

  func testExactQueueAndCompletionPairsCoexistAndClearIndependently() {
    withTable(queues: 2, slotsPerQueue: 3) { table in
      XCTAssertFalse(table.contains(0, id: 1))
      XCTAssertFalse(table.contains(2, id: 1))

      XCTAssertTrue(table.insert(0, id: 1))
      XCTAssertTrue(table.insert(0, id: 2))
      XCTAssertTrue(table.insert(0, id: UInt64.max))
      XCTAssertTrue(table.insert(1, id: 1))
      XCTAssertEqual(table.count, 4)
      XCTAssertTrue(table.contains(0, id: 1))
      XCTAssertTrue(table.contains(0, id: 2))
      XCTAssertTrue(table.contains(0, id: UInt64.max))
      XCTAssertTrue(table.contains(1, id: 1))
      XCTAssertFalse(table.contains(1, id: 2))

      XCTAssertTrue(table.insert(0, id: 1))
      XCTAssertEqual(table.count, 4)
      XCTAssertTrue(table.clear(0, id: 2))
      XCTAssertFalse(table.contains(0, id: 2))
      XCTAssertTrue(table.contains(0, id: 1))
      XCTAssertTrue(table.contains(0, id: UInt64.max))
      XCTAssertTrue(table.contains(1, id: 1))
      XCTAssertFalse(table.clear(1, id: 2))
    }
  }

  func testDeletionPreservesEveryProbeAndCapacityRefusesOnlyANewCompletion() {
    withTable(queues: 1, slotsPerQueue: 64) { table in
      for id in 0..<64 {
        XCTAssertTrue(table.insert(0, id: UInt64(id)))
      }
      XCTAssertEqual(table.count, 64)
      XCTAssertFalse(table.insert(0, id: 64))
      XCTAssertTrue(table.insert(0, id: 17))
      for id in stride(from: 0, to: 64, by: 2) {
        XCTAssertTrue(table.clear(0, id: UInt64(id)))
      }
      for id in 0..<64 {
        XCTAssertEqual(table.contains(0, id: UInt64(id)), id % 2 == 1)
      }
      XCTAssertEqual(table.count, 32)
    }
  }

  func testRemoveAllForgetsEveryRetry() {
    withTable(queues: 2, slotsPerQueue: 2) { table in
      XCTAssertTrue(table.insert(0, id: 1))
      XCTAssertTrue(table.insert(1, id: 1))
      XCTAssertEqual(table.count, 2)
      table.removeAll()
      XCTAssertEqual(table.count, 0)
      XCTAssertFalse(table.contains(0, id: 1))
      XCTAssertFalse(table.contains(1, id: 1))
      XCTAssertTrue(table.insert(0, id: 2))
      XCTAssertTrue(table.insert(1, id: 2))
    }
  }

  func testFormattingRejectsBadGeometryAndShortStorage() {
    XCTAssertNil(RxCompletionRetries.storageWords(queues: 0, slotsPerQueue: 1))
    XCTAssertNil(RxCompletionRetries.storageWords(queues: 1, slotsPerQueue: 0))
    XCTAssertNil(
      RxCompletionRetries.storageWords(
        queues: RxCompletionRetries.completionLimit, slotsPerQueue: 2))
    guard let needed = RxCompletionRetries.storageWords(queues: 2, slotsPerQueue: 2)
    else { return XCTFail("completion retry storage was refused") }
    var short = [UInt64](repeating: 0, count: needed - 1)
    short.withUnsafeMutableBufferPointer {
      XCTAssertNil(RxCompletionRetries(formatting: $0, queues: 2, slotsPerQueue: 2))
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Remembering, reading and clearing a retry are exact keyed-index
  /// operations: unrelated hardware queues cannot make them proportionally
  /// slower.
  func testRetryAccessCostDoesNotGrowWithQueueCount() {
    func measure(queues: Int) -> Double {
      var result = 0.0
      withTable(queues: queues, slotsPerQueue: 4) { table in
        let queue = queues / 2
        let rounds = 100_000
        // Keep every unrelated posted slot's retry held, so each measured
        // insertion reaches the full capacity and probes a half-full index.
        for held in 0..<(table.capacity - 1) {
          XCTAssertTrue(table.insert(held % queues, id: UInt64(held)))
        }
        var best = UInt64.max
        var sink: UInt64 = 0
        var ok = true
        for round in 0..<5 {
          let start = Self.nanoseconds()
          for iteration in 0..<rounds {
            let id = UInt64(iteration + round) &+ (UInt64(1) << 40)
            ok = table.insert(queue, id: id) && ok
            sink &+= table.contains(queue, id: id) ? 1 : 0
            ok = table.clear(queue, id: id) && ok
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(sink, UInt64(rounds * 5))
        result = Double(best) / Double(rounds)
      }
      return result
    }
    let small = measure(queues: 4)
    let large = measure(queues: 1024)
    print("RxCompletionRetries access ns: 4 queues \(small), 1024 queues \(large)")
    XCTAssertLessThanOrEqual(large, small * 3 + 50)
  }
}
