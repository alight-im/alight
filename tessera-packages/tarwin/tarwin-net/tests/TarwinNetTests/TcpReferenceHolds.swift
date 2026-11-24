import XCTest

@testable import TarwinNet

/// A stream's held sources over storage the test owns, against a plain
/// model: an array of sources read in full.
final class TcpReferenceHoldsTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withHolds(_ holds: Int, _ body: (TcpReferenceHolds) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpReferenceHolds.storageWords(holds: holds)!)
    words.initialize(repeating: 0xdead_beef_dead_beef)
    defer { words.deallocate() }
    body(TcpReferenceHolds(formatting: words, holds: holds)!)
  }

  private func sources(_ holds: TcpReferenceHolds) -> [UInt64] {
    var out: [UInt64] = []
    holds.each { out.append($0) }
    return out
  }

  private struct Generator {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
  }

  func testSourcesFinishInTheOrderTheyWereGiven() {
    withHolds(4) { holds in
      XCTAssertTrue(holds.append(source: 70, bytes: 100))
      XCTAssertTrue(holds.append(source: 30, bytes: 50))
      XCTAssertEqual(holds.oldest, 70)
      // Only the oldest source takes acknowledgments.
      XCTAssertFalse(holds.acknowledge(source: 30, bytes: 50))
      XCTAssertFalse(holds.acknowledge(source: 70, bytes: 60))
      XCTAssertFalse(holds.acknowledge(source: 70, bytes: 0))
      XCTAssertEqual(holds.count, 2)
      XCTAssertTrue(holds.acknowledge(source: 70, bytes: 40))
      XCTAssertFalse(holds.holds(70))
      XCTAssertEqual(holds.oldest, 30)
      XCTAssertTrue(holds.acknowledge(source: 30, bytes: 50))
      XCTAssertTrue(holds.isEmpty)
      XCTAssertNil(holds.oldest)
      XCTAssertFalse(holds.acknowledge(source: 30, bytes: 1))
    }
  }

  func testAWithdrawnSourceLeavesFromAnywhereAndTheRestKeepTheirOrder() {
    withHolds(4) { holds in
      for source in [11, 22, 33, 44] as [UInt64] {
        XCTAssertTrue(holds.append(source: source, bytes: 10))
      }
      XCTAssertTrue(holds.withdraw(22))
      XCTAssertFalse(holds.withdraw(22))
      XCTAssertFalse(holds.holds(22))
      XCTAssertEqual(sources(holds), [11, 33, 44])
      XCTAssertEqual(holds.count, 3)
      // The record of the withdrawn source is passed over when the one
      // before it finishes.
      XCTAssertTrue(holds.acknowledge(source: 11, bytes: 10))
      XCTAssertEqual(holds.oldest, 33)
      XCTAssertFalse(holds.acknowledge(source: 22, bytes: 10))
      XCTAssertTrue(holds.withdraw(33))
      XCTAssertEqual(holds.oldest, 44)
      XCTAssertTrue(holds.withdraw(44))
      XCTAssertTrue(holds.isEmpty)
      XCTAssertFalse(holds.isFull)
      XCTAssertTrue(holds.append(source: 22, bytes: 5))
      XCTAssertEqual(sources(holds), [22])
    }
  }

  func testASourceIsHeldOnceAndAFullRingRefuses() {
    withHolds(2) { holds in
      XCTAssertFalse(holds.append(source: 1, bytes: 0))
      XCTAssertTrue(holds.append(source: 1, bytes: 10))
      XCTAssertFalse(holds.append(source: 1, bytes: 10))
      XCTAssertTrue(holds.append(source: 2, bytes: 10))
      XCTAssertFalse(holds.append(source: 3, bytes: 10))
      XCTAssertEqual(sources(holds), [1, 2])
      // A withdrawn source behind the oldest keeps its record until the
      // oldest finishes.
      XCTAssertTrue(holds.withdraw(2))
      XCTAssertTrue(holds.isFull)
      XCTAssertFalse(holds.append(source: 3, bytes: 10))
      XCTAssertTrue(holds.acknowledge(source: 1, bytes: 10))
      XCTAssertTrue(holds.append(source: 3, bytes: 10))
      XCTAssertTrue(holds.append(source: 2, bytes: 10))
      XCTAssertEqual(sources(holds), [3, 2])
    }
  }

  func testStorageIsRefusedWhenTooSmallAndAttachedWhenFormatted() {
    XCTAssertNil(TcpReferenceHolds.storageWords(holds: 0))
    let needed = TcpReferenceHolds.storageWords(holds: 5)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: .max)
    defer { words.deallocate() }
    XCTAssertNil(TcpReferenceHolds(attaching: words))
    XCTAssertNil(
      TcpReferenceHolds(
        formatting: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1]), holds: 5))
    let holds = TcpReferenceHolds(formatting: words, holds: 5)!
    XCTAssertTrue(holds.append(source: 9, bytes: 3))
    XCTAssertTrue(holds.append(source: 8, bytes: 4))
    XCTAssertNil(
      TcpReferenceHolds(attaching: UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])))
    let again = TcpReferenceHolds(attaching: words)!
    XCTAssertEqual(again.capacity, 5)
    XCTAssertEqual(sources(again), [9, 8])
    XCTAssertFalse(again.acknowledge(source: 9, bytes: 2))
    XCTAssertTrue(again.acknowledge(source: 9, bytes: 1))
  }

  func testMovingKeepsHeldSourcesInOrderAndLeavesWithdrawnOnesBehind() {
    withHolds(4) { holds in
      for source in [5, 6, 7, 8] as [UInt64] {
        XCTAssertTrue(holds.append(source: source, bytes: Int(source) * 10))
      }
      XCTAssertFalse(holds.acknowledge(source: 5, bytes: 20))
      XCTAssertTrue(holds.withdraw(6))
      XCTAssertTrue(holds.withdraw(7))
      withHolds(1) { other in
        XCTAssertTrue(other.append(source: 99, bytes: 1))
        XCTAssertFalse(holds.move(into: other))
        XCTAssertTrue(other.isEmpty)
        XCTAssertFalse(other.holds(99))
      }
      withHolds(2) { other in
        XCTAssertTrue(other.append(source: 99, bytes: 1))
        XCTAssertTrue(holds.move(into: other))
        XCTAssertEqual(sources(other), [5, 8])
        XCTAssertEqual(sources(holds), [5, 8])
        XCTAssertFalse(other.acknowledge(source: 5, bytes: 29))
        XCTAssertTrue(other.acknowledge(source: 5, bytes: 1))
        XCTAssertFalse(other.acknowledge(source: 8, bytes: 79))
        XCTAssertTrue(other.acknowledge(source: 8, bytes: 1))
      }
    }
  }

  func testAgreesWithAnArrayModel() {
    var random = Generator(state: 0xfeed_beef)
    for round in 0..<20 {
      let capacity = 1 + random.next(12)
      withHolds(capacity) { holds in
        var model: [(source: UInt64, remaining: Int)] = []
        // Records in the ring: held sources and withdrawn ones not yet
        // passed over.
        var records: [(source: UInt64, withdrawn: Bool)] = []
        func pass() {
          while let first = records.first, first.withdrawn { records.removeFirst() }
        }
        for step in 0..<3000 {
          let source = UInt64(random.next(24)) &* 0x9e37_79b9_7f4a_7c15
          switch random.next(6) {
          case 0, 1:
            let bytes = random.next(40)
            let fits =
              bytes > 0 && records.count < capacity && !model.contains { $0.source == source }
            XCTAssertEqual(holds.append(source: source, bytes: bytes), fits, "\(round) \(step)")
            if fits {
              model.append((source, bytes))
              records.append((source, false))
            }
          case 2, 3:
            let target = random.next(4) == 0 ? source : (model.first?.source ?? source)
            let bytes = random.next(30)
            var finished = false
            if bytes > 0, let first = model.first, first.source == target {
              if first.remaining > bytes {
                model[0].remaining -= bytes
              } else {
                model.removeFirst()
                records.removeFirst()
                pass()
                finished = true
              }
            }
            XCTAssertEqual(holds.acknowledge(source: target, bytes: bytes), finished)
          case 4:
            let index = model.firstIndex { $0.source == source }
            XCTAssertEqual(holds.withdraw(source), index != nil)
            if let index {
              model.remove(at: index)
              records[records.firstIndex { $0.source == source && !$0.withdrawn }!].withdrawn = true
              pass()
            }
          default:
            if random.next(40) == 0 {
              holds.removeAll()
              model.removeAll()
              records.removeAll()
            }
          }
          XCTAssertEqual(holds.count, model.count)
          XCTAssertEqual(holds.oldest, model.first?.source)
          XCTAssertEqual(holds.isFull, records.count == capacity)
          XCTAssertEqual(holds.holds(source), model.contains { $0.source == source })
          if step % 64 == 0 { XCTAssertEqual(sources(holds), model.map(\.source)) }
        }
      }
    }
  }

  /// The growing form the connection uses takes every source and gives
  /// back the storage of withdrawn ones when it grows.
  func testTheGrowingQueueTakesEverySource() {
    var queue = TcpReferenceHoldQueue()
    XCTAssertTrue(queue.isEmpty)
    XCTAssertFalse(queue.holds(1))
    XCTAssertFalse(queue.withdraw(1))
    XCTAssertFalse(queue.acknowledge(source: 1, bytes: 1))
    for source in 1...200 as ClosedRange<UInt64> {
      XCTAssertTrue(queue.append(source: source, bytes: 10))
    }
    XCTAssertFalse(queue.append(source: 77, bytes: 10))
    XCTAssertEqual(queue.count, 200)
    for source in stride(from: 2, through: 200, by: 2) as StrideThrough<UInt64> {
      XCTAssertTrue(queue.withdraw(source))
    }
    for source in 201...400 as ClosedRange<UInt64> {
      XCTAssertTrue(queue.append(source: source, bytes: 10))
    }
    var seen: [UInt64] = []
    queue.each { seen.append($0) }
    XCTAssertEqual(seen, Array(stride(from: 1, through: 199, by: 2)) + Array(201...400))
    for source in seen {
      XCTAssertFalse(queue.acknowledge(source: source, bytes: 9))
      XCTAssertTrue(queue.acknowledge(source: source, bytes: 1))
    }
    XCTAssertTrue(queue.isEmpty)
    XCTAssertTrue(queue.append(source: 5, bytes: 1))
    queue.removeAll()
    XCTAssertTrue(queue.isEmpty)
    XCTAssertFalse(queue.holds(5))
  }

  /// Giving, acknowledging and withdrawing a source cost the same however
  /// many sources are held: a withdrawal finds its source without reading
  /// the others.
  func testCostDoesNotGrowWithSourcesHeld() {
    func cost(_ held: Int) -> Double {
      var best = Double.infinity
      withHolds(held * 2 + 4) { holds in
        var next: UInt64 = 1
        for _ in 0..<held {
          precondition(holds.append(source: next, bytes: 1000))
          next += 1
        }
        var oldest: UInt64 = 1
        let rounds = 200_000
        for _ in 0..<5 {
          var done = 0
          let start = Self.nanoseconds()
          for _ in 0..<rounds {
            // Two sources arrive; the newest but one is withdrawn from the
            // middle and the oldest is acknowledged.
            _ = holds.append(source: next, bytes: 1000)
            _ = holds.append(source: next + 1, bytes: 1000)
            if holds.withdraw(next) { done += 1 }
            next += 2
            if holds.acknowledge(source: oldest, bytes: 1000) { done += 1 }
            oldest = holds.oldest ?? 0
          }
          let elapsed = Double(Self.nanoseconds() - start) / Double(rounds)
          precondition(done == rounds * 2 && holds.count == held)
          best = min(best, elapsed)
        }
      }
      return best
    }
    let small = cost(16)
    let large = cost(100_000)
    print("tcp reference holds give, withdraw and acknowledge: \(small) ns at 16 held, \(large) ns at 100000")
    XCTAssertLessThan(large, small * 8)
  }
}
